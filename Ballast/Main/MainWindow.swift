import AppKit
import BallastCore
import SwiftUI

/// The main window's places, in sidebar order. ⌘1 to ⌘6 jump between them.
enum MainSection: String, Hashable, CaseIterable, Identifiable {
    case today, calendar, sessions, projects, insights, inbox
    var id: Self { self }

    var title: String {
        switch self {
        case .today: String(localized: "Today")
        case .calendar: String(localized: "Calendar")
        case .sessions: String(localized: "Sessions")
        case .projects: String(localized: "Projects")
        case .insights: String(localized: "Insights")
        case .inbox: String(localized: "Inbox")
        }
    }

    var symbol: String {
        switch self {
        case .today: "sun.max"
        case .calendar: "calendar"
        case .sessions: "list.bullet.rectangle"
        case .projects: "square.stack.3d.up"
        case .insights: "chart.bar.xaxis"
        case .inbox: "tray"
        }
    }

    var key: KeyEquivalent {
        KeyEquivalent(Character(String((MainSection.allCases.firstIndex(of: self) ?? 0) + 1)))
    }
}

/// The main window: a native sidebar of places, each its own view, with the command palette, the session
/// editor and the undo toast floating over all of them.
struct MainWindow: View {
    @Bindable var model: AppModel
    @Bindable var activity: ActivityCenter
    @State private var visibility = NavigationSplitViewVisibility.all

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            Sidebar(model: model)
                .navigationSplitViewColumnWidth(min: 200, ideal: 224, max: 280)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.canvas)
        }
        .overlay {
            if model.paletteVisible {
                PaletteOverlay(model: model)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) { ToastHost(model: model).padding(.bottom, 22) }
        .animation(Motion.quick, value: model.paletteVisible)
        .sheet(item: $model.editor) { request in
            EntryEditor(model: model, request: request).tint(Theme.accent)
        }
        .background { WindowRole() }
        .onAppear {
            model.reload()
            model.kick()
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.section {
        case .today: TodayView(model: model)
        case .calendar: CalendarView(model: model)
        case .sessions: SessionsView(model: model)
        case .projects: ProjectsView(model: model)
        case .insights: InsightsView(model: model)
        case .inbox: InboxView(model: model)
        }
    }
}

/// Puts Ballast in the Dock and the app switcher while the main window is open, and back to a menu-bar app
/// once it closes.
private struct WindowRole: View {
    var body: some View {
        Color.clear
            .onAppear { NSApp.setActivationPolicy(.regular) }
            .onDisappear {
                NSApp.setActivationPolicy(.accessory)
            }
    }
}

// MARK: - Sidebar

private struct Sidebar: View {
    @Bindable var model: AppModel

    var body: some View {
        List(selection: Binding(get: { model.section }, set: { if let value = $0 { model.section = value } })) {
            Section {
                ForEach(MainSection.allCases) { section in
                    Label(section.title, systemImage: section.symbol)
                        .badge(section == .inbox ? model.inboxCount : 0)
                        .tag(section)
                }
            }
            if !model.recentProjects.isEmpty {
                Section("Recent projects") {
                    ForEach(model.recentProjects.prefix(5), id: \.projectId) { item in
                        RecentProjectRow(model: model, projectId: item.projectId)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            SearchTrigger { model.paletteVisible = true }
                .padding(.horizontal, 10).padding(.bottom, 8)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                SidebarTimer(model: model)
                SyncLine(model: model)
            }
            .padding(10)
        }
    }
}

/// "Search or run a command…  ⌘K", Linear's way into the palette.
private struct SearchTrigger: View {
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text("Search or run a command…").foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                KeyCap("⌘K")
            }
            .font(.callout)
            .padding(.horizontal, 9).frame(height: 30)
            .background(
                Color.primary.opacity(hovered ? 0.08 : 0.05),
                in: RoundedRectangle(cornerRadius: Control.radius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(Motion.quick, value: hovered)
    }
}

private struct RecentProjectRow: View {
    let model: AppModel
    let projectId: UUID
    @State private var hovered = false
    var body: some View {
        let project = model.project(projectId)
        let running = model.running?.projectId == projectId
        HStack(spacing: 8) {
            ProjectMark(tint: project?.tint ?? .secondary)
                .frame(width: 16)
            Text(project?.name ?? "").lineLimit(1)
            Spacer(minLength: 2)
            if running {
                Image(systemName: "waveform").font(.caption).foregroundStyle(project?.tint ?? Theme.accent)
                    .symbolEffect(.variableColor.iterative, options: .nonRepeating)
            } else if hovered {
                Button {
                    model.start(projectId: projectId)
                } label: {
                    Image(systemName: "play.fill").font(.caption2)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Start a timer on \(project?.name ?? "")")
            }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture { model.showSessions(of: projectId) }
        .help(model.label(projectId))
    }
}

/// The running timer at the foot of the sidebar, live; or a Start button on the last project.
struct SidebarTimer: View {
    let model: AppModel
    var body: some View {
        if let entry = model.running {
            let tint = model.project(entry.projectId)?.tint ?? Theme.accent
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.displayTitle).font(.callout.weight(.medium)).lineLimit(1)
                    HStack(spacing: 5) {
                        ProjectMark(tint: tint, size: 6)
                        Text(model.project(entry.projectId)?.name ?? "").font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                LiveClock(entry: entry, font: .callout.weight(.semibold))
                Button {
                    model.stop()
                } label: {
                    Image(systemName: "stop.fill").font(.caption)
                        .frame(width: 24, height: 24)
                        .background(Control.ink, in: Circle())
                        .foregroundStyle(Control.onInk)
                }
                .buttonStyle(.plain)
                .help("Stop the timer")
            }
            .padding(10)
            .liveLens(tint, radius: 10)
            .transition(.blurReplace)
        } else if let projectId = model.nextTimerProject {
            Button {
                model.start(projectId: projectId, title: model.timerTitle)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "play.fill").font(.caption)
                    Text("Start \(model.project(projectId)?.name ?? "")").lineLimit(1)
                    Spacer(minLength: 2)
                    KeyCap(ShortcutText.toggleTimer)
                }
            }
            .buttonStyle(BallastButtonStyle(kind: .outline))
            .transition(.blurReplace)
        }
    }
}

/// "Synced just now", "Offline · 3 waiting", with a coloured dot.
private struct SyncLine: View {
    let model: AppModel
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
            if model.isSyncing { ProgressView().controlSize(.mini) }
        }
        .padding(.horizontal, 4)
        .help(model.account?.server.host() ?? "")
    }

    private var color: Color {
        switch model.connection {
        case .online: model.pending > 0 ? Theme.warning : Theme.positive
        case .offline: Theme.warning
        case .expired, .signedOut: Theme.danger
        case .signingIn: .secondary
        }
    }

    private var text: String {
        switch model.connection {
        case .offline:
            model.pending > 0 ? String(localized: "Offline · \(model.pending) waiting") : String(localized: "Offline")
        case .expired: String(localized: "Signed out")
        case .signedOut: String(localized: "Not signed in")
        case .signingIn: String(localized: "Signing in…")
        case .online where model.pending > 0: String(localized: "\(model.pending) to send")
        case .online:
            if let last = model.lastSync {
                String(localized: "Synced \(last.formatted(.relative(presentation: .named)))")
            } else {
                String(localized: "Connected")
            }
        }
    }
}

// MARK: - Menu commands

/// The main window's menus: Go (⌘1–⌘6), Session (⌘N, ⌘K) and Timer (⌘T, ⌘.).
struct MainCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Session…") {
                model.show(model.section)
                model.editor = EntryEditorRequest()
            }
            .keyboardShortcut("n")
            .disabled(model.activeProjects.isEmpty)
            Button("Command Palette…") {
                model.show(model.section)
                model.paletteVisible = true
            }
            .keyboardShortcut("k")
        }
        CommandMenu("Go") {
            ForEach(MainSection.allCases) { section in
                Button(section.title) { model.show(section) }
                    .keyboardShortcut(section.key)
            }
        }
        CommandMenu("Timer") {
            if let running = model.running {
                Button("Stop “\(running.displayTitle)”") { model.stop() }
                    .keyboardShortcut(".")
            } else {
                Button("Start Timer") { model.toggleTimer() }
                    .keyboardShortcut("t")
                    .disabled(model.nextTimerProject == nil)
            }
            Divider()
            ForEach(model.recentProjects.prefix(5), id: \.projectId) { item in
                Button(model.label(item.projectId)) { model.switchTo(item.projectId) }
            }
        }
    }
}
