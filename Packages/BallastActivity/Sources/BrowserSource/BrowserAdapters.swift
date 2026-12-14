import Foundation

/// How to ask one browser for its front tab: Safari's dictionary, or Chromium's (Chrome, Brave, Edge, and Arc
/// without window modes). Adding a browser is adding one line to `all`.
struct Browser: Sendable, Hashable {
    let bundleID: String
    /// "current tab" (Safari) or "active tab" (Chromium).
    var tab = "active tab"
    /// "name" (Safari) or "title" (Chromium).
    var title = "title"
    /// Whether its windows have an incognito mode to skip.
    var skipsIncognito = true

    static let all = [
        Browser(bundleID: "com.apple.Safari", tab: "current tab", title: "name", skipsIncognito: false),
        Browser(bundleID: "com.google.Chrome"),
        Browser(bundleID: "company.thebrowser.Browser", skipsIncognito: false),
        Browser(bundleID: "com.brave.Browser"),
        Browser(bundleID: "com.microsoft.edgemac"),
    ]

    /// AppleScript that returns the front tab's URL and title on two lines, or nothing (no window, a private
    /// window).
    var script: String {
        """
        with timeout of 2 seconds
        tell application id "\(bundleID)"
            if (count of windows) is 0 then return ""
            \(skipsIncognito ? "if mode of front window is \"incognito\" then return \"\"" : "")
            set theTab to \(tab) of front window
            return (URL of theTab) & linefeed & (\(title) of theTab)
        end tell
        end timeout
        """
    }
}
