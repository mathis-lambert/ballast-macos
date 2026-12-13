import BallastCore
import KeyboardShortcuts
import SwiftUI

/// The menu-bar panel: what runs now, what to pick up again, and the day so far. Everything else is on the
/// web; anything typed goes through the palette.
struct MenuBarPanel: View {
    @Bindable var model: AppModel
    @Bindable var activity: ActivityCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
            if model.account == nil || model.connection == .signedOut || model.connection == .signingIn {
                SignInView(model: model).padding(.horizontal, 14).padding(.bottom, 14)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    if model.connection == .expired { ExpiredNotice(model: model) }
                    TimerCard(model: model)
                    DayLine(model: model)
                }
                .padding(.horizontal, 14).padding(.bottom, 10)
                ResumeList(model: model).padding(.horizontal, 6).padding(.bottom, 4)
                if model.inboxCount > 0 {
                    ReviewRow(model: model).padding(.horizontal, 6).padding(.bottom, 4)
                }
            }
            Divider().padding(.horizontal, 14)
            footer.padding(6)
        }
        .frame(width: 320)
        // An even surface: the menu-bar window's glass lets the wallpaper tint everything otherwise.
        .background(Theme.panel)
        .onAppear {
            model.reload()
            model.kick()
            activity.scanSoon()
        }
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
                    PaletteWindow.shared.show(model: model)
                } label: {
                    FooterLabel(title: String(localized: "Search or record…"), keys: ShortcutText.palette)
                }
                MenuRow {
                    model.newSession()
                } label: {
                    FooterLabel(title: String(localized: "Add a session…"), keys: "⌘N")
                }
                .keyboardShortcut("n")
                MenuRow {
                    model.openWeb()
                } label: {
                    FooterLabel(title: String(localized: "Open Ballast on the web"), keys: "⌘O")
                }
                .keyboardShortcut("o")
                Divider().padding(.horizontal, 8).padding(.vertical, 4)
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
            if !keys.isEmpty { Text(keys).foregroundStyle(.tertiary) }
        }
    }
}

// MARK: - Timer

/// The timer. Running: the project, the description (click to rename), the elapsed time, Stop and Switch.
/// Idle: what you are on, the project, Start.
struct TimerCard: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            if let entry = model.running { running(entry) } else { idle }
        }
        .shellAnimation(value: model.running?.id)
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("What are you working on?", text: $model.timerTitle)
                .textFieldStyle(.plain)
                .font(.body)
                .onSubmit(model.toggleTimer)
                .accessibilityLabel("Description")
                .padding(.horizontal, 2)
            HStack(spacing: 8) {
                ProjectPicker(
                    model: model,
                    selection: Binding(get: { model.nextTimerProject }, set: { model.timerProject = $0 }))
                Button(action: model.toggleTimer) {
                    Image(systemName: "play.fill").frame(width: 14)
                }
                .buttonStyle(.primary)
                .disabled(model.nextTimerProject == nil)
                .help("Start the timer (\(ShortcutText.toggleTimer))")
                .accessibilityLabel("Start")
            }
        }
        .padding(12)
        .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Theme.hairline))
    }

    private func running(_ entry: TimeEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProjectBadge(model: model, projectId: entry.projectId)
                Spacer(minLength: 8)
                Text("since \(Display.time(entry.startedAt, zone: model.timeZone))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .lastTextBaseline, spacing: 10) {
                InlineTitle(entry: entry, model: model)
                Spacer(minLength: 8)
                LiveClock(entry: entry, font: .title2.weight(.semibold))
            }
            HStack(spacing: 8) {
                Button(action: { model.stop() }) {
                    Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.primary)
                .help("Stop the timer (\(ShortcutText.toggleTimer))")
                SwitchMenu(model: model)
            }
        }
        .padding(12)
        .liveLens(model.project(entry.projectId)?.tint ?? Theme.accent, radius: Theme.cardRadius)
    }
}

/// The project as a coloured pill: "● Acme · Website".
struct ProjectBadge: View {
    let model: AppModel
    let projectId: UUID
    var body: some View {
        let tint = model.project(projectId)?.tint ?? Theme.accent
        HStack(spacing: 6) {
            ProjectMark(tint: tint, size: 7)
            Text(model.label(projectId)).font(.callout.weight(.medium)).lineLimit(1)
        }
        .padding(.horizontal, 9).frame(height: 24)
        .background(tint.opacity(0.14), in: Capsule())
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
                        .font(.headline).lineLimit(2)
                        .foregroundStyle(entry.title.isEmpty ? .secondary : .primary)
                    Image(systemName: "pencil").imageScale(.small).foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
            .help("Rename")
        }
    }
}

/// Switch: stop the running session and start another project at the same instant.
struct SwitchMenu: View {
    let model: AppModel
    @State private var target: UUID?
    var body: some View {
        Combobox(
            options: projectOptions(model), selection: $target, placeholder: String(localized: "Switch to…"),
            searchPrompt: String(localized: "Search a project or a client…")
        )
        .onChange(of: target) { _, id in
            if let id {
                model.switchTo(id)
                target = nil
            }
        }
        .accessibilityLabel("Switch project")
    }
}

// MARK: - Today

/// The day so far as one line and a thin ribbon; the week's total beside it.
private struct DayLine: View {
    let model: AppModel
    var body: some View {
        let today = model.today
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Today").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim: Display.duration(model.seconds(today)))
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .contentTransition(.numericText())
                Spacer()
                Text("Week \(Display.duration(model.weekSeconds))")
                    .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            }
            DayRibbon(
                model: model, day: model.workingDay.interval(containing: model.now), entries: today, height: 8,
                showsHours: false)
        }
    }
}

// MARK: - Continue

/// The last sessions, one click (or ⌘1–⌘4) from running again.
private struct ResumeList: View {
    let model: AppModel
    var body: some View {
        let entries = Array(model.resumable.prefix(4))
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Continue").font(.caption.weight(.medium)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 8).padding(.bottom, 2)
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
                    // Without a description, the project is the title: no column of "No description".
                    Text(entry.title.isEmpty ? model.project(entry.projectId)?.name ?? "" : entry.title)
                        .lineLimit(1)
                    Text(
                        entry.title.isEmpty
                            ? model.client(ofProject: entry.projectId)?.name ?? "" : model.label(entry.projectId)
                    )
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(verbatim: "⌘\(key)").font(.callout).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8).frame(height: 36)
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
private struct ReviewRow: View {
    let model: AppModel
    var body: some View {
        MenuRow {
            PaletteWindow.shared.show(model: model)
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

/// Online, syncing, offline with what is waiting: a dot and a few words, on the right of the header.
struct SyncStatus: View {
    let model: AppModel
    var body: some View {
        if let (text, tint) = state {
            HStack(spacing: 5) {
                Circle().fill(tint).frame(width: 6, height: 6)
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

struct ExpiredNotice: View {
    let model: AppModel
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(Theme.danger)
            VStack(alignment: .leading, spacing: 2) {
                Text("Sign in again").font(.headline)
                Text("Your edits stay on this Mac until then.").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Sign in") {
                if let server = model.account?.server { Task { await model.signIn(server.absoluteString) } }
            }
            .buttonStyle(.outline)
        }
        .card(padding: 12)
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
                keywords: model.client($0.clientId)?.legalName ?? "")
        }
}
