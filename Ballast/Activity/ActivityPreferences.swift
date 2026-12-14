import ActivityKit
import Foundation

/// What the user chose for activity: the sources on, the folders and rules, what is never recorded, and how
/// the suggestions behave. Kept in the user defaults as one value.
struct ActivityPreferences: Codable, Equatable {
    /// Every source is off until the user turns it on.
    var sources: Set<SourceID> = []
    var folders: [WorkFolder] = []
    var rules: [AttributionRule] = []
    var exclusions = Exclusions.defaults
    /// Nothing is read until then.
    var pausedUntil: Date?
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
    var context: SourceContext { SourceContext(folders: folders, exclusions: exclusions) }

    init() {}

    // A value saved by an earlier version lacks the newer keys: each falls back to its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ActivityPreferences()
        sources = try c.decodeIfPresent(Set<SourceID>.self, forKey: .sources) ?? defaults.sources
        folders = try c.decodeIfPresent([WorkFolder].self, forKey: .folders) ?? defaults.folders
        rules = try c.decodeIfPresent([AttributionRule].self, forKey: .rules) ?? defaults.rules
        exclusions = try c.decodeIfPresent(Exclusions.self, forKey: .exclusions) ?? defaults.exclusions
        pausedUntil = try c.decodeIfPresent(Date.self, forKey: .pausedUntil)
        retentionDays = try c.decodeIfPresent(Int.self, forKey: .retentionDays) ?? defaults.retentionDays
        idleMinutes = try c.decodeIfPresent(Int.self, forKey: .idleMinutes) ?? defaults.idleMinutes
        proposesStarts = try c.decodeIfPresent(Bool.self, forKey: .proposesStarts) ?? defaults.proposesStarts
        untrackedMinutes =
            c.contains(.untrackedMinutes)
            ? try c.decodeIfPresent(Int.self, forKey: .untrackedMinutes) : defaults.untrackedMinutes
        asksAboutLongTimers =
            try c.decodeIfPresent(Bool.self, forKey: .asksAboutLongTimers) ?? defaults.asksAboutLongTimers
        describesOnStop = try c.decodeIfPresent(Bool.self, forKey: .describesOnStop) ?? defaults.describesOnStop
        summarizer = try c.decodeIfPresent(SummarizerKind.self, forKey: .summarizer)
    }

    // MARK: Storage

    private static let key = "activity.preferences"

    static func load(from defaults: UserDefaults = .standard) -> ActivityPreferences {
        if let data = defaults.data(forKey: key),
            let preferences = try? JSONDecoder().decode(ActivityPreferences.self, from: data)
        {
            return preferences
        }
        return legacy(defaults)
    }

    /// Saves, and forgets the earlier version's settings it replaces.
    func save(to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
        for key in ["activity.enabled", "activity.idleMinutes", "activity.repositories"] {
            defaults.removeObject(forKey: key)
        }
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
        preferences.folders = repositories.map { WorkFolder(path: $0.path, projectId: $0.projectId) }
        return preferences
    }
}
