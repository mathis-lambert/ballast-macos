import Foundation

/// What a folder or a rule links work to: a whole client ("Hybird"), or one of its projects ("Hybird · Ellie").
/// Ordered (clients first, then by id) only so ties break the same way every time.
public enum Target: Sendable, Hashable, Comparable {
    case client(UUID)
    case project(UUID)

    /// From how folders and rules store it: `projectId` for a project, else `clientId` for a whole client.
    init?(projectId: UUID?, clientId: UUID?) {
        if let projectId {
            self = .project(projectId)
        } else if let clientId {
            self = .client(clientId)
        } else {
            return nil
        }
    }

    var stored: (projectId: UUID?, clientId: UUID?) {
        switch self {
        case .client(let id): (nil, id)
        case .project(let id): (id, nil)
        }
    }
}

/// A folder the user works in, watched for changes and maybe linked to a client or a project ("~/Code/hybird" →
/// Hybird). Stored flat, `projectId` or `clientId`, so a build that knows only projects still reads its folders.
public struct WorkFolder: Codable, Sendable, Hashable, Identifiable {
    public var path: String
    private var projectId: UUID?
    private var clientId: UUID?
    public var id: String { path }
    public var name: String { URL(fileURLWithPath: path).lastPathComponent }

    public init(path: String, target: Target? = nil) {
        self.path = path
        self.target = target
    }

    public var target: Target? {
        get { Target(projectId: projectId, clientId: clientId) }
        set { (projectId, clientId) = newValue?.stored ?? (nil, nil) }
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

/// Where a path is: the innermost work folder it is in, and what that place is linked to, which is the innermost
/// linked folder around it (the folder itself, or one it is nested in).
public struct Place: Sendable, Hashable {
    public var folder: WorkFolder
    public var target: Target?
}

extension [WorkFolder] {
    /// The innermost folder first: "~/Code/hybird/ellie" before "~/Code/hybird".
    public var innermostFirst: [WorkFolder] { sorted { $0.root.count > $1.root.count } }

    /// Where `path` is, in folders sorted `innermostFirst`: one pass for the folder and its target.
    public func place(of path: String) -> Place? {
        var place: Place?
        for folder in self where folder.contains(path) {
            if place == nil { place = Place(folder: folder, target: nil) }
            if let target = folder.target {
                place?.target = target
                break
            }
        }
        return place
    }
}

/// "When the app, the website or the window title is …, it's this client, or this project." Stored flat like a
/// folder; a rule linked to nothing doesn't decode.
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
    private var projectId: UUID?
    private var clientId: UUID?

    public init(id: UUID = UUID(), match: Match, pattern: String, target: Target) {
        self.id = id
        self.match = match
        self.pattern = pattern
        (projectId, clientId) = target.stored
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        match = try c.decode(Match.self, forKey: .match)
        pattern = try c.decode(String.self, forKey: .pattern)
        projectId = try c.decodeIfPresent(UUID.self, forKey: .projectId)
        clientId = try c.decodeIfPresent(UUID.self, forKey: .clientId)
        guard projectId != nil || clientId != nil else {
            throw DecodingError.dataCorruptedError(
                forKey: .projectId, in: c, debugDescription: "A rule links to nothing")
        }
    }

    /// Never nil: every way to make a rule sets one.
    public var target: Target {
        get { Target(projectId: projectId, clientId: clientId)! }
        set { (projectId, clientId) = newValue.stored }
    }

    func matches(_ event: ActivityEvent) -> Bool {
        let pattern = pattern.trimmingCharacters(in: .whitespaces)
        guard !pattern.isEmpty else { return false }
        switch match {
        case .app: return event.app?.caseInsensitiveCompare(pattern) == .orderedSame
        case .domain:
            guard let host = event.host, let domain = Exclusions.site(from: pattern) else { return false }
            return Exclusions.host(host, isWithin: domain)
        case .title: return event.title?.range(of: pattern, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

/// Which client or project an event belongs to, from the work folders and the rules.
///
/// The most specific match wins, whatever it targets: a file in a folder nested in another linked folder belongs to
/// the inner one, so "~/Code/hybird" → Hybird and "~/Code/hybird/ellie" → Hybird · Ellie give a file in `ellie` to
/// the project and every other file to the client; an unlinked folder nested in a linked one takes the linked one's
/// target. A project target is never preferred over a client target otherwise; among rules, the first that matches
/// wins.
public struct Attribution: Sendable, Equatable {
    public let folders: [WorkFolder]
    public let rules: [AttributionRule]
    /// `folders`, innermost first, for `place(of:)`.
    private let nested: [WorkFolder]

    public init(folders: [WorkFolder] = [], rules: [AttributionRule] = []) {
        self.folders = folders
        self.rules = rules
        nested = folders.innermostFirst
    }

    /// An event's target and the work folder it happened in.
    public struct Attributed: Sendable, Equatable {
        public var target: Target?
        public var place: Place?
    }

    /// In order: a file inside a work folder (the innermost linked one around it), a repository named like a linked
    /// folder, a rule, then a linked folder's name in a window title ("Package.swift — hybird-api").
    public func attribute(_ event: ActivityEvent) -> Attributed {
        let place = event.path.flatMap(nested.place(of:))
        if let target = place?.target { return Attributed(target: target, place: place) }
        return Attributed(target: target(beyondFolders: event), place: place)
    }

    public func target(for event: ActivityEvent) -> Target? { attribute(event).target }

    /// Where `path` is (see `Place`).
    public func place(of path: String) -> Place? { nested.place(of: path) }

    private func target(beyondFolders event: ActivityEvent) -> Target? {
        if let repository = event.hints.repository, let target = target(forRepository: repository) { return target }
        if let rule = rules.first(where: { $0.matches(event) }) { return rule.target }
        if event.kind == .focus, let title = event.title {
            return folders.first { $0.target != nil && $0.name.count >= 4 && Self.title(title, names: $0.name) }?
                .target
        }
        return nil
    }

    /// The linked folder named like `repository` ("ballast-macos", or "mathis/ballast-macos" from a server).
    public func target(forRepository repository: String) -> Target? {
        let name = HintReader.repositoryName(repository)
        return folders.first { $0.target != nil && $0.name.lowercased() == name }?.target
    }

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
            guard let entry = Self.site(from: entry) else { return false }
            return entry.contains(".") ? Self.host(host, isWithin: entry) : host.contains(entry)
        }
    }

    /// The site someone typed or pasted, as it is matched: "https://www.mybank.com/login" → "mybank.com",
    /// "bank" → "bank". Nil when there is none in it.
    public static func site(from text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        text = String(text.prefix { !"/?#".contains($0) })
        if let user = text.lastIndex(of: "@") { text = String(text[text.index(after: user)...]) }
        text = String(text.prefix { $0 != ":" })
        for prefix in ["*.", "www."] where text.hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !text.isEmpty, text.allSatisfy({ $0.isLetter || $0.isNumber || "-._".contains($0) }) else { return nil }
        return text
    }

    static func host(_ host: String, isWithin domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }
}
