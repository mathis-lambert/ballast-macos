import Foundation

/// Reads hints out of what sources see, from strings only: issue keys in titles and branches, a repository's
/// name, a URL stripped of what may carry secrets. (Reading `.git` is `SourceSupport`'s.)
public enum HintReader {
    /// Standards that look like issue keys.
    static let notIssues: Set<String> = [
        "UTF", "ISO", "SHA", "RFC", "MD5", "AES", "RSA", "TLS", "SSL", "WCAG", "GPT", "COVID",
    ]

    /// "ENG-142" in "feat/ENG-142-onboarding" or "ENG-142 Onboarding flow — Linear"; "#42" in a GitHub issue or
    /// pull request URL, as "repo#42".
    public static func issue(in text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        for match in text.matches(of: /\b([A-Z][A-Z0-9]{1,9})-([0-9]{1,6})\b/)
        where !notIssues.contains(String(match.1)) {
            return String(match.0)
        }
        if let match = text.firstMatch(of: /github\.com\/[^\/]+\/([^\/]+)\/(?:issues|pull)\/([0-9]+)/) {
            return "\(match.1)#\(match.2)"
        }
        return nil
    }

    /// A repository's name: "ballast-macos" for "mathis/ballast-macos" (from a server) or "ballast-macos" (a
    /// folder), lowercased so both compare.
    public static func repositoryName(_ repository: String) -> String {
        (repository.split(separator: "/").last.map(String.init) ?? repository).lowercased()
    }

    /// Branches every repository has: they tie nothing together.
    public static let trunks: Set<String> = ["main", "master", "develop", "trunk"]

    /// The page without its query or fragment, which may carry tokens or searches.
    public static func sanitized(_ url: String?) -> String? {
        guard let url, var components = URLComponents(string: url), components.scheme?.hasPrefix("http") == true
        else { return nil }
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        return components.string
    }
}
