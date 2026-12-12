import BallastCore
import SwiftUI

/// One line of the command palette.
struct PaletteItem: Identifiable {
    enum Kind { case record, action, project, session, place }
    let id: String
    let kind: Kind
    let title: String
    var subtitle: String? = nil
    var symbol: String
    var tint: Color? = nil
    var shortcut: String? = nil
    /// Extra text the search matches.
    var keywords = ""
    let run: () -> Void
}

/// Raycast's palette, for Ballast: type a session ("1h30 review Acme") and Return records it, or search
/// actions, projects to start, sessions to open and places to go. ↑↓ move, Return runs, Escape closes.
/// Used over the main window (⌘K) and in the floating panel (⌃⌥Space).
struct CommandPalette: View {
    let model: AppModel
    /// Closes whatever holds the palette.
    let close: () -> Void
    @State private var query = ""
    @State private var highlighted = 0
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        let items = self.items
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(.secondary)
                TextField("Type a session, a project or a command…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .onSubmit { run(items) }
                    .onKeyPress(.downArrow) {
                        move(1, count: items.count)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        move(-1, count: items.count)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        if query.isEmpty { close() } else { query = "" }
                        return .handled
                    }
                if let running = model.running {
                    HStack(spacing: 6) {
                        ProjectMark(tint: model.project(running.projectId)?.tint ?? Theme.accent, size: 6)
                        LiveClock(entry: running, font: .callout.weight(.medium))
                    }
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(Control.muted, in: Capsule())
                }
            }
            .padding(.horizontal, 16).frame(height: 54)
            if let error {
                Label(error, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(Theme.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
            Divider().opacity(0.6)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if items.isEmpty {
                            Text("No results. Try “2h audit Globex” or a project name.")
                                .font(.callout).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity).padding(.vertical, 28)
                        }
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            if index == 0 || items[index - 1].kind != item.kind {
                                Text(header(item.kind)).font(.caption.weight(.medium)).foregroundStyle(.tertiary)
                                    .padding(.horizontal, 10).padding(.top, index == 0 ? 4 : 10).padding(.bottom, 2)
                            }
                            PaletteRow(item: item, highlighted: index == highlighted)
                                .id(index)
                                .onHover { if $0 { highlighted = index } }
                                .onTapGesture {
                                    highlighted = index
                                    run(items)
                                }
                        }
                    }
                    .padding(6)
                }
                .frame(height: 340)
                .onChange(of: highlighted) { _, value in
                    withAnimation(Motion.quick) { proxy.scrollTo(value, anchor: .center) }
                }
            }
            Divider().opacity(0.6)
            HStack(spacing: 14) {
                Hint(keys: "↑↓", label: String(localized: "Move"))
                Hint(keys: "↩", label: String(localized: "Run"))
                Hint(keys: "esc", label: String(localized: "Close"))
                Spacer()
                Text("Ballast").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14).frame(height: 34)
        }
        .frame(width: 640)
        .onAppear { focused = true }
        .onChange(of: query) {
            highlighted = 0
            error = nil
        }
    }

    private func header(_ kind: PaletteItem.Kind) -> String {
        switch kind {
        case .record: String(localized: "Record")
        case .action: String(localized: "Actions")
        case .project: String(localized: "Start a timer")
        case .session: String(localized: "Sessions")
        case .place: String(localized: "Go to")
        }
    }

    private func move(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        highlighted = (highlighted + delta + count) % count
    }

    private func run(_ items: [PaletteItem]) {
        guard items.indices.contains(highlighted) else { return }
        items[highlighted].run()
    }

    // MARK: Items

    private var items: [PaletteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        var result: [PaletteItem] = []
        if !trimmed.isEmpty, let record = recordItem(trimmed) { result.append(record) }
        let pool = actions + projects + places + sessions
        if trimmed.isEmpty {
            result += actions + projects.prefix(5) + places
        } else {
            result += pool.filter { matches($0, trimmed) }.prefix(24)
        }
        return result
    }

    /// What the typed line records, read like the quick-entry field: a duration or a range records a session,
    /// a project alone starts a timer.
    private func recordItem(_ text: String) -> PaletteItem? {
        let parsed = model.parseQuick(text)
        guard let projectId = parsed.projectId else { return nil }
        let label = model.label(projectId)
        let zone = model.timeZone
        let tint = model.project(projectId)?.tint
        if let interval = parsed.interval {
            return PaletteItem(
                id: "record", kind: .record,
                title: parsed.title.isEmpty ? label : parsed.title,
                subtitle:
                    "\(Display.dayAndTime(interval.start, zone: zone))–\(Display.time(interval.end, zone: zone)) · \(Display.duration(interval.duration)) · \(label)",
                symbol: "plus.circle.fill", tint: tint, shortcut: "↩"
            ) { submit(text) }
        }
        return PaletteItem(
            id: "record", kind: .record,
            title: parsed.title.isEmpty ? String(localized: "Start \(label)") : parsed.title,
            subtitle: String(localized: "Start a timer: \(label)"),
            symbol: "play.circle.fill", tint: tint, shortcut: "↩"
        ) { submit(text) }
    }

    private func submit(_ text: String) {
        if let problem = model.quickEntry(text) {
            error = problem
        } else {
            model.showToast(String(localized: "Recorded"))
            query = ""
            close()
        }
    }

    private var actions: [PaletteItem] {
        var result: [PaletteItem] = []
        if let running = model.running {
            result.append(
                PaletteItem(
                    id: "stop", kind: .action, title: String(localized: "Stop the timer"),
                    subtitle: "\(running.displayTitle) · \(model.label(running.projectId))", symbol: "stop.fill",
                    shortcut: "⌘.", keywords: "stop pause end"
                ) {
                    model.stop()
                    close()
                })
        } else if let project = model.nextTimerProject {
            result.append(
                PaletteItem(
                    id: "start", kind: .action, title: String(localized: "Start the timer"),
                    subtitle: model.label(project), symbol: "play.fill", shortcut: "⌘T", keywords: "start go"
                ) {
                    model.toggleTimer()
                    close()
                })
        }
        result.append(
            PaletteItem(
                id: "new", kind: .action, title: String(localized: "New session…"), symbol: "plus",
                shortcut: "⌘N", keywords: "add create session"
            ) {
                close()
                model.show(model.section)
                model.editor = EntryEditorRequest()
            })
        result.append(
            PaletteItem(
                id: "sync", kind: .action, title: String(localized: "Sync now"), symbol: "arrow.triangle.2.circlepath",
                keywords: "refresh sync server"
            ) {
                Task { await model.syncNow() }
                close()
            })
        if model.account != nil {
            result.append(
                PaletteItem(
                    id: "web", kind: .action, title: String(localized: "Open Ballast on the web"), symbol: "safari",
                    keywords: "browser web invoices"
                ) {
                    model.openWeb()
                    close()
                })
        }
        return result
    }

    private var projects: [PaletteItem] {
        let recent = model.recentProjects.map(\.projectId)
        let ordered =
            recent.compactMap { model.project($0) }
            + model.activeProjects.filter { !recent.contains($0.id) }
        return ordered.map { project in
            PaletteItem(
                id: "project-\(project.id)", kind: .project, title: project.name,
                subtitle: model.client(project.clientId)?.name, symbol: "circle.fill", tint: project.tint,
                keywords: model.client(project.clientId)?.legalName ?? ""
            ) {
                model.switchTo(project.id)
                close()
            }
        }
    }

    private var sessions: [PaletteItem] {
        model.recent.prefix(30).map { entry in
            PaletteItem(
                id: "session-\(entry.id)", kind: .session, title: entry.displayTitle,
                subtitle:
                    "\(Display.shortDay(entry.startedAt, zone: model.timeZone)) · \(Display.duration(entry.seconds(at: model.now))) · \(model.label(entry.projectId))",
                symbol: "clock", tint: model.project(entry.projectId)?.tint,
                keywords: model.label(entry.projectId)
            ) {
                close()
                model.show(.sessions)
                model.edit(entry)
            }
        }
    }

    private var places: [PaletteItem] {
        MainSection.allCases.map { section in
            PaletteItem(
                id: "go-\(section.rawValue)", kind: .place, title: section.title, symbol: section.symbol,
                shortcut: "⌘\(section.key.character)"
            ) {
                close()
                model.show(section)
            }
        } + [
            PaletteItem(
                id: "settings", kind: .place, title: String(localized: "Settings"), symbol: "gearshape",
                shortcut: "⌘,", keywords: "preferences shortcuts suggestions"
            ) {
                close()
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                NSApp.activate()
            }
        ]
    }

    private func matches(_ item: PaletteItem, _ query: String) -> Bool {
        let haystack = [item.title, item.subtitle ?? "", item.keywords].joined(separator: " ")
        // Every word of the query must appear, in any order.
        return query.split(separator: " ").allSatisfy {
            haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

private struct PaletteRow: View {
    let item: PaletteItem
    let highlighted: Bool
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.symbol)
                .font(item.kind == .project ? .system(size: 8) : .callout)
                .foregroundStyle(item.tint ?? .secondary)
                .frame(width: 26, height: 26)
                .background(
                    item.kind == .project ? Color.clear : (item.tint ?? .primary).opacity(highlighted ? 0.16 : 0.08),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1)
                    .font(item.kind == .record ? .body.weight(.semibold) : .body)
                if let subtitle = item.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let shortcut = item.shortcut { KeyCap(shortcut) }
        }
        .padding(.horizontal, 10).frame(height: item.subtitle == nil ? 36 : 44)
        .background {
            if highlighted {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.07))
            }
        }
        .contentShape(Rectangle())
    }
}

private struct Hint: View {
    let keys: String
    let label: String
    var body: some View {
        HStack(spacing: 5) {
            KeyCap(keys)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The palette over the main window: the window dims, the palette drops in, a click outside closes it.
struct PaletteOverlay: View {
    let model: AppModel
    @State private var shown = false
    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .onTapGesture { model.paletteVisible = false }
            CommandPalette(model: model) { model.paletteVisible = false }
                .glass(.panel, radius: 18)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.hairline))
                .panelShadow()
                .padding(.top, 90)
                .scaleEffect(shown ? 1 : 0.97, anchor: .top)
                .offset(y: shown ? 0 : -8)
        }
        .onAppear { withAnimation(Motion.shell) { shown = true } }
    }
}
