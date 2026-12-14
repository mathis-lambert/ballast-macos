import ActivityKit
import AppKit
import BallastCore
import SwiftUI

/// Something a palette line can do. The first action of a line runs on Return, the second on ⌘Return; all of
/// them are listed under ⌘K, with their own keys.
struct PaletteAction: Identifiable {
    let id: String
    let title: String
    let symbol: String
    var key: PaletteKey? = nil
    var destructive = false
    let run: () -> Void
}

/// A key with ⌘ (and maybe ⇧), as the palette matches and draws it.
struct PaletteKey: Equatable {
    /// `charactersIgnoringModifiers`, lowercased: "e", "\r", "\u{7F}" (delete).
    let character: String
    var shift = false
    var label: String {
        let key =
            switch character {
            case "\r": "↩"
            case "\u{7F}": "⌫"
            default: character.uppercased()
            }
        return "⌘" + (shift ? "⇧" : "") + key
    }
    static let edit = PaletteKey(character: "e")
    static let duplicate = PaletteKey(character: "d")
    static let delete = PaletteKey(character: "\u{7F}")
    static let new = PaletteKey(character: "n")
    static let web = PaletteKey(character: "o")
    static let settings = PaletteKey(character: ",")
    static let secondary = PaletteKey(character: "\r")
}

/// One line of the palette.
struct PaletteItem: Identifiable {
    enum Section: Int { case record, timer, review, recent, project, command }
    let id: String
    let section: Section
    let title: String
    var subtitle: String? = nil
    var symbol: String
    var tint: Color? = nil
    /// Right-aligned: a duration, a count.
    var accessory: String? = nil
    /// The running session, whose clock ticks on the right.
    var live: TimeEntry? = nil
    /// Extra text the search matches.
    var keywords = ""
    var actions: [PaletteAction]
}

/// The palette's state and its keyboard. One per opening: the window builds a fresh one each time.
@MainActor @Observable
final class PaletteController {
    let model: AppModel
    let activity: ActivityCenter
    @ObservationIgnored var close: () -> Void = {}
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            highlighted = 0
            error = nil
            actionsOpen = false
        }
    }
    var highlighted = 0
    var actionsOpen = false {
        didSet { actionHighlighted = 0 }
    }
    var actionHighlighted = 0
    var error: String?
    /// The session form, pushed over the list.
    var editor: EntryEditorRequest?
    /// The editor was where the palette opened: Escape closes instead of going back.
    var openedOnEditor = false
    var saveSignal = 0
    /// Bumped by the window once it is key, so the search field takes focus.
    var focusRequest = 0

    init(model: AppModel, activity: ActivityCenter, editor: EntryEditorRequest? = nil) {
        self.model = model
        self.activity = activity
        self.editor = editor
        openedOnEditor = editor != nil
    }

    /// The highlighted line among `items`.
    func current(in items: [PaletteItem]) -> PaletteItem? {
        items.indices.contains(highlighted) ? items[highlighted] : nil
    }

    // MARK: Keyboard

    /// Handles a key down in the palette's window. Returns false to let the text field have it.
    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = flags.contains(.command)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        let isEscape = event.keyCode == 53
        let isDown = event.keyCode == 125
        let isUp = event.keyCode == 126
        if let textView = event.window?.firstResponder as? NSTextView, textView.hasMarkedText() { return false }

        if editor != nil {
            if isEscape {
                back()
            } else if command && key == "s" {
                saveSignal += 1
            } else {
                return false
            }
            return true
        }
        // One build of the lines per key.
        let items = self.items
        let actions = current(in: items)?.actions ?? []
        if command && key == "k" {
            if !actions.isEmpty { actionsOpen.toggle() }
            return true
        }
        if actionsOpen, !actions.isEmpty {
            if isDown {
                actionHighlighted = (actionHighlighted + 1) % actions.count
            } else if isUp {
                actionHighlighted = (actionHighlighted - 1 + actions.count) % actions.count
            } else if isEscape {
                actionsOpen = false
            } else if isReturn {
                // A sync can shorten the list while it is open.
                run(actions[min(actionHighlighted, actions.count - 1)])
            } else {
                return false
            }
            return true
        }
        if isDown || isUp {
            move(isDown ? 1 : -1, count: items.count)
            return true
        }
        if isEscape {
            if query.isEmpty { close() } else { query = "" }
            return true
        }
        if isReturn {
            let index = command ? 1 : 0
            if actions.indices.contains(index) { run(actions[index]) }
            return true
        }
        guard command else { return false }
        let pressed = PaletteKey(character: key, shift: flags.contains(.shift))
        if let action = (actions + commands.flatMap(\.actions)).first(where: { $0.key == pressed }) {
            run(action)
            return true
        }
        return false
    }

    private func move(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        highlighted = (highlighted + delta + count) % count
    }

    func run(_ action: PaletteAction) {
        actionsOpen = false
        action.run()
    }

    func back() {
        if openedOnEditor {
            close()
        } else {
            editor = nil
        }
    }

    private func open(_ request: EntryEditorRequest) {
        actionsOpen = false
        editor = request
    }

    // MARK: Lines

    var items: [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return timer + proposals + review + Array(recent.prefix(6)) + Array(projects.prefix(5)) + commands
        }
        let pool = timer + proposals + review + recent + projects + commands
        let found = pool.filter { matches($0, trimmed) }
        return (record(trimmed).map { [$0] } ?? []) + found.prefix(30)
    }

    /// What the typed line records, read like Ballast's quick entry: a duration or a range records a session,
    /// a project alone starts a timer.
    private func record(_ text: String) -> PaletteItem? {
        let parsed = model.parseQuick(text)
        guard let projectId = parsed.projectId else { return nil }
        let label = model.label(projectId)
        let zone = model.timeZone
        let tint = model.project(projectId)?.tint
        let submit = PaletteAction(id: "record", title: String(localized: "Record"), symbol: "return") {
            [unowned self] in
            if let problem = model.quickEntry(text, announce: true) {
                error = problem
            } else {
                close()
            }
        }
        let refine = PaletteAction(
            id: "refine", title: String(localized: "Edit before adding…"), symbol: "slider.horizontal.3",
            key: .secondary
        ) { [unowned self] in
            var request = EntryEditorRequest(projectId: projectId)
            request.title = parsed.title
            request.start = parsed.interval?.start
            request.end = parsed.interval?.end
            open(request)
        }
        if let interval = parsed.interval {
            return PaletteItem(
                id: "record", section: .record, title: parsed.title.isEmpty ? label : parsed.title,
                subtitle: "\(Display.span(interval.start, interval.end, zone: zone)) · \(label)",
                symbol: "plus", tint: tint, accessory: Display.duration(interval.duration),
                actions: [submit, refine])
        }
        return PaletteItem(
            id: "record", section: .record,
            title: parsed.title.isEmpty ? String(localized: "Start \(label)") : parsed.title,
            subtitle: String(localized: "Start a timer: \(label)"), symbol: "play.fill", tint: tint,
            actions: [submit, refine])
    }

    private var timer: [PaletteItem] {
        guard let running = model.running else { return [] }
        var actions = [
            PaletteAction(id: "stop", title: String(localized: "Stop the timer"), symbol: "stop.fill") {
                [unowned self] in
                model.stop(announce: true)
                close()
            },
            PaletteAction(id: "edit", title: String(localized: "Edit…"), symbol: "pencil", key: .edit) {
                [unowned self] in open(EntryEditorRequest(entry: running))
            },
        ]
        if !running.isBilled {
            actions.append(
                PaletteAction(
                    id: "discard", title: String(localized: "Discard the timer"), symbol: "trash", key: .delete,
                    destructive: true
                ) { [unowned self] in
                    model.delete(running)
                    close()
                })
        }
        return [
            PaletteItem(
                id: "running", section: .timer, title: running.displayTitle, subtitle: model.label(running.projectId),
                symbol: "record.circle", tint: model.project(running.projectId)?.tint ?? Theme.accent, live: running,
                keywords: "stop timer running", actions: actions)
        ]
    }

    /// The description proposed for the session that just stopped, then the starts the activity proposes.
    private var proposals: [PaletteItem] {
        var items: [PaletteItem] = []
        if let review = activity.review {
            let entry = review.entry
            let length = Display.duration(entry.seconds())
            switch review.state {
            case .writing:
                items.append(
                    PaletteItem(
                        id: "describe", section: .review, title: String(localized: "Writing a description…"),
                        subtitle: "\(length) · \(model.label(entry.projectId))", symbol: "text.append",
                        tint: Theme.accent, keywords: "describe description",
                        actions: [
                            PaletteAction(id: "skip", title: String(localized: "Skip"), symbol: "xmark", key: .delete) {
                                [unowned self] in activity.skip(review)
                            }
                        ]))
            case .ready(let summary, _):
                let continues = summary.continues.map { String(localized: "Continues “\($0.title)”") }
                items.append(
                    PaletteItem(
                        id: "describe", section: .review, title: summary.title,
                        subtitle: [continues, length, model.label(entry.projectId)].compactMap { $0 }
                            .joined(separator: " · "),
                        symbol: "text.append", tint: Theme.accent, keywords: "describe description",
                        actions: [
                            PaletteAction(
                                id: "accept", title: String(localized: "Use this description"), symbol: "checkmark"
                            ) { [unowned self] in activity.accept(review, title: summary.title) },
                            PaletteAction(id: "edit", title: String(localized: "Edit…"), symbol: "pencil", key: .edit) {
                                [unowned self] in
                                activity.edit(review)
                            },
                            PaletteAction(id: "skip", title: String(localized: "Skip"), symbol: "xmark", key: .delete) {
                                [unowned self] in activity.skip(review)
                            },
                        ]))
            }
        }
        for prompt in activity.prompts {
            items.append(
                PaletteItem(
                    id: "prompt-\(prompt.id)", section: .review, title: activity.headline(prompt),
                    subtitle: activity.detail(prompt), symbol: "play.circle",
                    tint: model.project(activity.project(of: prompt))?.tint ?? Theme.accent,
                    keywords: "start timer activity",
                    actions: [
                        PaletteAction(id: "start", title: activity.action(prompt), symbol: "play.fill") {
                            [unowned self] in
                            activity.accept(prompt)
                            close()
                        },
                        PaletteAction(id: "notNow", title: String(localized: "Not now"), symbol: "xmark", key: .delete)
                        {
                            [unowned self] in activity.notNow(prompt)
                        },
                    ]))
        }
        return items
    }

    private var review: [PaletteItem] {
        let zone = model.timeZone
        let suggestions = model.suggestions.map { suggestion -> PaletteItem in
            let when = Display.span(suggestion.start, suggestion.end, zone: zone)
            let dismiss = PaletteAction(
                id: "dismiss", title: String(localized: "Dismiss"), symbol: "xmark", key: .delete
            ) { [unowned self] in model.dismiss(suggestion) }
            var actions: [PaletteAction]
            switch suggestion.kind {
            case .idle:
                actions = [
                    PaletteAction(id: "remove", title: String(localized: "Remove idle time"), symbol: "scissors") {
                        [unowned self] in model.resolveIdle(suggestion, .remove)
                    },
                    PaletteAction(
                        id: "stopThen", title: String(localized: "Stop then"), symbol: "stop", key: .secondary
                    ) { [unowned self] in model.resolveIdle(suggestion, .stopAtIdle) },
                    PaletteAction(id: "keep", title: String(localized: "Keep"), symbol: "checkmark", key: .delete) {
                        [unowned self] in model.resolveIdle(suggestion, .keep)
                    },
                ]
            case .longTimer:
                actions = [
                    PaletteAction(id: "stopNow", title: String(localized: "Stop now"), symbol: "stop.fill") {
                        [unowned self] in
                        model.stop()
                        model.dismiss(suggestion)
                    },
                    PaletteAction(
                        id: "keepRunning", title: String(localized: "Keep running"), symbol: "play", key: .delete
                    ) { [unowned self] in model.dismiss(suggestion) },
                ]
            case .calendar, .commits:
                let edit = PaletteAction(
                    id: "review", title: String(localized: "Review and add…"), symbol: "pencil", key: .edit
                ) { [unowned self] in open(EntryEditorRequest(suggestion)) }
                if let projectId = suggestion.projectId {
                    actions = [
                        PaletteAction(
                            id: "add", title: String(localized: "Add to \(model.label(projectId))"), symbol: "plus"
                        ) { [unowned self] in model.accept(suggestion, projectId: projectId) },
                        edit, dismiss,
                    ]
                } else {
                    actions = [edit, dismiss]
                }
            }
            return PaletteItem(
                id: "suggestion-\(suggestion.id)", section: .review, title: suggestion.title,
                subtitle: [when, suggestion.detail].filter { !$0.isEmpty }.joined(separator: " · "),
                symbol: Self.symbol(suggestion.kind), tint: Self.tint(suggestion.kind),
                accessory: Display.duration(suggestion.interval.duration),
                keywords: "review suggestion", actions: actions)
        }
        let replaced = model.overwritten.map { record -> PaletteItem in
            var actions = [
                PaletteAction(id: "dismiss", title: String(localized: "Dismiss"), symbol: "xmark", key: .delete) {
                    [unowned self] in model.dismiss(record)
                }
            ]
            if record.reason != .frozen {
                actions.insert(
                    PaletteAction(
                        id: "restore", title: String(localized: "Restore this version"),
                        symbol: "arrow.uturn.backward"
                    ) { [unowned self] in model.restore(record) }, at: 0)
            }
            return PaletteItem(
                id: "replaced-\(record.id)", section: .review, title: record.snapshot.displayTitle,
                subtitle: Self.explanation(record, model: model),
                symbol: record.reason == .frozen ? "lock.doc" : "arrow.triangle.2.circlepath",
                keywords: "review replaced conflict", actions: actions)
        }
        return suggestions + replaced
    }

    private var recent: [PaletteItem] {
        model.resumable.prefix(30).map { entry in
            var actions = [
                PaletteAction(id: "continue", title: String(localized: "Continue"), symbol: "play.fill") {
                    [unowned self] in
                    model.start(projectId: entry.projectId, title: entry.title, announce: true)
                    close()
                },
                PaletteAction(
                    id: "edit", title: entry.isBilled ? String(localized: "View…") : String(localized: "Edit…"),
                    symbol: "pencil", key: .edit
                ) { [unowned self] in open(EntryEditorRequest(entry: entry)) },
                PaletteAction(
                    id: "duplicate", title: String(localized: "Duplicate"), symbol: "plus.square.on.square",
                    key: .duplicate
                ) { [unowned self] in
                    model.duplicate(entry)
                    close()
                },
            ]
            if !entry.isBilled {
                actions.append(
                    PaletteAction(
                        id: "delete", title: String(localized: "Delete"), symbol: "trash", key: .delete,
                        destructive: true
                    ) { [unowned self] in model.delete(entry) })
            }
            return PaletteItem(
                id: "session-\(entry.id)", section: .recent,
                title: model.lineTitle(entry),
                subtitle: [model.lineSubtitle(entry), Display.shortDay(entry.startedAt, zone: model.timeZone)]
                    .filter { !$0.isEmpty }.joined(separator: " · "),
                symbol: "circle.fill", tint: model.project(entry.projectId)?.tint,
                // Finished sessions: the length is fixed, so the list doesn't depend on the ticking clock.
                accessory: Display.duration(entry.seconds(at: entry.endedAt ?? entry.startedAt)),
                keywords: "continue resume",
                actions: actions)
        }
    }

    private var projects: [PaletteItem] {
        let recent = model.recentProjects
        let ordered =
            recent.compactMap { model.project($0) } + model.activeProjects.filter { !recent.contains($0.id) }
        let runningProject = model.running?.projectId
        return ordered.filter { $0.id != runningProject }.map { project in
            let client = model.client(project.clientId)
            return PaletteItem(
                id: "project-\(project.id)", section: .project, title: project.name, subtitle: client?.name,
                symbol: "circle.fill", tint: project.tint, keywords: client?.legalName ?? "",
                actions: [
                    PaletteAction(
                        id: "start",
                        title: runningProject == nil
                            ? String(localized: "Start the timer") : String(localized: "Switch to this project"),
                        symbol: "play.fill"
                    ) { [unowned self] in
                        model.start(projectId: project.id, announce: true)
                        close()
                    },
                    PaletteAction(
                        id: "add", title: String(localized: "Add a session…"), symbol: "plus", key: .secondary
                    ) { [unowned self] in open(EntryEditorRequest(projectId: project.id)) },
                ])
        }
    }

    var commands: [PaletteItem] {
        var result = [
            PaletteItem(
                id: "new", section: .command, title: String(localized: "Add a session…"), symbol: "plus",
                keywords: "new create record session",
                actions: [
                    PaletteAction(id: "new", title: String(localized: "Add a session…"), symbol: "plus", key: .new) {
                        [unowned self] in open(EntryEditorRequest())
                    }
                ])
        ]
        if model.account != nil {
            result.append(
                PaletteItem(
                    id: "web", section: .command, title: String(localized: "Open Ballast on the web"),
                    symbol: "safari", keywords: "browser web invoices calendar reports",
                    actions: [
                        PaletteAction(id: "web", title: String(localized: "Open"), symbol: "safari", key: .web) {
                            [unowned self] in
                            model.openWeb()
                            close()
                        }
                    ]))
            result.append(
                PaletteItem(
                    id: "sync", section: .command, title: String(localized: "Sync now"),
                    symbol: "arrow.triangle.2.circlepath", keywords: "refresh server",
                    actions: [
                        PaletteAction(
                            id: "sync", title: String(localized: "Sync now"), symbol: "arrow.triangle.2.circlepath"
                        ) { [unowned self] in
                            Task { await model.syncNow() }
                            model.showToast(String(localized: "Syncing"), symbol: "arrow.triangle.2.circlepath")
                            close()
                        }
                    ]))
        }
        if !activity.preferences.sources.isEmpty {
            let paused = activity.preferences.isPaused()
            result.append(
                PaletteItem(
                    id: "pause", section: .command,
                    title: paused
                        ? String(localized: "Resume activity tracking")
                        : String(localized: "Pause activity tracking for an hour"),
                    symbol: paused ? "play.circle" : "pause.circle", keywords: "privacy activity pause resume",
                    actions: [
                        PaletteAction(
                            id: "pause", title: paused ? String(localized: "Resume") : String(localized: "Pause"),
                            symbol: paused ? "play.circle" : "pause.circle"
                        ) { [unowned self] in
                            activity.pause(for: paused ? nil : 3600)
                            model.showToast(
                                paused
                                    ? String(localized: "Activity tracking resumed")
                                    : String(localized: "Activity tracking paused for an hour"),
                                symbol: paused ? "play.circle.fill" : "pause.circle.fill")
                            close()
                        }
                    ]))
        }
        result.append(
            PaletteItem(
                id: "settings", section: .command, title: String(localized: "Settings…"), symbol: "gearshape",
                keywords: "preferences shortcuts hotkeys menu bar suggestions",
                actions: [
                    PaletteAction(
                        id: "settings", title: String(localized: "Open Settings"), symbol: "gearshape",
                        key: .settings
                    ) { [unowned self] in
                        close()
                        openSettings()
                    }
                ]))
        return result
    }

    private func matches(_ item: PaletteItem, _ query: String) -> Bool {
        let haystack = [item.title, item.subtitle ?? "", item.keywords].joined(separator: " ")
        // Every word of the query must appear, in any order.
        return query.split(separator: " ").allSatisfy {
            haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    // MARK: Words and marks

    static func header(_ section: PaletteItem.Section) -> String {
        switch section {
        case .record: String(localized: "Record")
        case .timer: String(localized: "Running")
        case .review: String(localized: "To review")
        case .recent: String(localized: "Continue")
        case .project: String(localized: "Start a timer")
        case .command: String(localized: "Commands")
        }
    }

    static func symbol(_ kind: Suggestion.Kind) -> String {
        switch kind {
        case .idle: "moon.zzz.fill"
        case .longTimer: "hourglass"
        case .calendar: "calendar"
        case .commits: "arrow.triangle.branch"
        }
    }

    static func tint(_ kind: Suggestion.Kind) -> Color {
        switch kind {
        case .idle: ProjectTint.color("indigo")
        case .longTimer: Theme.warning
        case .calendar: ProjectTint.color("coral")
        case .commits: ProjectTint.color("teal")
        }
    }

    static func explanation(_ record: Overwritten, model: AppModel) -> String {
        let range = Display.range(record.snapshot, zone: model.timeZone)
        return switch record.reason {
        case .newerElsewhere: String(localized: "A later edit on another device replaced this Mac’s (\(range)).")
        case .replacedByThisMac: String(localized: "This Mac’s later edit replaced the server’s version (\(range)).")
        case .frozen: String(localized: "Billed by an issued invoice: the invoiced version stays.")
        case .deletedElsewhere: String(localized: "Deleted on another device. Restore adds it again.")
        case .refused:
            record.message.map { String(localized: "Refused: \($0)") }
                ?? String(localized: "The server refused this edit.")
        }
    }
}

/// Opens the Settings window from anywhere. SwiftUI only opens it through `openSettings`, which lives in a scene's
/// environment: the menu-bar label, always on screen, hands it over. A menu-bar app is never frontmost on its own,
/// so the window is brought forward once it exists.
@MainActor
enum SettingsOpener {
    static var action: OpenSettingsAction?
}

@MainActor
func openSettings() {
    NSApp.activate()
    SettingsOpener.action?()
    DispatchQueue.main.async {
        for window in NSApp.windows where window.identifier?.rawValue.contains("Settings") == true {
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
    }
}

// MARK: - View

/// Raycast's palette, for Ballast. Type a session ("1h30 review Acme") and Return records it; or pick a line:
/// Return runs its first action, ⌘Return its second, ⌘K lists them all. Sessions open in a form inside it.
struct CommandPalette: View {
    @Bindable var palette: PaletteController
    @FocusState private var focused: Bool
    static let width: CGFloat = 680
    static let height: CGFloat = 452

    var body: some View {
        // One build of the lines per render, shared by the list, the footer and the action panel.
        let items = palette.editor == nil ? palette.items : []
        let current = palette.current(in: items)
        VStack(spacing: 0) {
            if let request = palette.editor {
                editorHeader(request)
                Divider().opacity(0.6)
                EntryEditor(
                    model: palette.model, request: request, saveSignal: palette.saveSignal, done: palette.back
                )
                .id(request.id)
                .padding(18)
                .frame(maxHeight: .infinity, alignment: .top)
            } else {
                searchField
                Divider().opacity(0.6)
                list(items)
            }
            Divider().opacity(0.6)
            footer(current)
        }
        .frame(width: Self.width, height: Self.height)
        .overlay(alignment: .bottomTrailing) {
            if palette.actionsOpen, let item = current {
                ActionPanel(item: item, highlighted: palette.actionHighlighted) { palette.run($0) }
                    .padding(.trailing, 10).padding(.bottom, 44)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .bottomTrailing)))
            }
        }
        .animation(Motion.quick, value: palette.actionsOpen)
        .animation(Motion.shell, value: palette.editor?.id)
        .onAppear { focused = true }
        .onChange(of: palette.focusRequest) { focused = true }
        .onChange(of: palette.editor?.id) { if palette.editor == nil { focused = true } }
    }

    private var searchField: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(.secondary)
                TextField("Search, or type a session: “1h30 review Acme”", text: $palette.query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
            }
            .padding(.horizontal, 18).frame(height: 56)
            if let error = palette.error {
                ErrorText(error)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).padding(.bottom, 10)
            }
        }
    }

    private func editorHeader(_ request: EntryEditorRequest) -> some View {
        HStack(spacing: 10) {
            IconButton(symbol: "chevron.left", label: String(localized: "Back (esc)"), action: palette.back)
            Text(
                request.entry == nil
                    ? (request.suggestion == nil ? "Add a session" : "Review the suggestion")
                    : request.entry?.isBilled == true ? "Billed session" : "Edit the session"
            )
            .font(.title3.weight(.semibold))
            Spacer()
        }
        .padding(.horizontal, 18).frame(height: 56)
    }

    private func list(_ items: [PaletteItem]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if items.isEmpty {
                        VStack(spacing: 6) {
                            Text("No results").font(.headline)
                            Text("Name a project to start it, or add a duration: “2h audit Globex”.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 40)
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index == 0 || items[index - 1].section != item.section {
                            Text(PaletteController.header(item.section))
                                .font(.caption.weight(.medium)).foregroundStyle(.tertiary)
                                .padding(.horizontal, 10).padding(.top, index == 0 ? 4 : 10).padding(.bottom, 3)
                        }
                        PaletteRow(item: item, highlighted: index == palette.highlighted)
                            .id(item.id)
                            .onHover { if $0 && !palette.actionsOpen { palette.highlighted = index } }
                            .onTapGesture {
                                palette.highlighted = index
                                if let action = item.actions.first { palette.run(action) }
                            }
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: .infinity)
            .onChange(of: palette.highlighted) { _, value in
                guard items.indices.contains(value) else { return }
                proxy.scrollTo(items[value].id)
            }
        }
    }

    private func footer(_ current: PaletteItem?) -> some View {
        HStack(spacing: 10) {
            status
            Spacer()
            if let item = current, let primary = item.actions.first {
                Text(primary.title).font(.caption.weight(.medium))
                KeyCap("↩")
                if item.actions.count > 1 {
                    Divider().frame(height: 14)
                    Text("Actions").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    KeyCap("⌘K")
                }
            }
        }
        .padding(.horizontal, 14).frame(height: 38)
    }

    @ViewBuilder private var status: some View {
        let model = palette.model
        if let running = model.running {
            HStack(spacing: 6) {
                ProjectMark(tint: model.project(running.projectId)?.tint ?? Theme.accent, size: 7)
                LiveClock(entry: running, font: .caption.weight(.semibold))
                Text(model.label(running.projectId)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        } else {
            HStack(spacing: 6) {
                BrandMark().fill(.tertiary, style: FillStyle(eoFill: true)).frame(width: 8, height: 12)
                Text("Today \(Display.duration(model.seconds(model.today)))")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

private struct PaletteRow: View {
    let item: PaletteItem
    let highlighted: Bool
    var body: some View {
        HStack(spacing: 10) {
            icon
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1)
                    .font(item.section == .record ? .body.weight(.semibold) : .body)
                if let subtitle = item.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            if let live = item.live {
                LiveClock(entry: live, font: .callout.weight(.semibold)).foregroundStyle(item.tint ?? Theme.accent)
            } else if let accessory = item.accessory {
                Text(verbatim: accessory).font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10).frame(height: item.subtitle == nil ? 38 : 46)
        .background {
            if highlighted {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Control.selected)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var icon: some View {
        let tint = item.tint ?? .secondary
        if item.symbol == "circle.fill" {
            ProjectMark(tint: tint, size: 9).frame(width: 28, height: 28)
        } else {
            Image(systemName: item.symbol)
                .font(.callout.weight(.medium))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(
                    (item.tint ?? .primary).opacity(highlighted ? 0.16 : 0.08),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }
}

/// ⌘K: every action of the highlighted line, with its key.
private struct ActionPanel: View {
    let item: PaletteItem
    let highlighted: Int
    let run: (PaletteAction) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(item.title).font(.caption.weight(.medium)).foregroundStyle(.tertiary).lineLimit(1)
                .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 4)
            ForEach(Array(item.actions.enumerated()), id: \.element.id) { index, action in
                HStack(spacing: 9) {
                    Image(systemName: action.symbol).imageScale(.small).frame(width: 16)
                        .foregroundStyle(action.destructive ? Theme.danger : .secondary)
                    Text(action.title).foregroundStyle(action.destructive ? Theme.danger : .primary)
                    Spacer(minLength: 12)
                    KeyCap(index == 0 ? "↩" : action.key?.label ?? "")
                        .opacity(index == 0 || action.key != nil ? 1 : 0)
                }
                .padding(.horizontal, 10).frame(height: 32)
                .background {
                    if index == highlighted {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Control.selected)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { run(action) }
            }
        }
        .frame(width: 280)
        .card(padding: 5)
        .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
    }
}
