import Foundation

/// What a folder or a rule links work to: a whole client ("Hybird"), or one of its projects ("Hybird · Ellie").
public enum Target: Codable, Sendable, Hashable {
    case client(UUID)
    case project(UUID)

    /// The project, for a project target.
    public var projectId: UUID? {
        if case .project(let id) = self { id } else { nil }
    }

    /// The client, for a client target.
    public var clientId: UUID? {
        if case .client(let id) = self { id } else { nil }
    }

    private enum CodingKeys: String, CodingKey { case client, project }

    /// Stored as `{"project": id}` or `{"client": id}`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try c.decodeIfPresent(UUID.self, forKey: .project) {
            self = .project(id)
        } else {
            self = .client(try c.decode(UUID.self, forKey: .client))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .client(let id): try c.encode(id, forKey: .client)
        case .project(let id): try c.encode(id, forKey: .project)
        }
    }
}

/// The key earlier versions stored a project under, read as a project target so nothing is lost.
private enum LegacyKeys: String, CodingKey { case projectId }

/// A folder the user works in, watched for changes and maybe linked to a client or a project ("~/Code/hybird" →
/// Hybird).
public struct WorkFolder: Codable, Sendable, Hashable, Identifiable {
    public var path: String
    public var target: Target?
    public var id: String { path }
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }

    public init(path: String, target: Target? = nil) {
        self.path = path
        self.target = target
    }

    private enum CodingKeys: String, CodingKey { case path, target }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        target =
            try c.decodeIfPresent(Target.self, forKey: .target)
            ?? decoder.container(keyedBy: LegacyKeys.self).decodeIfPresent(UUID.self, forKey: .projectId).map {
                .project($0)
            }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path)
        try c.encodeIfPresent(target, forKey: .target)
    }

    /// Folders whose changes are tools at work, not the user: version control internals, dependencies, builds.
    static let noise: Set<String> = [
        ".git", ".hg", ".svn", "node_modules", ".build", "build", "DerivedData", "dist", ".next", ".nuxt", "target",
        "Pods", ".swiftpm", "__pycache__", ".venv", "venv", ".cache", ".idea", ".turbo", "coverage", ".gradle",
    ]

    /// The path with a trailing slash: what everything inside it starts with.
    public var root: String { path.hasSuffix("/") ? path : path + "/" }

    /// Whether a change at `path`, inside this folder, is noise rather than the user's work.
    public func ignores(_ path: String) -> Bool {
        guard contains(path) else { return true }
        let components = path.dropFirst(path.count > self.path.count ? self.path.count : 0).split(separator: "/")
        return components.last == ".DS_Store" || components.contains { Self.noise.contains(String($0)) }
    }

    /// Whether `other` is this folder or inside it.
    public func contains(_ other: String) -> Bool { other == path || other.hasPrefix(root) }
}

extension [WorkFolder] {
    /// The innermost folder `path` is in, if any: "~/Code/hybird/ellie" before "~/Code/hybird".
    public func folder(containing path: String) -> WorkFolder? {
        filter { $0.contains(path) }.max { $0.root.count < $1.root.count }
    }
}

/// "When the app, the website or the window title is …, it's this client, or this project."
public struct AttributionRule: Codable, Sendable, Hashable, Identifiable {
    public enum Match: String, Codable, Sendable {
        /// A bundle identifier ("com.figma.Desktop").
        case app
        /// A domain and its subdomains ("hybird.atlassian.net").
        case domain
        /// Words in a window or tab title, ignoring case.
        case title
    }

    public var id: UUID
    public var match: Match
    public var pattern: String
    public var target: Target

    public init(id: UUID = UUID(), match: Match, pattern: String, target: Target) {
        self.id = id
        self.match = match
        self.pattern = pattern
        self.target = target
    }

    private enum CodingKeys: String, CodingKey { case id, match, pattern, target }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        match = try c.decode(Match.self, forKey: .match)
        pattern = try c.decode(String.self, forKey: .pattern)
        if let target = try c.decodeIfPresent(Target.self, forKey: .target) {
            self.target = target
        } else {
            target = .project(try decoder.container(keyedBy: LegacyKeys.self).decode(UUID.self, forKey: .projectId))
        }
    }

    func matches(_ event: ActivityEvent) -> Bool {
        let pattern = pattern.trimmingCharacters(in: .whitespaces)
        guard !pattern.isEmpty else { return false }
        switch match {
        case .app: return event.app?.caseInsensitiveCompare(pattern) == .orderedSame
        case .domain: return event.host.map { Exclusions.host($0, isWithin: pattern.lowercased()) } ?? false
        case .title: return event.title?.range(of: pattern, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

/// Which client or project an event belongs to, from the work folders and the rules.
///
/// The most specific match wins, whatever it targets: a file in a folder nested in another linked folder belongs to
/// the inner one, so "~/Code/hybird" → Hybird and "~/Code/hybird/ellie" → Hybird · Ellie give a file in `ellie` to
/// the project and every other file to the client. A project target is never preferred over a client target
/// otherwise; among rules, the first that matches wins.
public struct Attribution: Sendable, Equatable {
    public var folders: [WorkFolder]
    public var rules: [AttributionRule]

    public init(folders: [WorkFolder] = [], rules: [AttributionRule] = []) {
        self.folders = folders
        self.rules = rules
    }

    /// In order: a file inside a linked folder (the innermost), a repository named like a linked folder, a rule,
    /// then a linked folder's name in a window title ("Package.swift — hybird-api").
    public func target(for event: ActivityEvent) -> Target? {
        let linked = folders.filter { $0.target != nil }
        if let path = event.path, let folder = linked.folder(containing: path) { return folder.target }
        if let repository = event.hints.repository, let target = target(forRepository: repository) { return target }
        if let rule = rules.first(where: { $0.matches(event) }) { return rule.target }
        if event.kind == .focus, let title = event.title {
            return linked.first { $0.name.count >= 4 && Self.title(title, names: $0.name) }?.target
        }
        return nil
    }

    /// The linked folder named like `repository` ("ballast-macos", or "mathis/ballast-macos" from a server).
    public func target(forRepository repository: String) -> Target? {
        let name = HintReader.repositoryName(repository)
        return folders.first { $0.target != nil && $0.name.lowercased() == name }?.target
    }

    /// The work folder an event happened in, linked or not.
    public func folder(for event: ActivityEvent) -> WorkFolder? { event.path.flatMap(folders.folder(containing:)) }

    /// `name` as a whole word of `title`.
    static func title(_ title: String, names name: String) -> Bool {
        title.components(separatedBy: CharacterSet.alphanumerics.union(["-", "_", "."]).inverted)
            .contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }
}

/// What is never recorded: apps and websites the user lists (password managers, banks, messages by default).
/// An excluded event is dropped before it is stored.
public struct Exclusions: Codable, Sendable, Hashable {
    /// Bundle identifiers.
    public var apps: [String]
    /// Domains (with their subdomains), or a word any part of the host may contain ("bank").
    public var domains: [String]

    public init(apps: [String], domains: [String]) {
        self.apps = apps
        self.domains = domains
    }

    public static let defaults = Exclusions(
        apps: [
            "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.apple.Passwords",
            "com.apple.keychainaccess", "com.dashlane.dashlanephonefinal", "com.apple.MobileSMS", "com.apple.mail",
            "net.whatsapp.WhatsApp", "org.whispersystems.signal-desktop",
        ],
        domains: [
            "bank", "banque", "paypal.com", "revolut.com", "qonto.com", "n26.com", "wise.com", "boursorama.com",
            "impots.gouv.fr", "ameli.fr", "1password.com", "bitwarden.com",
        ])

    public func excludes(_ event: ActivityEvent) -> Bool {
        excludes(app: event.app) || event.host.map(excludes(host:)) ?? false
    }

    public func excludes(app: String?) -> Bool {
        guard let app else { return false }
        return apps.contains { $0.caseInsensitiveCompare(app) == .orderedSame }
    }

    public func excludes(host: String) -> Bool {
        let host = host.lowercased()
        return domains.contains { entry in
            let entry = entry.lowercased().trimmingCharacters(in: .whitespaces)
            guard !entry.isEmpty else { return false }
            return entry.contains(".") ? Self.host(host, isWithin: entry) : host.contains(entry)
        }
    }

    static func host(_ host: String, isWithin domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }
}
