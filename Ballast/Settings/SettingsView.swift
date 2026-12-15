import BallastCore
import KeyboardShortcuts
import ServiceManagement
import SwiftUI

/// Native Settings: grouped forms, system controls (DESIGN.md: the frame stays native).
struct SettingsView: View {
    let model: AppModel
    let activity: ActivityCenter
    let hotkeys: Hotkeys
    let updater: AppUpdater

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { AccountSettings(model: model) }
            Tab("Shortcuts", systemImage: "keyboard") { ShortcutSettings(model: model, hotkeys: hotkeys) }
            Tab("Activity", systemImage: "waveform.path.ecg") { ActivitySettings(model: model, activity: activity) }
            Tab("Suggestions", systemImage: "sparkles") { SuggestionSettings(model: model, activity: activity) }
            Tab("Updates", systemImage: "arrow.triangle.2.circlepath") { UpdateSettings(updater: updater) }
        }
        .frame(width: 560)
        .frame(minHeight: 420)
    }
}

private struct AccountSettings: View {
    @Bindable var model: AppModel
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section("Ballast") {
                if let account = model.account {
                    if let info = model.accountInfo {
                        LabeledContent("Account", value: info.email)
                        if !info.workspace.isEmpty { LabeledContent("Workspace", value: info.workspace) }
                        LabeledContent("Access", value: accessLabel(info))
                    }
                    if account.server != AppModel.defaultServer {
                        LabeledContent("Server", value: account.server.absoluteString)
                    }
                    LabeledContent("Status", value: status)
                    if let last = model.lastSync {
                        LabeledContent("Last sync", value: last.formatted(date: .abbreviated, time: .shortened))
                    }
                    LabeledContent("Waiting to be sent", value: "\(model.pending)")
                    HStack {
                        Button("Sync now") { Task { await model.syncNow() } }
                        if model.accountInfo != nil {
                            Button("Account settings…") { model.openAccountSettings() }
                        }
                        Spacer()
                        Button("Sign out", role: .destructive) { Task { await model.signOut() } }
                    }
                } else {
                    Text("Not signed in. Sign in from the menu-bar panel.").foregroundStyle(.secondary)
                }
            }
            Section {
                Picker("Business time zone", selection: $model.timeZone) {
                    ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { id in
                        Text(id.replacingOccurrences(of: "_", with: " ")).tag(TimeZone(identifier: id)!)
                    }
                }
                Text(
                    "Working days run from 05:00 to 05:00 in this zone, as in Ballast: a session after midnight belongs to the evening before."
                )
                .font(.subheadline).foregroundStyle(.secondary)
            }
            Section {
                Picker("While a timer runs, the menu bar shows", selection: $model.menuBarStyle) {
                    ForEach(MenuBarStyle.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Open at login", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { _, on in
                        try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                        openAtLogin = SMAppService.mainApp.status == .enabled
                    }
            }
        }
        .formStyle(.grouped)
    }

    private var status: String {
        switch model.connection {
        case .online where model.writesPaused:
            String(localized: "Read-only: changes are sent once access is back")
        case .online: String(localized: "Connected")
        case .offline(let since):
            String(localized: "Offline since \(since.formatted(date: .omitted, time: .shortened))")
        case .expired: String(localized: "Signed out: sign in again")
        case .signingIn: String(localized: "Signing in…")
        case .signedOut: String(localized: "Not signed in")
        }
    }
}

struct ShortcutSettings: View {
    let model: AppModel
    let hotkeys: Hotkeys
    @State private var adding: UUID?

    var body: some View {
        Form {
            Section {
                KeyboardShortcuts.Recorder("Open the palette", name: .palette)
                KeyboardShortcuts.Recorder("Start or stop the timer", name: .toggleTimer)
                KeyboardShortcuts.Recorder("Continue the last session", name: .resumeLast)
                KeyboardShortcuts.Recorder("Add a session", name: .newSession)
            } header: {
                Text("From any app")
            } footer: {
                Text("Shortcuts that act without a window confirm at the bottom of the screen.")
                    .foregroundStyle(.secondary)
            }
            Section {
                ForEach(hotkeys.projects, id: \.self) { id in
                    let project = model.project(id)
                    HStack {
                        ProjectMark(tint: project?.tint ?? .secondary, size: 8)
                        Text(project == nil ? String(localized: "Unknown project") : model.label(id))
                            .foregroundStyle(project?.archived == false ? .primary : .secondary)
                        Spacer()
                        KeyboardShortcuts.Recorder(for: .project(id))
                        Button("Remove", systemImage: "minus.circle") { hotkeys.remove(id) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                Picker("Add a project", selection: $adding) {
                    Text("Choose…").tag(UUID?.none)
                    ForEach(model.activeProjects.filter { !hotkeys.projects.contains($0.id) }) {
                        Text(model.label($0.id)).tag(Optional($0.id))
                    }
                }
                .onChange(of: adding) { _, id in
                    if let id { hotkeys.add(id) }
                    adding = nil
                }
            } header: {
                Text("Projects")
            } footer: {
                Text("A project’s shortcut starts it, switching from whatever runs; pressed again, it stops.")
                    .foregroundStyle(.secondary)
            }
            Section {
                key(["↩"], String(localized: "Run the first action"))
                key([PaletteKey.secondary.label], String(localized: "Run the second action"))
                key(["⌘K"], String(localized: "Show every action"))
                key(
                    [PaletteKey.edit, .duplicate, .delete].map(\.label), String(localized: "Edit, duplicate, delete"))
                key([PaletteKey.new.label], String(localized: "Add a session"))
            } header: {
                Text("In the palette")
            } footer: {
                Text(
                    "Type a session to record it: “1h30 review Acme”, “9-10h standup Globex”, “yesterday 2h audit”. A project alone starts its timer."
                )
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func key(_ keys: [String], _ action: String) -> some View {
        LabeledContent {
            HStack(spacing: 4) { ForEach(keys, id: \.self) { KeyCap($0) } }
        } label: {
            Text(action)
        }
    }
}

private struct UpdateSettings: View {
    let updater: AppUpdater
    var body: some View {
        Form {
            Section {
                Picker("Channel", selection: Binding(get: { updater.channel }, set: { updater.select($0) })) {
                    ForEach(UpdateChannel.allCases) { Text($0.title).tag($0) }
                }
                .disabled(updater.unavailableReason != nil)
                Toggle(
                    "Check automatically",
                    isOn: Binding(get: { updater.automaticallyChecks }, set: { updater.setAutomaticChecks($0) })
                )
                .disabled(updater.unavailableReason != nil)
                Button("Check for updates…", action: updater.check).disabled(!updater.canCheck)
            } footer: {
                Text(
                    updater.unavailableReason
                        ?? String(
                            localized:
                                "Stable, Beta and Nightly are one app with the same data. Going back to Stable waits for a newer stable version."
                        )
                )
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
