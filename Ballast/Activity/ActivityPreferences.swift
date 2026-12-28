import ActivityKit
import Foundation

/// What the user chose for activity: the sources on, the folders and rules, what is never recorded, and how
/// the suggestions behave. Kept in the user defaults as one value.
struct ActivityPreferences: Codable, Equatable {
    /// Every source is off until the user turns it on.
    var sources: Set<SourceID> = []
    /// A folder or a rule that can't be read (damaged, or from a newer build) is dropped alone.
    @Lossy var folders: [WorkFolder] = []
    @Lossy var rules: [AttributionRule] = []
    var exclusions = Exclusions.defaults
    /// Nothing is read until then.
    var pausedUntil: Date?
    /// The pauses of the last days: sources that read logs after the fact skip what happened then.
    @Lossy var pauses: [DateInterval] = []
    /// Raw events older than this are deleted (30 days at most).
    var retentionDays = 30
    var idleMinutes = 10
    var proposesStarts = true
    /// Remind after this long without a timer; nil: never.
    var untrackedMinutes: Int? = 45
    var asksAboutLongTimers = false
    var describesOnStop = true
    /// Nil: on this Mac when it can, else the server.
    var summarizer: SummarizerKind?

    static let retentionChoices = [7, 14, 30]

    func isPaused(at now: Date = .now) -> Bool { pausedUntil.map { $0 > now } ?? false }

    var engine: ActivityEngine.Configuration {
        var configuration = ActivityEngine.Configuration()
        configuration.idleThreshold = TimeInterval(idleMinutes * 60)
        configuration.untrackedAfter = untrackedMinutes.map { TimeInterval($0 * 60) }
        configuration.proposesStarts = proposesStarts
        configuration.asksAboutLongTimers = asksAboutLongTimers
        return configuration
    }

    var attribution: Attribution { Attribution(folders: folders, rules: rules) }
    var context: SourceContext { SourceContext(folders: folders, exclusions: exclusions, pauses: pauses) }

    /// Pauses for `duration` from `now`, or (nil) resumes: a pause cut short ends now. Pauses older than the
    /// look back are forgotten.
    mutating func pause(for duration: TimeInterval?, now: Date = .now) {
        if let duration {
            pausedUntil = now.addingTimeInterval(duration)
            pauses.append(DateInterval(start: now, end: now.addingTimeInterval(duration)))
        } else {
            pausedUntil = nil
            if let last = pauses.last, last.end > now {
                pauses[pauses.count - 1] = DateInterval(start: last.start, end: max(last.start, now))
            }
        }
        pauses.removeAll { $0.end < now.addingTimeInterval(-ActivityEngine.lookback) }
    }

    // MARK: Storage

    init() {}

    /// A preference missing from what was saved (an earlier version's) takes its default; it never costs the others.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, _ path: WritableKeyPath<Self, Value>) throws {
            if let value = try c.decodeIfPresent(Value.self, forKey: key) { self[keyPath: path] = value }
        }
        try read(.sources, \.sources)
        _folders = try c.decode(Lossy<WorkFolder>.self, forKey: .folders)
        _rules = try c.decode(Lossy<AttributionRule>.self, forKey: .rules)
        try read(.exclusions, \.exclusions)
        pausedUntil = try c.decodeIfPresent(Date.self, forKey: .pausedUntil)
        _pauses = try c.decode(Lossy<DateInterval>.self, forKey: .pauses)
        try read(.retentionDays, \.retentionDays)
        try read(.idleMinutes, \.idleMinutes)
        try read(.proposesStarts, \.proposesStarts)
        // Saved without it when set to "Never".
        untrackedMinutes = try c.decodeIfPresent(Int.self, forKey: .untrackedMinutes)
        try read(.asksAboutLongTimers, \.asksAboutLongTimers)
        try read(.describesOnStop, \.describesOnStop)
        summarizer = try c.decodeIfPresent(SummarizerKind.self, forKey: .summarizer)
    }

    private static let key = "activity.preferences"

    /// The saved preferences, else the earlier version's settings: `migrating`, they are saved as preferences
    /// and the old keys forgotten (snapshot runs leave them alone). Saved preferences that can't be read at all
    /// (a newer build's) are set aside under another key, never overwritten by the earlier version's settings.
    static func load(from defaults: UserDefaults = .standard, migrating: Bool) -> ActivityPreferences {
        if let data = defaults.data(forKey: key) {
            if let preferences = try? JSONDecoder().decode(ActivityPreferences.self, from: data) { return preferences }
            if migrating { defaults.set(data, forKey: key + ".unreadable") }
            return ActivityPreferences()
        }
        let preferences = legacy(defaults)
        if migrating {
            preferences.save(to: defaults)
            for key in ["activity.enabled", "activity.idleMinutes", "activity.repositories"] {
                defaults.removeObject(forKey: key)
            }
        }
        return preferences
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    /// The settings of the version before sources became modules: idle, long timer, calendar and commits
    /// switches, and the repositories mapped to projects.
    private static func legacy(_ defaults: UserDefaults) -> ActivityPreferences {
        struct Repository: Decodable {
            var path: String
            var projectId: UUID?
        }
        var preferences = ActivityPreferences()
        let enabled = Set(defaults.stringArray(forKey: "activity.enabled") ?? [])
        let renamed = ["idle": "idle", "calendar": "calendar", "commits": "git"]
        preferences.sources = Set(enabled.compactMap { renamed[$0].map { SourceID($0) } })
        preferences.asksAboutLongTimers = enabled.contains("longTimer")
        if defaults.integer(forKey: "activity.idleMinutes") > 0 {
            preferences.idleMinutes = defaults.integer(forKey: "activity.idleMinutes")
        }
        let repositories =
            defaults.data(forKey: "activity.repositories").flatMap {
                try? JSONDecoder().decode([Repository].self, from: $0)
            } ?? []
        preferences.folders = repositories.map { WorkFolder(path: $0.path, target: $0.projectId.map { .project($0) }) }
        return preferences
    }
}
