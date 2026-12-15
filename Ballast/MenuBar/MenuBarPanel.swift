import BallastCore
import SwiftUI

/// The menu-bar panel: what runs now, what to pick up again, the day's total, then menu items. Everything else is
/// on the web; anything typed goes through the palette.
struct MenuBarPanel: View {
    @Bindable var model: AppModel
    @Bindable var activity: ActivityCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
            if !model.isSignedIn || model.connection == .signingIn {
                SignInView(model: model).padding(.horizontal, 14).padding(.bottom, 14)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    if model.connection == .expired {
                        ExpiredNotice(model: model)
                    } else if model.writesPaused {
                        ReadOnlyNotice(model: model)
                    }
                    TimerCard(model: model)
                    ActivityProposals(model: model, activity: activity)
                    Totals(model: model).padding(.horizontal, 4)
                    AgentLanes(activity: activity).padding(.horizontal, 4)
                }
                .padding(.horizontal, 10)
                ResumeList(model: model).padding(.horizontal, 5).padding(.top, 10)
                if model.inboxCount > 0 {
                    ReviewRow(model: model).padding(.horizontal, 5)
                }
                ForEach(model.billing.prefix(2)) { todo in
                    BillingRow(model: model, todo: todo).padding(.horizontal, 5)
                }
                if !model.writesPaused, model.accountInfo?.access.endingSoon == true,
                    let end = accessEnd(model.accountInfo)
                {
                    AccessRow(model: model, text: end).padding(.horizontal, 5)
                }
                Spacer().frame(height: 6)
            }
            Divider().padding(.horizontal, 12)
            footer.padding(5)
        }
        .frame(width: 300)
        // An even surface: the menu-bar window's glass lets the wallpaper tint everything otherwise.
        .background(Theme.panel)
        .onAppear {
            model.reload()
            model.retryWrites()
            model.kick()
            activity.panelVisible = true
            activity.refreshAgentLanes()
        }
        .onDisappear { activity.panelVisible = false }
    }

    private var header: some View {
        HStack(spacing: 7) {
            BrandMark().fill(.primary, style: FillStyle(eoFill: true)).frame(width: 9, height: 13)
            Text("Ballast").font(.headline)
            Spacer()
            SyncStatus(model: model)
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            if model.account != nil {
                MenuRow {
                    PaletteWindow.shared.show()
                } label: {
                    FooterLabel(title: String(localized: "Search or record…"), keys: ShortcutText.palette)
                }
                MenuRow {
                    model.openWeb()
                } label: {
                    FooterLabel(title: String(localized: "Open Ballast on the web"), keys: "⌘O")
                }
                .keyboardShortcut("o")
                Divider().padding(.horizontal, 7).padding(.vertical, 4)
            }
            MenuRow {
                openSettings()
            } label: {
                FooterLabel(title: String(localized: "Settings…"), keys: "⌘,")
            }
            .keyboardShortcut(",")
            MenuRow {
                NSApp.terminate(nil)
            } label: {
                FooterLabel(title: String(localized: "Quit Ballast"), keys: "⌘Q")
            }
            .keyboardShortcut("q")
        }
    }
}

private struct FooterLabel: View {
    let title: String
    let keys: String
    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer()
            if !keys.isEmpty { Text(keys).foregroundStyle(.secondary) }
        }
    }
}

// MARK: - Timer

/// The timer. Running: the elapsed time large, Stop beside it, the description (click to rename) and the project,
/// with Switch. Idle: what you are on, the project, and a play button.
struct TimerCard: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            if let entry = model.running { running(entry) } else { idle }
        }
        .card(padding: 12, fill: Theme.well)
        .shellAnimation(value: model.running?.id)
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("What are you working on?", text: $model.timerTitle)
                .textFieldStyle(.plain)
                .onSubmit { model.toggleTimer() }
                .accessibilityLabel("Description")
                .padding(.horizontal, 2)
            HStack(spacing: 8) {
                ProjectPicker(
                    model: model,
                    selection: Binding(get: { model.nextTimerProject }, set: { model.timerProject = $0 }))
                RoundButton(symbol: "play.fill", label: String(localized: "Start"), action: { model.toggleTimer() })
                    .disabled(model.nextTimerProject == nil)
                    .help("Start the timer (\(ShortcutText.toggleTimer))")
            }
        }
    }

    private func running(_ entry: TimeEntry) -> some View {
        let tint = model.project(entry.projectId)?.tint ?? Theme.accent
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                LiveClock(entry: entry, font: .system(size: 26, weight: .semibold))
                    .help("Since \(Display.time(entry.startedAt, zone: model.timeZone))")
                Spacer(minLength: 8)
                RoundButton(symbol: "stop.fill", label: String(localized: "Stop")) { model.stop() }
                    .help("Stop the timer (\(ShortcutText.toggleTimer))")
            }
            InlineTitle(entry: entry, model: model)
            HStack(spacing: 6) {
                ProjectMark(tint: tint, size: 7)
                Text(model.label(entry.projectId)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 6)
                SwitchMenu(model: model)
            }
        }
    }
}

/// A round ink button for the timer's one action.
private struct RoundButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .bold))
                .foregroundStyle(Control.onInk)
                .frame(width: 30, height: 30)
                .background(Control.ink.opacity(hovered ? 0.85 : 1), in: Circle())
                .opacity(isEnabled ? 1 : 0.45)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(label)
    }
}

/// The running session's description, editable in place: click, type, Return.
struct InlineTitle: View {
    let entry: TimeEntry
    let model: AppModel
    @State private var text = ""
    @State private var editing = false
    @FocusState private var focused: Bool

    var body: some View {
        if editing {
            TextField("Description", text: $text)
                .textFieldStyle(.plain).font(.headline)
                .focused($focused)
                .onAppear { focused = true }
                .onSubmit {
                    model.rename(entry, text)
                    editing = false
                }
                .onExitCommand { editing = false }
        } else {
            Button {
                text = entry.title
                editing = true
            } label: {
                HStack(spacing: 6) {
                    Text(entry.title.isEmpty ? String(localized: "Add a description") : entry.title)
                        .font(.headline).lineLimit(1)
                        .foregroundStyle(entry.title.isEmpty ? .secondary : .primary)
                    Image(systemName: "pencil").imageScale(.small).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .help("Rename")
        }
    }
}

/// Switch: stop the running session and start another project at the same instant. A native menu, by client.
struct SwitchMenu: View {
    let model: AppModel
    var body: some View {
        let running = model.running?.projectId
        let groups = model.projectsByClient.map { ($0.client, $0.projects.filter { $0.id != running }) }
            .filter { !$0.1.isEmpty }
        Menu {
            ForEach(groups, id: \.0.id) { client, projects in
                Section(client.name) {
                    ForEach(projects) { project in
                        Button(project.name) { model.start(projectId: project.id) }
                    }
                }
            }
        } label: {
            Text("Switch")
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .font(.callout)
        .fixedSize()
        .help("Stop this session and start another project")
    }
}

// MARK: - Totals

/// Today's and the week's totals, one line.
private struct Totals: View {
    let model: AppModel
    var body: some View {
        HStack(spacing: 0) {
            figure(String(localized: "Today"), model.seconds(model.today))
            Spacer()
            figure(String(localized: "This week"), model.weekSeconds)
        }
        .font(.callout)
    }

    private func figure(_ label: String, _ seconds: TimeInterval) -> some View {
        HStack(spacing: 5) {
            Text(label).foregroundStyle(.secondary)
            Text(verbatim: Display.duration(seconds)).fontWeight(.semibold).monospacedDigit()
                .contentTransition(.numericText())
        }
    }
}

/// What the coding agents did today on their own, under the totals: "Claude Code · 2h 10 alone", one line
/// per agent, counted once however many sessions ran side by side.
private struct AgentLanes: View {
    let activity: ActivityCenter
    var body: some View {
        if !activity.agentLanes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(activity.agentLanes) { lane in
                    HStack(spacing: 5) {
                        Image(systemName: "terminal").imageScale(.small).foregroundStyle(.secondary)
                        Text(verbatim: lane.agent).foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Display.duration(lane.alone)) alone").monospacedDigit()
                    }
                    .help(
                        String(
                            localized:
                                "\(lane.agent) worked \(Display.duration(lane.worked)) today in your work folders, \(Display.duration(lane.alone)) of it without you."
                        ))
                }
            }
            .font(.callout)
        }
    }
}

// MARK: - Continue

/// The last sessions, one click (or ⌘1–⌘3) from running again.
private struct ResumeList: View {
    let model: AppModel
    var body: some View {
        let entries = Array(model.resumable.prefix(3))
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Continue").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 9).padding(.bottom, 3)
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    ResumeRow(model: model, entry: entry, key: index + 1)
                }
            }
        }
    }
}

private struct ResumeRow: View {
    let model: AppModel
    let entry: TimeEntry
    let key: Int
    @State private var hovered = false

    var body: some View {
        let tint = model.project(entry.projectId)?.tint ?? .secondary
        Button {
            model.start(projectId: entry.projectId, title: entry.title)
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    ProjectMark(tint: tint, size: 8).opacity(hovered ? 0 : 1)
                    Image(systemName: "play.fill").font(.system(size: 9)).foregroundStyle(tint).opacity(hovered ? 1 : 0)
                }
                .frame(width: 12)
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.lineTitle(entry)).lineLimit(1)
                    Text(model.lineSubtitle(entry)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(verbatim: "⌘\(key)").font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9).frame(height: 36)
            .hoverHighlight()
        }
        .buttonStyle(.plain)
        .keyboardShortcut(KeyEquivalent(Character("\(key)")))
        .onHover { hovered = $0 }
        .animation(Motion.quick, value: hovered)
        .contextMenu { SessionMenu(model: model, entry: entry) }
        .help("Continue \(entry.displayTitle)")
    }
}

/// "3 to review" → the palette, where each one is a line with its actions.
/// The actions on a finished session, for the resume rows' context menu.
private struct SessionMenu: View {
    let model: AppModel
    let entry: TimeEntry
    var body: some View {
        Button(entry.isHeld ? "View…" : "Edit…", systemImage: "pencil") { model.edit(entry) }
        Button("Continue", systemImage: "play") { model.start(projectId: entry.projectId, title: entry.title) }
        Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicate(entry) }
        if !entry.isHeld {
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { model.delete(entry) }
        }
    }
}

private struct ReviewRow: View {
    let model: AppModel
    var body: some View {
        MenuRow {
            PaletteWindow.shared.show()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "tray.full.fill").foregroundStyle(Theme.accent).imageScale(.small)
                Text("\(model.inboxCount) to review").font(.callout.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
        }
    }

    private var detail: String {
        var parts: [String] = []
        if !model.suggestions.isEmpty { parts.append(String(localized: "\(model.suggestions.count) suggestions")) }
        if !model.overwritten.isEmpty { parts.append(String(localized: "\(model.overwritten.count) replaced")) }
        return parts.joined(separator: " · ")
    }
}

/// A statement waiting on you, opened on the web: "Hybird · November, 16h 58 to bill", "Hybird, 16h 58 unbilled"
/// (time over several months) or "…, draft to review".
private struct BillingRow: View {
    let model: AppModel
    let todo: BillingTodo
    var body: some View {
        MenuRow {
            model.open(todo)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "doc.text").foregroundStyle(Theme.accent).imageScale(.small)
                // The client gives way when space runs out; the month and what to do stay whole.
                HStack(spacing: 4) {
                    Text(verbatim: names.client).lineLimit(1)
                    if let month = names.month { Text(verbatim: "· \(month)").fixedSize() }
                }
                .font(.callout.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize()
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.forward").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .help(help)
    }

    private var names: (client: String, month: String?) {
        switch todo {
        case .review(let statement): (statement.clientName ?? "", Display.month(statement.periodFrom))
        case .prepare(_, let client, let month, _): (client, month.map(Display.month))
        }
    }

    private var detail: String {
        switch todo {
        case .review: String(localized: "draft to review")
        case .prepare(_, _, let month, let hours):
            month == nil
                ? String(localized: "\(Display.duration(Display.seconds(hours: hours))) unbilled")
                : String(localized: "\(Display.duration(Display.seconds(hours: hours))) to bill")
        }
    }

    private var help: String {
        switch todo {
        case .review: String(localized: "Open the draft statement on the web to check it and hand it off.")
        case .prepare(_, _, nil, _):
            String(localized: "Time no statement holds yet, over several months. Prepare a statement on the web.")
        case .prepare: String(localized: "Prepare this month’s statement on the web.")
        }
    }
}

/// A trial or grace period ending soon, one discreet line that opens the account's settings on the web.
private struct AccessRow: View {
    let model: AppModel
    let text: String
    var body: some View {
        MenuRow {
            model.openAccountSettings()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "calendar").foregroundStyle(.secondary).imageScale(.small)
                Text(verbatim: text).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.forward").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .help("Open your account settings on the web.")
    }
}

/// Online, syncing, offline with what is waiting: a dot and a few words, on the right of the header.
struct SyncStatus: View {
    let model: AppModel
    var body: some View {
        if let (text, tint) = state {
            HStack(spacing: 5) {
                ProjectMark(tint: tint, size: 6)
                Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .help(help)
        }
    }

    private var state: (String, Color)? {
        switch model.connection {
        case .offline:
            (
                model.pending > 0
                    ? String(localized: "Offline · \(model.pending) waiting") : String(localized: "Offline"),
                Theme.warning
            )
        case .expired: (String(localized: "Signed out"), Theme.danger)
        case .online where model.writesPaused: (String(localized: "Read-only"), Theme.warning)
        case .online where model.pending > 0: (String(localized: "\(model.pending) to send"), Theme.accent)
        case .online:
            model.lastSync.map {
                (String(localized: "Synced \($0.formatted(.relative(presentation: .named)))"), Theme.positive)
            }
        default: nil
        }
    }

    private var help: String {
        if case .offline = model.connection {
            return String(
                localized: "The server can’t be reached. Edits are kept on this Mac and sent when it answers.")
        }
        return ""
    }
}

struct ProjectPicker: View {
    let model: AppModel
    @Binding var selection: UUID?
    var body: some View {
        Combobox(
            options: projectOptions(model), selection: $selection, placeholder: String(localized: "Choose a project"),
            searchPrompt: String(localized: "Search a project or a client…")
        )
        .accessibilityLabel("Project")
    }
}

func projectOptions(_ model: AppModel) -> [ComboboxOption<UUID>] {
    model.activeProjects
        .sorted { (model.client($0.clientId)?.name ?? "", $0.name) < (model.client($1.clientId)?.name ?? "", $1.name) }
        .map {
            ComboboxOption(
                id: $0.id, title: $0.name, dot: $0.tint, section: model.client($0.clientId)?.name,
                keywords: model.client($0.clientId)?.name ?? "")
        }
}
