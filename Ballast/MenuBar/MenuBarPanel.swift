import BallastCore
import SwiftUI

/// The menu-bar panel: the daily actions, done faster than anywhere else.
struct MenuBarPanel: View {
    @Bindable var model: AppModel
    @Bindable var activity: ActivityCenter
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if model.account == nil || model.connection == .signedOut || model.connection == .signingIn {
                SignInView(model: model)
            } else {
                if model.connection == .expired { ExpiredNotice(model: model) }
                TimerCard(model: model)
                QuickEntryField(model: model)
                if !model.suggestions.isEmpty { SuggestionList(model: model) }
                if !model.overwritten.isEmpty { ReplacedList(model: model) }
                TodaySection(model: model)
                WeekSection(model: model)
                MoneySection(model: model)
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 360)
        .onAppear {
            model.reload()
            model.kick()
            activity.scanSoon()
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Ballast").font(.headline)
            SyncBadge(model: model)
            Spacer()
            Button {
                openSettings()
                NSApp.activate()
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Settings")
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            if model.account != nil {
                MenuRow {
                    model.showCalendarWeek(0)
                    openWindow(id: "calendar")
                    NSApp.activate()
                } label: {
                    Text("Week calendar")
                }
                MenuRow {
                    model.openWeb()
                } label: {
                    Text("Open Ballast")
                }
            }
            MenuRow {
                QuickEntryWindow.shared.show(model: model)
            } label: {
                HStack {
                    Text("Quick entry…")
                    Spacer()
                    Text(ShortcutText.quickEntry).foregroundStyle(.secondary)
                }
            }
            MenuRow {
                NSApp.terminate(nil)
            } label: {
                Text("Quit Ballast")
            }
        }
    }
}

/// Online, syncing, offline with what is waiting.
struct SyncBadge: View {
    let model: AppModel
    var body: some View {
        switch model.connection {
        case .offline:
            Badge(
                text: model.pending > 0
                    ? String(localized: "Offline · \(model.pending) waiting") : String(localized: "Offline"),
                tint: Theme.warning
            )
            .help("The server can’t be reached. Edits are kept on this Mac and sent when it answers.")
        case .expired:
            Badge(text: String(localized: "Signed out"), tint: Theme.danger)
        case .online where model.pending > 0:
            Badge(text: String(localized: "\(model.pending) to send"))
        default:
            EmptyView()
        }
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

// MARK: - Timer

struct TimerCard: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            if let entry = model.running { running(entry) } else { idle }
        }
        .shellAnimation(value: model.running?.id)
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("What are you working on?", text: $model.timerTitle)
                .ballastField()
                .onSubmit(model.toggleTimer)
                .accessibilityLabel("Description")
            HStack(spacing: 8) {
                ProjectPicker(
                    model: model, selection: Binding(get: { model.nextTimerProject }, set: { model.timerProject = $0 }))
                Button(action: model.toggleTimer) {
                    Label("Start", systemImage: "play.fill")
                }
                .buttonStyle(.primary)
                .disabled(model.nextTimerProject == nil)
                .help("Start the timer (\(ShortcutText.toggleTimer))")
            }
        }
    }

    private func running(_ entry: TimeEntry) -> some View {
        let tint = model.project(entry.projectId)?.tint ?? Theme.accent
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                ProjectMark(tint: tint).padding(4).background(tint.opacity(0.18), in: Circle()).padding(.top, 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.label(entry.projectId)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    InlineTitle(entry: entry, model: model)
                }
                Spacer(minLength: 8)
                TimelineView(.periodic(from: entry.startedAt, by: 1)) { context in
                    Text(Display.duration(entry.seconds(at: context.date), seconds: true))
                        .font(.title2.weight(.semibold)).monospacedDigit()
                }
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
        .liveLens(tint, radius: Theme.cardRadius)
    }
}

/// The running session's title, editable in place.
private struct InlineTitle: View {
    let entry: TimeEntry
    let model: AppModel
    @State private var text = ""
    @State private var editing = false
    var body: some View {
        if editing {
            TextField("Description", text: $text)
                .textFieldStyle(.plain).font(.headline)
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
                Text(entry.displayTitle).font(.headline).lineLimit(2)
                    .foregroundStyle(entry.title.isEmpty ? .secondary : .primary)
            }
            .buttonStyle(.plain)
            .help("Rename")
        }
    }
}

/// Switch: stop the running session and start another project at the same instant.
private struct SwitchMenu: View {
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

// MARK: - Quick entry

struct QuickEntryField: View {
    let model: AppModel
    @State private var text = ""
    @State private var error: String?
    var onDone: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("1h30 review Ellie · 9-10h standup", text: $text)
                .ballastField()
                .onSubmit(submit)
                .accessibilityLabel("Quick entry")
            if !text.isEmpty {
                Text(error ?? preview).font(.subheadline).foregroundStyle(error == nil ? Color.secondary : Theme.danger)
                    .lineLimit(2)
            }
        }
        .onChange(of: text) { error = nil }
    }

    private var preview: String {
        let parsed = model.parseQuick(text)
        let project = parsed.projectId.map { model.label($0) } ?? String(localized: "No project yet")
        let title = parsed.title.isEmpty ? "" : " · \(parsed.title)"
        guard let interval = parsed.interval else { return String(localized: "Start a timer: \(project)\(title)") }
        let zone = model.timeZone
        return
            "\(Display.time(interval.start, zone: zone))–\(Display.time(interval.end, zone: zone)) · \(Display.duration(interval.duration)) · \(project)\(title)"
    }

    private func submit() {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if let problem = model.quickEntry(text) {
            error = problem
        } else {
            text = ""
            onDone()
        }
    }
}
