import ActivityKit
import AgentSessionSource
import AppFocusSource
import BrowserSource
import CalendarSource
import GitSource
import IdleSource
import WindowTitleSource
import WorkFolderSource

extension SourceRegistry {
    /// The sources Ballast offers, in the order Settings lists them. A new source is a module of
    /// `Packages/BallastActivity` and one line here.
    static var standard: SourceRegistry {
        var registry = SourceRegistry()
        registry.register(
            AppFocusSource.self, title: String(localized: "App in front"),
            detail: String(localized: "Which app you use and for how long."), symbol: "macwindow")
        registry.register(
            WindowTitleSource.self, title: String(localized: "Window titles"),
            detail: String(localized: "The title of the window in front and the document it shows."),
            symbol: "textformat")
        registry.register(
            BrowserSource.self, title: String(localized: "Browser tabs"),
            detail: String(
                localized:
                    "The address and title of the tab in front in Safari, Chrome, Arc, Brave or Edge. Private windows are skipped, except in Safari, which doesn’t say which are private: exclude Safari to keep them out."
            ), symbol: "safari")
        registry.register(
            WorkFolderSource.self, title: String(localized: "Work folders"),
            detail: String(localized: "Which files change in the folders below, never their content."),
            symbol: "folder")
        registry.register(
            GitSource.self, title: String(localized: "Commits"),
            detail: String(
                localized:
                    "Your commits in the work folders’ git repositories, up to two levels inside: times, branches, subjects."
            ),
            symbol: "arrow.triangle.branch", tint: "teal",
            words: { work in (work.title, String(localized: "\(work.count) commits in \(work.place ?? "")")) })
        registry.register(
            CalendarSource.self, title: String(localized: "Calendar"),
            detail: String(localized: "Times and titles of the last 7 days’ events."), symbol: "calendar",
            tint: "coral",
            words: { work in
                (
                    work.title.isEmpty ? String(localized: "Calendar event") : work.title,
                    String(localized: "From your calendar")
                )
            })
        registry.register(
            IdleSource.self, title: String(localized: "Time away"),
            detail: String(localized: "How long since the last input, the screen locking and the Mac sleeping."),
            symbol: "moon.zzz")
        registry.register(
            AgentSessionSource.self, title: String(localized: "Agent sessions"),
            detail: String(
                localized:
                    "When Claude Code and Codex work in your work folders, and when you ask them something: times, your first request and the names of the files they edit. Never code or conversations."
            ), symbol: "terminal")
        return registry
    }
}
