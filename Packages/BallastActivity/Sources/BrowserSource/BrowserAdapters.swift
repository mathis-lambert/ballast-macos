import Foundation

/// How to ask one browser for its front tab. One adapter per browser; adding a browser is adding one here.
public protocol BrowserAdapter: Sendable {
    var bundleID: String { get }
    /// AppleScript that returns the front tab's URL and title on two lines, or nothing (no window, a private
    /// window).
    var script: String { get }
}

struct Safari: BrowserAdapter {
    let bundleID = "com.apple.Safari"
    var script: String {
        """
        tell application id "\(bundleID)"
            if (count of windows) is 0 then return ""
            set theTab to current tab of front window
            return (URL of theTab) & linefeed & (name of theTab)
        end tell
        """
    }
}

/// Chrome, Brave and Edge share Chromium's dictionary, incognito windows included.
struct Chromium: BrowserAdapter {
    let bundleID: String
    var script: String {
        """
        tell application id "\(bundleID)"
            if (count of windows) is 0 then return ""
            if mode of front window is "incognito" then return ""
            set theTab to active tab of front window
            return (URL of theTab) & linefeed & (title of theTab)
        end tell
        """
    }
}

/// Arc speaks Chromium's tabs without its window modes.
struct Arc: BrowserAdapter {
    let bundleID = "company.thebrowser.Browser"
    var script: String {
        """
        tell application id "\(bundleID)"
            if (count of windows) is 0 then return ""
            set theTab to active tab of front window
            return (URL of theTab) & linefeed & (title of theTab)
        end tell
        """
    }
}

extension BrowserSource {
    /// The browsers it reads.
    public static let adapters: [any BrowserAdapter] = [
        Safari(), Chromium(bundleID: "com.google.Chrome"), Arc(), Chromium(bundleID: "com.brave.Browser"),
        Chromium(bundleID: "com.microsoft.edgemac"),
    ]
}
