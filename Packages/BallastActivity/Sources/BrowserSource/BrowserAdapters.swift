import Foundation

/// How to ask one browser for its front tab: Safari's dictionary, or Chromium's (Chrome, Brave, Edge, and Arc
/// with its own private-window flag). Adding a browser is adding one line to `all`.
struct Browser: Sendable, Hashable {
    let bundleID: String
    /// "current tab" (Safari) or "active tab" (Chromium).
    var tab = "active tab"
    /// "name" (Safari) or "title" (Chromium).
    var title = "title"
    /// The condition that makes the front window private, as the browser's dictionary says it; nil when the
    /// browser doesn't tell (Safari).
    var isPrivate: String? = "mode of front window is \"incognito\""

    static let all = [
        // Safari's scripting doesn't say which windows are private: their tabs can't be told apart.
        Browser(bundleID: "com.apple.Safari", tab: "current tab", title: "name", isPrivate: nil),
        Browser(bundleID: "com.google.Chrome"),
        // Arc has no window modes but flags its private windows; a version without the flag errors out, and
        // nothing is read from it then.
        Browser(bundleID: "company.thebrowser.Browser", isPrivate: "incognito of front window"),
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
            \(isPrivate.map { "if \($0) then return \"\"" } ?? "")
            set theTab to \(tab) of front window
            return (URL of theTab) & linefeed & (\(title) of theTab)
        end tell
        end timeout
        """
    }
}
