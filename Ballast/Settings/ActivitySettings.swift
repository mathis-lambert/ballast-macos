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
        .task {
            activity.loadRecorded()
            await activity.refreshPermissions()
        }
        .onChange(of: activity.preferences.folders) { activity.loadRecorded() }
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
                        Text("Paused until \(Display.time(until, zone: model.timeZone))")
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
                    ForEach(entry.permissions.filter(Permissions.isApplicable), id: \.self) { permission in
                        PermissionRow(activity: activity, permission: permission).padding(.leading, 28)
                    }
                }
            }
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
                    TargetMenu(model: model, selection: folder.target) { target in
                        activity.update { preferences in
                            if let index = preferences.folders.firstIndex(of: folder) {
                                preferences.folders[index].target = target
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
                "Link a folder to a whole client or to one project: activity in it proposes a timer. A folder inside another linked one wins. Git repositories in these folders, up to two levels inside, also give their commits."
            )
            .foregroundStyle(.secondary)
        }
    }

    private func lastActivity(_ folder: WorkFolder) -> String {
        guard let date = activity.folderActivity[folder.path] else { return String(localized: "No activity yet") }
        return String(localized: "Active \(Display.dayAndTime(date, zone: model.timeZone))")
    }

    private var rules: some View {
        Section {
            ForEach(activity.preferences.rules) { rule in
                RuleRow(model: model, activity: activity, rule: rule)
            }
            Button("Add a rule") {
                guard let project = model.nextTimerProject else { return }
                activity.update {
                    $0.rules.append(AttributionRule(match: .domain, pattern: "", target: .project(project)))
                }
            }
            .disabled(model.activeProjects.isEmpty)
        } header: {
            Text("Rules")
        } footer: {
            Text("An app, a website or words in a window title that always mean one client or one project.")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Never recorded

    private var exclusions: some View {
        Section {
            DisclosureGroup("Apps (\(activity.preferences.exclusions.apps.count))") {
                ForEach(activity.preferences.exclusions.apps, id: \.self) { bundleID in
                    HStack {
                        Text(Permissions.appName(bundleID)).help(bundleID)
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

    // MARK: Recorded

    private var recorded: some View {
        Section {
            Picker(
                "Keep raw activity",
                selection: activity.binding(\.retentionDays)
            ) {
                ForEach(ActivityPreferences.retentionChoices, id: \.self) { Text("\($0) days").tag($0) }
            }
            DisclosureGroup("Recorded lately") {
                let events = activity.latestEvents
                if events.isEmpty { Text("Nothing recorded.").foregroundStyle(.secondary) }
                ForEach(events) { event in
                    HStack(alignment: .firstTextBaseline) {
                        Text(Display.time(event.start, zone: model.timeZone)).monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(describe(event)).lineLimit(1).truncationMode(.middle)
                    }
                    .font(.subheadline)
                }
            }
            DisclosureGroup("What was observed") {
                if activity.observations.isEmpty { Text("Nothing observed.").foregroundStyle(.secondary) }
                ForEach(activity.observations) { line in
                    HStack(alignment: .firstTextBaseline) {
                        Text(Display.dayAndTime(line.at, zone: model.timeZone)).foregroundStyle(.secondary)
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
struct PermissionRow: View {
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
        case .automation(let bundleID): Permissions.appName(bundleID)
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

/// "Website hybird.atlassian.net → Hybird · Ellie", or "→ Hybird" for the whole client.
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
            TargetMenu(model: model, selection: rule.target, allowsNone: false) { target in
                if let target { change { $0.target = target } }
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

/// A native menu of what a folder or a rule links to: each client with active projects, selectable as a whole
/// ("Hybird — whole client"), its projects indented below it. The closed menu shows "Hybird" or "Hybird · Ellie".
struct TargetMenu: View {
    let model: AppModel
    let selection: Target?
    var allowsNone = true
    let select: (Target?) -> Void

    var body: some View {
        // The menu lists the choices with a check on the current one; its button names the target in full.
        Menu {
            Picker("Link to", selection: Binding(get: { selection }, set: { select($0) })) {
                if allowsNone { Text("Not linked").tag(Target?.none) }
                ForEach(groups, id: \.client.id) { group in
                    Divider()
                    Text("\(group.client.name) — whole client").tag(Optional(Target.client(group.client.id)))
                    ForEach(group.projects) { project in
                        // Indented under its client (NSMenu's indentation isn't reachable from SwiftUI).
                        Text(verbatim: "\u{2003}\(project.name)").tag(Optional(Target.project(project.id)))
                    }
                }
                // A target no longer listed (an archived project, a client without active projects) still shows.
                if let selection, !listed(selection) { Text(model.label(selection)).tag(Optional(selection)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(title)
        }
        .fixedSize()
        .frame(width: 210, alignment: .trailing)
        .help(title)
    }

    /// "Hybird (whole client)", "Hybird · Ellie", "Not linked".
    private var title: String {
        switch selection {
        case .client: String(localized: "\(model.label(selection)) (whole client)")
        case .project: model.label(selection)
        case nil: String(localized: "Not linked")
        }
    }

    private var groups: [(client: Client, projects: [Project])] {
        let projects = model.activeProjects
        return model.clients.compactMap { client in
            let own = projects.filter { $0.clientId == client.id }.sorted { $0.name < $1.name }
            return own.isEmpty ? nil : (client, own)
        }
        .sorted { $0.client.name.localizedCaseInsensitiveCompare($1.client.name) == .orderedAscending }
    }

    private func listed(_ target: Target) -> Bool {
        groups.contains { group in
            target == .client(group.client.id) || group.projects.contains { target == .project($0.id) }
        }
    }
}

private struct RemoveButton: View {
    let action: () -> Void
    var body: some View {
        Button("Remove", systemImage: "minus.circle", action: action).labelStyle(.iconOnly).buttonStyle(.borderless)
    }
}
