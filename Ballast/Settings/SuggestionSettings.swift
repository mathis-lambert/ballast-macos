import ActivityKit
import BallastCore
import IdleSource
import Permissions
import SwiftUI

/// Settings › Suggestions: when to propose a timer, what to ask about, who writes session descriptions, and
/// the services connected to the server.
struct SuggestionSettings: View {
    let model: AppModel
    let activity: ActivityCenter

    var body: some View {
        Form {
            timer
            descriptions
            services
        }
        .formStyle(.grouped)
        .task {
            await activity.refreshPermissions()
            await activity.refreshConnectors()
        }
    }

    private func binding<Value>(_ key: WritableKeyPath<ActivityPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { activity.preferences[keyPath: key] }, set: { value in activity.update { $0[keyPath: key] = value } })
    }

    // MARK: Timer

    private var timer: some View {
        Section {
            Toggle(isOn: binding(\.proposesStarts)) {
                Text("Propose a timer when you work on a project")
                Text("Activity in a linked folder, or matching a rule, with no timer running.")
            }
            Picker("Remind me after working without a timer", selection: binding(\.untrackedMinutes)) {
                Text("Never").tag(Int?.none)
                ForEach([30, 45, 60, 90], id: \.self) { Text("\($0) min").tag(Optional($0)) }
            }
            Toggle(isOn: binding(\.asksAboutLongTimers)) {
                Text("Timers that run unusually long")
                Text("Across the night, or more than twice your usual session.")
            }
            Stepper(value: binding(\.idleMinutes), in: 2...60) {
                Text("Ask about time away of \(activity.preferences.idleMinutes) minutes or more")
                Text(
                    activity.isOn(.idle)
                        ? String(localized: "While the timer runs: keep, remove or stop then.")
                        : String(localized: "Needs the Time away source.")
                )
            }
            .disabled(!activity.isOn(.idle))
            PermissionStatusRow(activity: activity)
        } header: {
            Text("Timer")
        } footer: {
            Text("Suggestions show in the panel and the palette; while both are closed, as notifications.")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Descriptions

    private var descriptions: some View {
        Section {
            Toggle(isOn: binding(\.describesOnStop)) {
                Text("Propose a description when a timer stops")
                Text("From what happened during the session, continuing the wording of earlier ones.")
            }
            Picker(
                "Written",
                selection: Binding(
                    get: { activity.summarizer }, set: { kind in activity.update { $0.summarizer = kind } })
            ) {
                Text("On this Mac").tag(SummarizerKind.onDevice)
                Text("By your Ballast server").tag(SummarizerKind.server)
            }
            .disabled(!activity.preferences.describesOnStop)
            Text(explanation).font(.subheadline).foregroundStyle(.secondary)
        } header: {
            Text("Descriptions")
        }
    }

    private var explanation: String {
        switch activity.summarizer {
        case .onDevice:
            switch activity.onDeviceUnavailability {
            case nil:
                return String(
                    localized:
                        "Apple Intelligence writes on this Mac; nothing recorded leaves it. Connected services are read from the server when you are online."
                )
            case .appleIntelligenceOff:
                return String(
                    localized:
                        "Turn on Apple Intelligence in System Settings to write on this Mac. Until then, the server writes from the connected services only."
                )
            case .modelNotReady:
                return String(
                    localized:
                        "Apple Intelligence is getting ready on this Mac. Until then, the server writes from the connected services only."
                )
            case .deviceNotEligible, .signedOut, .serverNotConfigured:
                return String(
                    localized:
                        "This Mac can’t run Apple Intelligence. Choose your Ballast server to have descriptions written."
                )
            }
        case .server:
            if model.account == nil {
                return String(localized: "Sign in to your Ballast server to have it write descriptions.")
            }
            if activity.serverUnavailability == .serverNotConfigured {
                return activity.onDeviceUnavailability == nil
                    ? String(
                        localized:
                            "Server summarisation is unavailable: your Ballast server has no model configured. Apple Intelligence writes on this Mac meanwhile."
                    )
                    : String(
                        localized:
                            "Server summarisation is unavailable: your Ballast server has no model configured, and this Mac can’t write descriptions either."
                    )
            }
            return String(
                localized:
                    "Your server writes from the connected services and a condensed summary of this Mac’s activity (4,000 characters at most). Raw activity stays here."
            )
        }
    }

    // MARK: Connected services

    private var services: some View {
        Section {
            if model.account == nil {
                Text("Sign in to see the services connected to your Ballast server.").foregroundStyle(.secondary)
            } else if let connectors = activity.connectors {
                if connectors.isEmpty { Text("No service connected yet.").foregroundStyle(.secondary) }
                ForEach(connectors) { ConnectorRow(connector: $0) }
            } else {
                Text("The server can’t be reached.").foregroundStyle(.secondary)
            }
            if model.account != nil {
                Button("Manage on the web…") {
                    model.openWeb("settings", query: [URLQueryItem(name: "tab", value: "connections")])
                }
            }
        } header: {
            Text("Connected services")
        } footer: {
            Text(
                "GitHub, Linear, Slack and others are connected on the web. Their activity helps describe sessions."
            )
            .foregroundStyle(.secondary)
        }
    }
}

private struct ConnectorRow: View {
    let connector: Connector

    var body: some View {
        LabeledContent {
            HStack(spacing: 6) {
                if let synced = connector.lastSyncedAt {
                    Text("Synced \(synced.formatted(.relative(presentation: .named)))").foregroundStyle(.secondary)
                }
                Badge(text: state.0, tint: state.1)
            }
            .font(.subheadline)
        } label: {
            Text(connector.name)
            if let account = connector.account { Text(account) }
        }
    }

    private var state: (String, Color?) {
        guard connector.connected else { return (String(localized: "Not connected"), nil) }
        switch connector.status {
        case .error?: return (String(localized: "Error"), Theme.danger)
        case .needsAuth?: return (String(localized: "Sign in again"), Theme.warning)
        default: return (String(localized: "Connected"), Theme.positive)
        }
    }
}

/// Notifications, which deliver suggestions while the panel is closed.
private struct PermissionStatusRow: View {
    let activity: ActivityCenter

    var body: some View {
        let status = activity.permissions[.notifications]
        LabeledContent("Notifications") {
            if status == .granted {
                Text("Allowed").foregroundStyle(.secondary)
            } else {
                Button(status == .denied ? "Open System Settings" : "Allow…") {
                    Task { await activity.request(.notifications) }
                }
            }
        }
    }
}
