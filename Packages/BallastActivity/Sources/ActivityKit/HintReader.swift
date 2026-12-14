import Foundation

/// Reads hints out of what sources see: issue keys in titles and branches, a repository's current branch, a URL
/// stripped of what may carry secrets.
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

    /// The repository holding `path` (its top folder's name) and the branch checked out, read from `.git/HEAD`
    /// without running git.
    public static func repository(containing path: String) -> (name: String, branch: String?)? {
        var folder = URL(fileURLWithPath: path)
        let manager = FileManager.default
        while folder.path != "/" {
            let git = folder.appending(path: ".git")
            if manager.fileExists(atPath: git.path) {
                return (folder.lastPathComponent, branch(at: git))
            }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    private static func branch(at git: URL) -> String? {
        var head = git.appending(path: "HEAD")
        // A worktree: `.git` is a file pointing at the real git folder.
        if let pointer = try? String(contentsOf: git, encoding: .utf8), pointer.hasPrefix("gitdir: ") {
            let target = pointer.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines)
            head = URL(fileURLWithPath: target, relativeTo: git.deletingLastPathComponent()).appending(path: "HEAD")
        }
        guard let content = try? String(contentsOf: head, encoding: .utf8) else { return nil }
        let line = content.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.hasPrefix("ref: refs/heads/") ? String(line.dropFirst(16)) : nil
    }

    /// Hints for a file or folder inside a work folder: the repository, its branch and an issue in the branch.
    public static func hints(forPath path: String, folder: String?) -> Hints {
        let repository = repository(containing: path)
        return Hints(
            repository: repository?.name, branch: repository?.branch, issue: issue(in: repository?.branch),
            folder: folder)
    }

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
