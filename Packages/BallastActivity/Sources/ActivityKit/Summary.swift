import BallastCore
import Foundation

/// Where a session's description is written.
public enum SummarizerKind: String, Codable, Sendable {
    /// Apple's on-device model (Foundation Models): nothing leaves the Mac.
    case onDevice
    /// The Ballast server's describe endpoint, which also reads the connected services.
    case server
}

/// Why a summarizer can't write now.
public enum SummarizerUnavailability: Sendable, Equatable {
    /// This Mac can't run Apple Intelligence.
    case deviceNotEligible
    /// Apple Intelligence is turned off in System Settings.
    case appleIntelligenceOff
    /// The model is still downloading or preparing.
    case modelNotReady
    /// Not signed in to a Ballast server.
    case signedOut
    /// The server has no model configured (it answered 503).
    case serverNotConfigured
}

/// What a summarizer is asked: one session, what happened during it, and the earlier session it may continue.
public struct SummaryRequest: Sendable {
    public var interval: DateInterval
    public var projectId: UUID?
    public var entryId: UUID?
    /// "Hybird · Ellie".
    public var project: String
    /// "fr" or "en": the client's language.
    public var language: String
    /// What this Mac recorded. Sent to the server only when the user chose the server.
    public var local: [TimelineItem]
    /// What the connected services recorded, from the server.
    public var remote: [TimelineItem]
    public var earlier: EarlierSession?
    public var zone: TimeZone

    public init(
        interval: DateInterval, projectId: UUID?, entryId: UUID?, project: String, language: String,
        local: [TimelineItem], remote: [TimelineItem] = [], earlier: EarlierSession? = nil, zone: TimeZone = .current
    ) {
        self.interval = interval
        self.projectId = projectId
        self.entryId = entryId
        self.project = project
        self.language = language
        self.local = local
        self.remote = remote
        self.earlier = earlier
        self.zone = zone
    }
}

extension SummaryRequest {
    /// The request for a session that stopped at `end`: what this Mac and the connected services recorded during
    /// it, and the earlier session it most likely continues among `earlier` (by the hints of both). `remote` is
    /// every service event of the session; only the project's are kept (see `events(_:for:client:)`), `clientId`
    /// being the project's client.
    public init(
        session entry: TimeEntry, clientId: UUID?, end: Date, project: String, language: String,
        local: [ActivityEvent], remote: [ConnectorEvent], earlier: [EarlierSession], zone: TimeZone
    ) {
        let remote = Self.events(remote, for: entry.projectId, client: clientId)
        var hints = ThreadHints(local)
        hints.formUnion(ThreadHints(remote))
        self.init(
            interval: DateInterval(start: entry.startedAt, end: max(end, entry.startedAt)), projectId: entry.projectId,
            entryId: entry.id, project: project, language: language, local: local.compactMap(TimelineItem.init),
            remote: remote.map(TimelineItem.init),
            earlier: WorkThread.continued(
                by: hints, projectId: entry.projectId, among: earlier.filter { $0.entryId != entry.id }),
            zone: zone)
    }
}

extension SummaryRequest {
    /// The service events that belong to a project's session, as the server decides, the first kind there is:
    /// those its rules attribute to the project; else those attributed to the project's client as a whole (no
    /// project); else those attributed to nobody. Never another project's, nor another client's.
    public static func events(_ events: [ConnectorEvent], for projectId: UUID, client clientId: UUID?)
        -> [ConnectorEvent]
    {
        let ofProject = events.filter { $0.projectId == projectId }
        if !ofProject.isEmpty { return ofProject }
        if let clientId {
            let ofClient = events.filter { $0.projectId == nil && $0.clientId == clientId }
            if !ofClient.isEmpty { return ofClient }
        }
        return events.filter { $0.projectId == nil && $0.clientId == nil }
    }
}

/// A proposed description: one invoice-ready line, the earlier session it continues, what it rests on.
public struct SessionSummary: Sendable, Hashable {
    public struct Continuation: Sendable, Hashable {
        public var entryId: UUID
        public var title: String
        public init(entryId: UUID, title: String) {
            self.entryId = entryId
            self.title = title
        }
    }
    public struct Source: Sendable, Hashable {
        public var provider: String
        public var title: String
        public init(provider: String, title: String) {
            self.provider = provider
            self.title = title
        }
    }

    public var title: String
    public var continues: Continuation?
    public var sources: [Source]

    public init(title: String, continues: Continuation? = nil, sources: [Source] = []) {
        self.title = title
        self.continues = continues
        self.sources = sources
    }
}

/// Writes a session's description.
public protocol SessionSummarizer: Sendable {
    var kind: SummarizerKind { get }
    /// Nil when it can write now.
    func unavailability() async -> SummarizerUnavailability?
    func summarize(_ request: SummaryRequest) async throws -> SessionSummary
}

/// Picks the summarizer and falls back to the other. What this Mac recorded reaches the server only when the
/// server is the user's choice (or the default, on a Mac without the on-device model); as a fallback, the
/// server writes from the connected services alone.
public struct Summarizers: Sendable {
    let onDevice: any SessionSummarizer
    let server: any SessionSummarizer

    public init(onDevice: any SessionSummarizer, server: any SessionSummarizer) {
        self.onDevice = onDevice
        self.server = server
    }

    /// The user's choice, or by default the on-device model when it can run, else the server.
    public static func choice(preference: SummarizerKind?, onDevice: SummarizerUnavailability?) -> SummarizerKind {
        preference ?? (onDevice == nil ? .onDevice : .server)
    }

    /// The description and who wrote it, or nil when neither could.
    public func summarize(_ request: SummaryRequest, preference: SummarizerKind?) async -> (
        SessionSummary, SummarizerKind
    )? {
        let choice = Self.choice(preference: preference, onDevice: await onDevice.unavailability())
        let order = choice == .onDevice ? [onDevice, server] : [server, onDevice]
        for summarizer in order {
            guard await summarizer.unavailability() == nil else { continue }
            var request = request
            if summarizer.kind == .server && choice != .server { request.local = [] }
            if let summary = try? await summarizer.summarize(request),
                !summary.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return (summary, summarizer.kind)
            }
        }
        return nil
    }
}

/// The words given to a model, whichever runs it.
public enum SummaryPrompt {
    public static func instructions(language: String) -> String {
        let name = language.hasPrefix("fr") ? "French" : "English"
        return """
            You write the description of a work session for an invoice line, in \(name). \
            One short line, at most 80 characters, starting with a verb in the past tense or a noun, \
            no final period, no client or project name, no times or durations. \
            Describe the work done from the activity given; ignore apps that are not work. \
            When an earlier session of the same work is given and this one continues it, reuse its wording \
            and show the progress ("Started the onboarding flow" then "Finished the onboarding flow").
            """
    }

    public static func prompt(_ request: SummaryRequest, limit: Int = 4000) -> String {
        let timeline = Timeline.condense(request.local + request.remote, limit: limit, zone: request.zone)
        var text = "Project: \(request.project)\n"
        if let earlier = request.earlier { text += "Earlier session of the same work: \"\(earlier.title)\"\n" }
        text += "Activity:\n" + (timeline.isEmpty ? "(nothing recorded)" : timeline)
        return text
    }
}
