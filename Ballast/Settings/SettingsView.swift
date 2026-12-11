import BallastCore
import KeyboardShortcuts
import ServiceManagement
import SwiftUI

/// Native Settings: grouped forms, system controls (DESIGN.md: the frame stays native).
struct SettingsView: View {
    let model: AppModel
    let activity: ActivityCenter
    let updater: AppUpdater

    var body: some View {
        TabView {
            Tab("Account", systemImage: "person.crop.circle") { AccountSettings(model: model) }
            Tab("Shortcuts", systemImage: "keyboard") { ShortcutSettings() }
            Tab("Suggestions", systemImage: "sparkles") { ActivitySettings(model: model, activity: activity) }
            Tab("Updates", systemImage: "arrow.triangle.2.circlepath") { UpdateSettings(updater: updater) }
        }
        .frame(width: 540)
        .frame(minHeight: 380)
    }
}

private struct AccountSettings: View {
    @Bindable var model: AppModel
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section("Ballast") {
                if let account = model.account {
                    LabeledContent("Server", value: account.server.absoluteString)
                    LabeledContent("Status", value: status)
                    if let last = model.lastSync {
                        LabeledContent("Last sync", value: last.formatted(date: .abbreviated, time: .shortened))
                    }
                    LabeledContent("Waiting to be sent", value: "\(model.pending)")
                    HStack {
                        Button("Sync now") { Task { await model.syncNow() } }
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
        case .online: String(localized: "Connected")
        case .offline(let since):
            String(localized: "Offline since \(since.formatted(date: .omitted, time: .shortened))")
        case .expired: String(localized: "Signed out: sign in again")
        case .signingIn: String(localized: "Signing in…")
        case .signedOut: String(localized: "Not signed in")
        }
    }
}

private struct ShortcutSettings: View {
    var body: some View {
        Form {
            Section {
                KeyboardShortcuts.Recorder("Start or stop the timer", name: .toggleTimer)
                KeyboardShortcuts.Recorder("Quick entry", name: .quickEntry)
            } footer: {
                Text("These work from any app.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct ActivitySettings: View {
    let model: AppModel
    @Bindable var activity: ActivityCenter

    var body: some View {
        Form {
            Section {
                toggle(
                    .idle, String(localized: "Idle while the timer runs"),
                    String(
                        localized: "No input for a while, the screen locked or the Mac asleep: keep, remove or stop."))
                if activity.isOn(.idle) {
                    Stepper("After \(activity.idleMinutes) minutes", value: $activity.idleMinutes, in: 2...60)
                }
                toggle(
                    .longTimer, String(localized: "Timers that run unusually long"),
                    String(localized: "Across the night, or more than twice your usual session."))
                toggle(
                    .calendar, String(localized: "Calendar events"),
                    String(
                        localized: "Events of the last 7 days with no session at their time. Reads times and titles."))
                if activity.isOn(.calendar) && activity.calendarAccess != .fullAccess {
                    Text("Allow Ballast in System Settings › Privacy & Security › Calendars.").font(.subheadline)
                        .foregroundStyle(Theme.warning)
                }
                toggle(
                    .commits, String(localized: "Commits"),
                    String(
                        localized: "Your commits in the folders below, grouped into sessions. Reads times and subjects."
                    ))
            } header: {
                Text("Sources")
            } footer: {
                Text(
                    "Everything is read and kept on this Mac. Only a suggestion you accept becomes a session in Ballast. Never screenshots, keystrokes, window titles or browsing history."
                )
                .foregroundStyle(.secondary)
            }

            if activity.isOn(.commits) {
                Section("Repositories") {
                    ForEach(activity.repositories) { repository in
                        HStack {
                            Text(repository.name).help(repository.path)
                            Spacer()
                            Picker(
                                "Project",
                                selection: Binding(
                                    get: { repository.projectId }, set: { activity.link(repository, to: $0) })
                            ) {
                                Text("None").tag(UUID?.none)
                                ForEach(model.activeProjects) { Text(model.label($0.id)).tag(Optional($0.id)) }
                            }
                            .labelsHidden().frame(width: 220)
                            Button("Remove", systemImage: "minus.circle") { activity.remove(repository) }.labelStyle(
                                .iconOnly
                            ).buttonStyle(.borderless)
                        }
                    }
                    Button("Add a repository…", action: chooseRepository)
                }
            }

            Section {
                if activity.observations.isEmpty {
                    Text("Nothing observed.").foregroundStyle(.secondary)
                }
                ForEach(activity.observations.prefix(30)) { line in
                    HStack(alignment: .firstTextBaseline) {
                        Text(line.at.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text(line.summary)
                    }
                    .font(.subheadline)
                }
                Button("Clear what was observed", role: .destructive) { activity.clear() }
                    .disabled(activity.observations.isEmpty && model.suggestions.isEmpty)
            } header: {
                Text("What was observed")
            }
        }
        .formStyle(.grouped)
    }

    private func toggle(_ source: ActivitySource, _ title: String, _ detail: String) -> some View {
        Toggle(isOn: Binding(get: { activity.isOn(source) }, set: { activity.set(source, $0) })) {
            Text(title)
            Text(detail)
        }
    }

    private func chooseRepository() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add")
        if panel.runModal() == .OK {
            for url in panel.urls where FileManager.default.fileExists(atPath: url.appending(path: ".git").path) {
                activity.addRepository(url)
            }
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
