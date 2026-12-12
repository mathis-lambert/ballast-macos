import BallastCore
import SwiftUI

/// The menu-bar panel: the timer and today, nothing else. Everything bigger lives in the main window, one
/// click (or ⌘O) away; anything typed goes through the palette (⌃⌥Space).
struct MenuBarPanel: View {
    @Bindable var model: AppModel
    @Bindable var activity: ActivityCenter
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
            if model.account == nil || model.connection == .signedOut || model.connection == .signingIn {
                SignInView(model: model).padding(.horizontal, 14).padding(.bottom, 14)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    if model.connection == .expired { ExpiredNotice(model: model) }
                    HeroTimer(model: model, style: .panel)
                    TodayStrip(model: model)
                    if model.inboxCount > 0 { InboxPill(model: model) }
                }
                .padding(.horizontal, 14).padding(.bottom, 12)
            }
            Divider()
            footer.padding(6)
        }
        .frame(width: 340)
        .onAppear {
            model.reload()
            model.kick()
            activity.scanSoon()
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.fill").foregroundStyle(Theme.accent).imageScale(.small)
            Text("Ballast").font(.headline)
            SyncBadge(model: model)
            Spacer()
            if model.account != nil {
                IconButton(symbol: "command", label: String(localized: "Command palette")) {
                    QuickEntryWindow.shared.show(model: model)
                }
                IconButton(symbol: "macwindow", label: String(localized: "Open Ballast")) { model.show(.today) }
            }
            IconButton(symbol: "gearshape", label: String(localized: "Settings")) {
                openSettings()
                NSApp.activate()
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            if model.account != nil {
                MenuRow {
                    model.show(.today)
                } label: {
                    FooterLabel(title: String(localized: "Open Ballast"), symbol: "macwindow", keys: "⌘O")
                }
                .keyboardShortcut("o")
                MenuRow {
                    model.show(.calendar)
                } label: {
                    FooterLabel(title: String(localized: "Week calendar"), symbol: "calendar", keys: "⌘2")
                }
                .keyboardShortcut("2")
                MenuRow {
                    QuickEntryWindow.shared.show(model: model)
                } label: {
                    FooterLabel(
                        title: String(localized: "Command palette…"), symbol: "command", keys: ShortcutText.quickEntry)
                }
            }
            MenuRow {
                NSApp.terminate(nil)
            } label: {
                FooterLabel(title: String(localized: "Quit Ballast"), symbol: "power", keys: "⌘Q")
            }
            .keyboardShortcut("q")
        }
    }
}

private struct FooterLabel: View {
    let title: String
    let symbol: String
    let keys: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).imageScale(.small).foregroundStyle(.secondary).frame(width: 16)
            Text(title)
            Spacer()
            if !keys.isEmpty { Text(keys).font(.callout).foregroundStyle(.tertiary) }
        }
    }
}

/// Today in the panel: the total, the day as a ribbon, and the last three sessions.
private struct TodayStrip: View {
    let model: AppModel
    var body: some View {
        let today = model.today
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Today").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Text(verbatim: Display.duration(model.seconds(today)))
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .contentTransition(.numericText())
            }
            DayRibbon(model: model, day: model.workingDay.interval(containing: model.now), entries: today, height: 16)
            if today.isEmpty {
                Text("Nothing tracked yet today.").font(.callout).foregroundStyle(.secondary).padding(.vertical, 2)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(today.reversed().prefix(3))) { entry in
                        SessionRow(model: model, entry: entry, showsProject: true, compact: true)
                    }
                }
                .padding(.horizontal, -10)
                if today.count > 3 {
                    Button {
                        model.show(.sessions)
                    } label: {
                        Text("All \(today.count) sessions")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// "3 to review" → the main window's Inbox.
private struct InboxPill: View {
    let model: AppModel
    @State private var hovered = false
    var body: some View {
        Button {
            model.show(.inbox)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "tray.full.fill").foregroundStyle(Theme.accent)
                Text("\(model.inboxCount) to review").font(.callout.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                    .offset(x: hovered ? 2 : 0)
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(
                Theme.accent.opacity(hovered ? 0.14 : 0.09),
                in: RoundedRectangle(cornerRadius: Control.radius + 1, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(Motion.quick, value: hovered)
    }

    private var detail: String {
        var parts: [String] = []
        if !model.suggestions.isEmpty { parts.append(String(localized: "\(model.suggestions.count) suggestions")) }
        if !model.overwritten.isEmpty { parts.append(String(localized: "\(model.overwritten.count) replaced")) }
        return parts.joined(separator: " · ")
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
