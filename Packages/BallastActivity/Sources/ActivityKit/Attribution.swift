import Foundation

/// A folder the user works in, watched for changes and maybe linked to a project ("~/Code/hybird" → Hybird ·
/// Ellie).
public struct WorkFolder: Codable, Sendable, Hashable, Identifiable {
    public var path: String
    public var projectId: UUID?
    public var id: String { path }
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }

    public init(path: String, projectId: UUID? = nil) {
        self.path = path
        self.projectId = projectId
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
    /// The folder `path` is in, if any.
    public func folder(containing path: String) -> WorkFolder? { first { $0.contains(path) } }
}

/// "When the app, the website or the window title is …, it's this project."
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
    public var projectId: UUID

    public init(id: UUID = UUID(), match: Match, pattern: String, projectId: UUID) {
        self.id = id
        self.match = match
        self.pattern = pattern
        self.projectId = projectId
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

/// Which project an event belongs to, from the work folders and the rules.
public struct Attribution: Sendable, Equatable {
    public var folders: [WorkFolder]
    public var rules: [AttributionRule]

    public init(folders: [WorkFolder] = [], rules: [AttributionRule] = []) {
        self.folders = folders
        self.rules = rules
    }

    /// In order: a file inside a linked folder, a repository named like a linked folder, a rule, then a linked
    /// folder's name in a window title ("Package.swift — hybird-api").
    public func project(for event: ActivityEvent) -> UUID? {
        let linked = folders.filter { $0.projectId != nil }
        if let path = event.path, let folder = linked.folder(containing: path) { return folder.projectId }
        if let repository = event.hints.repository, let id = project(forRepository: repository) { return id }
        if let rule = rules.first(where: { $0.matches(event) }) { return rule.projectId }
        if event.kind == .focus, let title = event.title {
            return linked.first { $0.name.count >= 4 && Self.title(title, names: $0.name) }?.projectId
        }
        return nil
    }

    /// The linked folder named like `repository` ("ballast-macos", or "mathis/ballast-macos" from a server).
    public func project(forRepository repository: String) -> UUID? {
        let name = HintReader.repositoryName(repository)
        return folders.first { $0.projectId != nil && $0.name.lowercased() == name }?.projectId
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
