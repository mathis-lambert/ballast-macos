import Foundation

@testable import BallastCore

/// An in-memory Ballast: the sync endpoints with the server's rules (If-Match versions, frozen sessions, the
/// timer handover and the change feed), enough to exercise the sync engine without PostgreSQL.
final class FakeServer: Transport, @unchecked Sendable {
    private let lock = NSLock()
    var entries: [UUID: TimeEntry] = [:]
    var projects: [Project] = []
    var clients: [Client] = []
    var statements: [Statement] = []
    var frozen: Set<UUID> = []
    var seq: Int64 = 0
    var reachable = true
    /// A proxy answers its own plain 404 while the server restarts.
    var restarting = false
    /// Runs once, after a write went through and before its answer arrives.
    var beforeAnswer: (() -> Void)?
    /// The workspace's plan ended: every write is refused with 402.
    var planEnded = false
    /// `GET /account`; nil answers 404 (an older server).
    var account: AccountInfo?
    var unbilled: [Unbilled] = []
    var clock: () -> Date = { .now }
    var requests: [String] = []

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let answer = try lock.withLock { try handle(request) }
        if request.httpMethod == "PUT", let hook = beforeAnswer {
            beforeAnswer = nil
            hook()
        }
        return answer
    }

    private func handle(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        guard reachable else { throw URLError(.notConnectedToInternet) }
        if restarting { return (Data("404 page not found".utf8), response(404)) }
        let url = request.url!
        let path = url.path.replacingOccurrences(of: "/api/v1/", with: "")
        let method = request.httpMethod ?? "GET"
        requests.append("\(method) \(path)")
        let ifMatch = request.value(forHTTPHeaderField: "If-Match").flatMap {
            Int($0.replacingOccurrences(of: "\"", with: ""))
        }

        if path == "time/changes" {
            let since = Int64(
                URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "since" }!
                    .value!)!
            let page = ChangePage(
                projects: projects.filter { $0.seq > since },
                entries: entries.values.filter { $0.seq > since }.sorted { $0.seq < $1.seq },
                cursor: max(since, ([seq] + []).max()!), more: false)
            return ok(page)
        }
        if path == "clients" { return ok(clients) }
        if path == "statements" { return ok(statements) }
        if path == "time/unbilled" { return ok(unbilled) }
        if path == "account" { return account.map { ok($0) } ?? status(404) }
        if path == "projects" { return ok(projects) }
        if planEnded && method != "GET" {
            let body =
                ["type": "about:blank", "title": "Your plan ended.", "status": 402, "code": "plan_required"]
                as [String: Any]
            return (try! JSONSerialization.data(withJSONObject: body), response(402))
        }
        guard path.hasPrefix("time/entries/"), let id = UUID(uuidString: String(path.dropFirst("time/entries/".count)))
        else {
            return status(404)
        }
        switch method {
        case "GET":
            guard let entry = entries[id], entry.deletedAt == nil else { return status(404) }
            return ok(entry)
        case "DELETE":
            guard var entry = entries[id] else { return status(404) }
            if entry.deletedAt != nil { return status(204) }
            if let ifMatch, ifMatch != entry.version { return status(409, "version") }
            if frozen.contains(id) { return status(409, "frozen") }
            entry.deletedAt = clock()
            bump(&entry)
            return status(204)
        case "PUT":
            let input = try JSONDecoder.ballast.decode(EntryInput.self, from: request.httpBody!)
            if var current = entries[id] {
                if current.deletedAt != nil { return status(404) }
                if let ifMatch, ifMatch != current.version { return status(409, "version") }
                if frozen.contains(id) { return status(409, "frozen") }
                let values = handOver(input, id: id)
                current.projectId = values.projectId
                current.kind = values.kind ?? current.kind
                current.title = values.title
                current.startedAt = values.startedAt
                current.endedAt = values.endedAt
                bump(&current)
                return ok(current, 200)
            }
            let values = handOver(input, id: id)
            var entry = TimeEntry(
                id: id, projectId: values.projectId, kind: values.kind ?? .work, title: values.title,
                startedAt: values.startedAt, endedAt: values.endedAt, billable: values.billable ?? true)
            bump(&entry)
            return ok(entry, 201)
        default:
            return status(405)
        }
    }

    /// The server's `handOver`: a running session that starts stops the one already running, unless that one
    /// started later, in which case the new one ends where the other began.
    private func handOver(_ input: EntryInput, id: UUID) -> EntryInput {
        guard input.endedAt == nil,
            var running = entries.values.first(where: { $0.endedAt == nil && $0.deletedAt == nil && $0.id != id })
        else { return input }
        if running.startedAt > input.startedAt {
            var input = input
            input.endedAt = running.startedAt
            return input
        }
        running.endedAt = input.startedAt
        bump(&running)
        return input
    }

    /// An edit made on another device.
    func editElsewhere(_ id: UUID, at: Date, _ change: (inout TimeEntry) -> Void) {
        lock.withLock {
            var entry = entries[id]!
            change(&entry)
            seq += 1
            entry.version += 1
            entry.seq = seq
            entry.updatedAt = at
            entries[id] = entry
        }
    }

    private func bump(_ entry: inout TimeEntry) {
        seq += 1
        entry.version += 1
        entry.seq = seq
        entry.updatedAt = clock()
        entries[entry.id] = entry
    }

    private func ok<T: Encodable>(_ value: T, _ code: Int = 200) -> (Data, HTTPURLResponse) {
        return (try! JSONEncoder.ballast.encode(Wrap(data: value)), response(code))
    }

    private func status(_ code: Int, _ title: String = "") -> (Data, HTTPURLResponse) {
        (try! JSONSerialization.data(withJSONObject: ["title": title]), response(code))
    }

    private func response(_ code: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "http://fake")!, statusCode: code, httpVersion: nil, headerFields: nil)!
    }
}

private struct Wrap<V: Encodable>: Encodable { var data: V }

final class MemoryTokens: TokenStore, @unchecked Sendable {
    var tokens: OAuth.Tokens? = OAuth.Tokens(
        accessToken: "ballast_oat_test", refreshToken: "ballast_ort_test", expiresAt: .distantFuture,
        scope: "read write")
    func load() -> OAuth.Tokens? { tokens }
    func save(_ tokens: OAuth.Tokens?) { self.tokens = tokens }
}

func makeEngine(
    _ server: FakeServer, store: LocalStore, clock: @escaping @Sendable () -> Date = { .now }
) -> SyncEngine {
    let metadata = OAuth.Metadata(
        issuer: "http://fake", authorizationEndpoint: "http://fake/oauth/authorize",
        tokenEndpoint: "http://fake/oauth/token", registrationEndpoint: "http://fake/oauth/register",
        revocationEndpoint: nil)
    let account = OAuth.Account(issuer: URL(string: "http://fake")!, clientId: "ballast_client_x", metadata: metadata)
    let auth = AuthSession(account: account, store: MemoryTokens(), transport: server)
    return SyncEngine(
        store: store, api: BallastAPI(base: URL(string: "http://fake")!, auth: auth, transport: server), clock: clock)
}
