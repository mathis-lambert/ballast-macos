import Foundation
import Testing

@testable import BallastCore

/// Answers every request with one canned body and keeps the request.
private final class Canned: Transport, @unchecked Sendable {
    let body: String
    let status: Int
    var request: URLRequest?
    init(_ body: String, status: Int = 200) {
        self.body = body
        self.status = status
    }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        self.request = request
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }
}

private func api(_ transport: Canned) -> BallastAPI {
    let metadata = OAuth.Metadata(
        issuer: "http://fake", authorizationEndpoint: "", tokenEndpoint: "", registrationEndpoint: "",
        revocationEndpoint: nil)
    let account = OAuth.Account(issuer: URL(string: "http://fake")!, clientId: "x", metadata: metadata)
    let auth = AuthSession(account: account, store: MemoryTokens(), transport: transport)
    return BallastAPI(base: URL(string: "http://fake")!, auth: auth, transport: transport)
}

@Suite struct ActivityAPITests {
    @Test func connectorsDecodeWithUnknownStatuses() async throws {
        let transport = Canned(
            """
            { "data": { "connectors": [
              { "id": "github", "name": "GitHub", "connected": true, "account": "mathis", "status": "ok",
                "lastSyncedAt": "2026-12-14T09:30:00Z" },
              { "id": "linear", "name": "Linear", "connected": false, "account": null, "status": null,
                "lastSyncedAt": null },
              { "id": "notion", "name": "Notion", "connected": true, "status": "rate_limited" }
            ] } }
            """)
        let connectors = try await api(transport).connectors()
        #expect(connectors.map(\.id) == ["github", "linear", "notion"])
        #expect(connectors[0].status == .ok)
        #expect(connectors[0].lastSyncedAt == ISO8601.parse("2026-12-14T09:30:00Z"))
        #expect(connectors[1].status == nil && connectors[1].account == nil)
        #expect(connectors[2].status?.rawValue == "rate_limited")
    }

    @Test func eventsDecodeWhateverTheirKindAndKeepOnlyAReadableProjectAndClient() async throws {
        let transport = Canned(
            """
            { "data": { "events": [
              { "id": "e1", "provider": "github", "kind": "pull_request", "at": "2026-12-14T10:00:00.000Z",
                "endAt": null, "title": "Onboarding flow", "url": "https://github.com/m/ellie/pull/42",
                "hints": { "repository": "m/ellie", "branch": "feat/ENG-142-onboarding", "issue": "ENG-142" },
                "projectId": "6b0f3c1e-2f6b-4b8e-9d55-1f2a3b4c5d6e" },
              { "id": "e2", "provider": "figma", "kind": "design_review", "at": "2026-12-14T11:00:00Z",
                "title": "Mockups", "hints": {}, "projectId": "not-a-uuid", "clientId": 7 },
              { "id": "e3", "provider": "linear", "at": "2026-12-14T12:00:00Z", "title": "Triage",
                "projectId": null, "clientId": "0d6c1c5e-8a3b-4f52-9a40-2b1e7c9d4f10" }
            ] } }
            """)
        let from = ISO8601.parse("2026-12-14T08:00:00Z")!
        let events = try await api(transport).activityEvents(
            in: DateInterval(start: from, duration: 3600 * 8),
            projectId: UUID(uuidString: "6B0F3C1E-2F6B-4B8E-9D55-1F2A3B4C5D6E"))
        #expect(events.count == 3)
        #expect(events.map(\.provider) == ["github", "figma", "linear"] && events[0].hints.issue == "ENG-142")
        #expect(events[0].projectId == UUID(uuidString: "6b0f3c1e-2f6b-4b8e-9d55-1f2a3b4c5d6e"))
        #expect(events[1].projectId == nil && events[1].hints == ConnectorEvent.Hints() && events[1].endAt == nil)
        #expect(events[0].clientId == nil && events[1].clientId == nil)
        #expect(
            events[2].projectId == nil && events[2].clientId == UUID(uuidString: "0d6c1c5e-8a3b-4f52-9a40-2b1e7c9d4f10")
        )
        let query = URLComponents(url: transport.request!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(query.first { $0.name == "projectId" }?.value == "6b0f3c1e-2f6b-4b8e-9d55-1f2a3b4c5d6e")
        #expect(query.first { $0.name == "from" }?.value == "2026-12-14T08:00:00.000Z")
    }

    @Test func describeSendsTheTimelineOnlyWhenGivenAndReadsTheContinuation() async throws {
        let transport = Canned(
            """
            { "data": { "title": "Finished the onboarding flow",
              "continues": { "entryId": "11111111-2222-4333-8444-555555555555", "title": "Started the onboarding flow" },
              "sources": [ { "provider": "github", "kind": "pull_request", "title": "Onboarding flow", "url": null },
                           { "provider": "slack", "kind": "huddle", "title": "Sync" } ] } }
            """)
        let from = ISO8601.parse("2026-12-14T14:00:00Z")!
        let answer = try await api(transport).describe(
            DescribeRequest(
                from: from, to: from.addingTimeInterval(3600), projectId: nil, entryId: nil, timeline: nil))
        #expect(answer.title == "Finished the onboarding flow")
        #expect(answer.continues?.title == "Started the onboarding flow")
        #expect(answer.sources.map(\.provider) == ["github", "slack"])
        let body = try JSONSerialization.jsonObject(with: transport.request!.httpBody!) as! [String: Any]
        #expect(body["local"] == nil)
        #expect(body["from"] as? String == "2026-12-14T14:00:00.000Z")
    }

    @Test func describeWithoutAModelOnTheServerIsUnavailableAndABareAnswerIsInvalid() async throws {
        let from = ISO8601.parse("2026-12-14T14:00:00Z")!
        let request = DescribeRequest(
            from: from, to: from.addingTimeInterval(3600), projectId: nil, entryId: nil, timeline: nil)
        await #expect(throws: DescribeUnavailable.self) {
            try await api(Canned(#"{ "error": "no model" }"#, status: 503)).describe(request)
        }
        await #expect(throws: APIError.invalidResponse) {
            try await api(Canned(#"{ "title": "x", "sources": [] }"#)).describe(request)
        }
    }
}
