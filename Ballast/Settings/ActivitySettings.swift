import ActivityKit
import AppKit
import BallastCore
import Permissions
import SwiftUI

/// Settings › Activity: what is read (the sources from the registry, each with its permissions), the work
/// folders and rules that name projects, what is never recorded, and what is kept.
struct ActivitySettings: View {
    let model: AppModel
    let activity: ActivityCenter
    @State private var confirmClear = false
    @State private var newDomain = ""

    var body: some View {
        Form {
            tracking
            sources
            folders
            rules
            exclusions
            recorded
        }
        .formStyle(.grouped)
        .task { await activity.refreshPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await activity.refreshPermissions() }
        }
    }

    // MARK: Tracking

    private var tracking: some View {
        Section {
            LabeledContent("Tracking") {
                if let until = activity.preferences.pausedUntil, activity.preferences.isPaused() {
                    HStack {
                        Text("Paused until \(until.formatted(date: .omitted, time: .shortened))")
                            .foregroundStyle(.secondary)
                        Button("Resume") { activity.pause(for: nil) }
                    }
                } else {
                    Menu("Pause") {
                        Button("For an hour") { activity.pause(for: 3600) }
                        Button("For four hours") { activity.pause(for: 4 * 3600) }
                        Button("Until tomorrow") {
                            let tomorrow = model.workingDay.interval(containing: .now).end
                            activity.pause(for: tomorrow.timeIntervalSinceNow)
                        }
                    }
                    .fixedSize()
                    .disabled(activity.preferences.sources.isEmpty)
                }
            }
        } footer: {
            Text(
                "Everything is read and kept on this Mac. Raw activity never leaves it: only a condensed summary goes to your Ballast server, and only when the server writes your descriptions. Never screenshots, keystrokes or screen recordings."
            )
            .foregroundStyle(.secondary)
        }
    }

    // MARK: Sources

    private var sources: some View {
        Section("Sources") {
            ForEach(activity.registry.entries) { entry in
                Toggle(isOn: Binding(get: { activity.isOn(entry.id) }, set: { activity.set(entry.id, $0) })) {
                    Label {
                        Text(entry.title)
                        Text(entry.detail)
                    } icon: {
                        Image(systemName: entry.symbol).foregroundStyle(.secondary).frame(width: 20)
                    }
                }
                if activity.isOn(entry.id) {
                    ForEach(shown(entry.permissions), id: \.self) { permission in
                        PermissionRow(activity: activity, permission: permission).padding(.leading, 28)
                    }
                }
            }
        }
    }

    /// The permissions worth a row: browsers only when installed.
    private func shown(_ permissions: [Permission]) -> [Permission] {
        permissions.filter {
            if case .automation(let bundleID) = $0 { return Permissions.isInstalled(bundleID) }
            return true
        }
    }

    // MARK: Folders and rules

    private var folders: some View {
        Section {
            ForEach(activity.preferences.folders) { folder in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(folder.name)
                        Text(lastActivity(folder)).font(.caption).foregroundStyle(.secondary)
                    }
                    .help(folder.path)
                    Spacer()
                    ProjectMenu(model: model, selection: folder.projectId) { id in
                        activity.update { preferences in
                            if let index = preferences.folders.firstIndex(of: folder) {
                                preferences.folders[index].projectId = id
                            }
                        }
                    }
                    RemoveButton { activity.update { $0.folders.removeAll { $0 == folder } } }
                }
            }
            Button("Add a folder…", action: chooseFolders)
        } header: {
            Text("Work folders")
        } footer: {
            Text(
                "Activity in a folder linked to a project proposes its timer. Folders that are git repositories also give their commits."
            )
            .foregroundStyle(.secondary)
        }
    }

    private func lastActivity(_ folder: WorkFolder) -> String {
        guard let date = activity.lastActivity(in: folder) else { return String(localized: "No activity yet") }
        return String(localized: "Active \(date.formatted(.relative(presentation: .named)))")
    }

    private var rules: some View {
        Section {
            ForEach(activity.preferences.rules) { rule in
                RuleRow(model: model, activity: activity, rule: rule)
            }
            Button("Add a rule") {
                guard let project = model.nextTimerProject else { return }
                activity.update { $0.rules.append(AttributionRule(match: .domain, pattern: "", projectId: project)) }
            }
            .disabled(model.activeProjects.isEmpty)
        } header: {
            Text("Rules")
        } footer: {
            Text("An app, a website or words in a window title that always mean one project.")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Never recorded

    private var exclusions: some View {
        Section {
            DisclosureGroup("Apps (\(activity.preferences.exclusions.apps.count))") {
                ForEach(activity.preferences.exclusions.apps, id: \.self) { bundleID in
                    HStack {
                        Text(Self.appName(bundleID)).help(bundleID)
                        Spacer()
                        RemoveButton { activity.update { $0.exclusions.apps.removeAll { $0 == bundleID } } }
                    }
                }
                Button("Add an app…", action: chooseApps)
            }
            DisclosureGroup("Websites (\(activity.preferences.exclusions.domains.count))") {
                ForEach(activity.preferences.exclusions.domains, id: \.self) { domain in
                    HStack {
                        Text(domain)
                        Spacer()
                        RemoveButton { activity.update { $0.exclusions.domains.removeAll { $0 == domain } } }
                    }
                }
                HStack {
                    TextField("Website", text: $newDomain, prompt: Text(verbatim: "example.com"))
                        .onSubmit(addDomain)
                    Button("Add", action: addDomain).disabled(newDomain.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Button("Restore the defaults") { activity.update { $0.exclusions = .defaults } }
                .disabled(activity.preferences.exclusions == .defaults)
        } header: {
            Text("Never recorded")
        } footer: {
            Text(
                "Nothing is read while these apps or websites are in front. A word without a dot (“bank”) matches any address that contains it."
            )
            .foregroundStyle(.secondary)
        }
    }

    private func addDomain() {
        let domain = newDomain.trimmingCharacters(in: .whitespaces).lowercased()
        guard !domain.isEmpty else { return }
        activity.update { if !$0.exclusions.domains.contains(domain) { $0.exclusions.domains.append(domain) } }
        newDomain = ""
    }

    static func appName(_ bundleID: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map {
            FileManager.default.displayName(atPath: $0.path).replacing(".app", with: "")
        } ?? bundleID
    }

    // MARK: Recorded

    private var recorded: some View {
        Section {
            Picker(
                "Keep raw activity",
                selection: Binding(
                    get: { activity.preferences.retentionDays },
                    set: { days in activity.update { $0.retentionDays = days } })
            ) {
                ForEach(ActivityPreferences.retentionChoices, id: \.self) { Text("\($0) days").tag($0) }
            }
            DisclosureGroup("Recorded lately") {
                let events = activity.latestEvents()
                if events.isEmpty { Text("Nothing recorded.").foregroundStyle(.secondary) }
                ForEach(events) { event in
                    HStack(alignment: .firstTextBaseline) {
                        Text(event.start.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(describe(event)).lineLimit(1).truncationMode(.middle)
                    }
                    .font(.subheadline)
                }
            }
            DisclosureGroup("What was observed") {
                if activity.observations.isEmpty { Text("Nothing observed.").foregroundStyle(.secondary) }
                ForEach(activity.observations.prefix(30)) { line in
                    HStack(alignment: .firstTextBaseline) {
                        Text(line.at.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text(line.summary)
                    }
                    .font(.subheadline)
                }
            }
            Button("Clear what was recorded…", role: .destructive) { confirmClear = true }
                .confirmationDialog("Clear what was recorded?", isPresented: $confirmClear) {
                    Button("Clear", role: .destructive) { activity.clear() }
                } message: {
                    Text(
                        "The raw activity, the observed log and the suggestions you haven’t accepted are deleted from this Mac. Sessions stay."
                    )
                }
        } header: {
            Text("Recorded on this Mac")
        }
    }

    /// "Xcode · Engine.swift — ballast", "Safari · Linear (linear.app)".
    private func describe(_ event: ActivityEvent) -> String {
        let what = event.appName ?? activity.registry.entry(event.source)?.title ?? event.source.rawValue
        let detail = [event.title, event.host].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return detail.isEmpty ? what : "\(what) · \(detail)"
    }

    // MARK: Panels

    private func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add")
        guard panel.runModal() == .OK else { return }
        activity.update { preferences in
            for url in panel.urls where !preferences.folders.contains(where: { $0.path == url.path }) {
                preferences.folders.append(WorkFolder(path: url.path))
            }
        }
    }

    private func chooseApps() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add")
        guard panel.runModal() == .OK else { return }
        let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        activity.update { preferences in
            for id in ids where !preferences.exclusions.apps.contains(id) { preferences.exclusions.apps.append(id) }
        }
    }
}

/// A permission's status, and the button that asks for it (or opens System Settings once refused).
private struct PermissionRow: View {
    let activity: ActivityCenter
    let permission: Permission

    var body: some View {
        let status = activity.permissions[permission]
        HStack(spacing: 6) {
            Image(systemName: status == .granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(status == .granted ? Theme.positive : Theme.warning)
            Text(name).font(.subheadline)
            Spacer()
            Text(state(status)).font(.subheadline).foregroundStyle(.secondary)
            if status != .granted {
                Button(status == .denied ? "Open System Settings" : "Allow…") {
                    Task { await activity.request(permission) }
                }
                .controlSize(.small)
            }
        }
    }

    private var name: String {
        switch permission {
        case .accessibility: String(localized: "Accessibility")
        case .calendars: String(localized: "Calendars")
        case .notifications: String(localized: "Notifications")
        case .automation(let bundleID): ActivitySettings.appName(bundleID)
        }
    }

    private func state(_ status: PermissionStatus?) -> String {
        switch status {
        case .granted: String(localized: "Allowed")
        case .denied: String(localized: "Not allowed")
        case .unknown: String(localized: "Asked when it opens")
        case .notDetermined, nil: String(localized: "Not allowed yet")
        }
    }
}

/// "Website hybird.atlassian.net → Hybird · Ellie".
private struct RuleRow: View {
    let model: AppModel
    let activity: ActivityCenter
    let rule: AttributionRule
    @State private var pattern = ""

    var body: some View {
        HStack {
            Picker("Match", selection: Binding(get: { rule.match }, set: { match in change { $0.match = match } })) {
                Text("Website").tag(AttributionRule.Match.domain)
                Text("App").tag(AttributionRule.Match.app)
                Text("Title").tag(AttributionRule.Match.title)
            }
            .labelsHidden().fixedSize()
            TextField("Pattern", text: $pattern, prompt: Text(prompt))
                .labelsHidden()
                .onAppear { pattern = rule.pattern }
                .onChange(of: pattern) { _, value in change { $0.pattern = value } }
            ProjectMenu(model: model, selection: rule.projectId, allowsNone: false) { id in
                if let id { change { $0.projectId = id } }
            }
            RemoveButton { activity.update { $0.rules.removeAll { $0.id == rule.id } } }
        }
    }

    private var prompt: String {
        switch rule.match {
        case .domain: "hybird.atlassian.net"
        case .app: "com.figma.Desktop"
        case .title: String(localized: "Words in the title")
        }
    }

    private func change(_ edit: (inout AttributionRule) -> Void) {
        activity.update { preferences in
            if let index = preferences.rules.firstIndex(where: { $0.id == rule.id }) { edit(&preferences.rules[index]) }
        }
    }
}

/// A native menu of the active projects, by client.
struct ProjectMenu: View {
    let model: AppModel
    let selection: UUID?
    var allowsNone = true
    let select: (UUID?) -> Void

    var body: some View {
        Picker("Project", selection: Binding(get: { selection }, set: { select($0) })) {
            if allowsNone { Text("No project").tag(UUID?.none) }
            ForEach(model.activeProjects) { Text(model.label($0.id)).tag(Optional($0.id)) }
        }
        .labelsHidden()
        .frame(width: 190)
    }
}

private struct RemoveButton: View {
    let action: () -> Void
    var body: some View {
        Button("Remove", systemImage: "minus.circle", action: action).labelStyle(.iconOnly).buttonStyle(.borderless)
    }
}
