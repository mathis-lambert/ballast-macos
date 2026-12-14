import ActivityKit
import BallastCore
import Foundation
import Synchronization

/// Asks the Ballast server (`POST /time/describe`), which reads the connected services too. This Mac's timeline
/// goes along, condensed, only when the request carries it. A server without a model (503) is left alone for an
/// hour, so the on-device model writes instead.
public final class ServerSummarizer: SessionSummarizer {
    public let kind = SummarizerKind.server
    /// The signed-in server's API, or nil.
    let api: @Sendable () async -> BallastAPI?
    private let notConfiguredUntil = Mutex<Date?>(nil)
    static let retryAfter: TimeInterval = 3600

    public init(api: @escaping @Sendable () async -> BallastAPI?) {
        self.api = api
    }

    public func unavailability() async -> SummarizerUnavailability? {
        guard await api() != nil else { return .signedOut }
        let until = notConfiguredUntil.withLock { $0 }
        return until.map { $0 > .now } == true ? .serverNotConfigured : nil
    }

    public func summarize(_ request: SummaryRequest) async throws -> SessionSummary {
        guard let api = await api() else { throw APIError.signedOut }
        let timeline = request.local.isEmpty ? nil : Timeline.condense(request.local, zone: request.zone)
        let answer: DescribeAnswer
        do {
            answer = try await api.describe(
                DescribeRequest(
                    from: request.interval.start, to: request.interval.end, projectId: request.projectId,
                    entryId: request.entryId, timeline: timeline))
            notConfiguredUntil.withLock { $0 = nil }
        } catch let error as DescribeUnavailable {
            notConfiguredUntil.withLock { $0 = Date.now.addingTimeInterval(Self.retryAfter) }
            throw error
        }
        return SessionSummary(
            title: answer.title,
            continues: answer.continues.map { SessionSummary.Continuation(entryId: $0.entryId, title: $0.title) },
            sources: answer.sources.map { SessionSummary.Source(provider: $0.provider, title: $0.title, url: $0.url) })
    }
}
