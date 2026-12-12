import BallastCore
import SwiftUI

/// What waits for a decision: suggestions from activity (idle time, long timers, calendar events, commits)
/// and versions replaced during a sync. Each card is one decision.
struct InboxView: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHeader(
                    title: MainSection.inbox.title,
                    subtitle: model.inboxCount == 0
                        ? String(localized: "All caught up.")
                        : String(localized: "\(model.inboxCount) to review")
                )
                if model.inboxCount == 0 {
                    EmptyState(
                        symbol: "checkmark.seal", title: String(localized: "Inbox zero"),
                        message: String(
                            localized:
                                "Suggestions from your activity and versions replaced during a sync land here. Turn sources on in Settings."
                        )
                    ) {
                        SettingsLink {
                            Text("Open Settings")
                        }
                        .buttonStyle(.outline)
                    }
                    .padding(.top, 40)
                }
                if !model.suggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        GroupTitle(title: String(localized: "Suggestions"), count: model.suggestions.count)
                        ForEach(model.suggestions) { suggestion in
                            SuggestionCard(model: model, suggestion: suggestion)
                                .transition(
                                    .asymmetric(
                                        insertion: .opacity, removal: .move(edge: .leading).combined(with: .opacity)))
                        }
                    }
                }
                if !model.overwritten.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        GroupTitle(title: String(localized: "Replaced versions"), count: model.overwritten.count)
                        ForEach(model.overwritten) { record in
                            ReplacedCard(model: model, record: record)
                                .transition(
                                    .asymmetric(
                                        insertion: .opacity, removal: .move(edge: .leading).combined(with: .opacity)))
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
            .animation(Motion.shell, value: model.suggestions.map(\.id))
            .animation(Motion.shell, value: model.overwritten.map(\.id))
        }
        .navigationTitle(MainSection.inbox.title)
    }
}

private struct GroupTitle: View {
    let title: String
    let count: Int
    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.headline)
            Text(verbatim: "\(count)").font(.caption.weight(.semibold)).monospacedDigit()
                .padding(.horizontal, 6).frame(height: 18)
                .background(Control.muted, in: Capsule())
        }
    }
}

struct SuggestionCard: View {
    let model: AppModel
    let suggestion: Suggestion
    @State private var projectId: UUID?

    var body: some View {
        let zone = model.timeZone
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.body).foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(suggestion.title).font(.headline).lineLimit(2)
                    Text(
                        verbatim:
                            "\(Display.dayAndTime(suggestion.start, zone: zone))–\(Display.time(suggestion.end, zone: zone)) · \(Display.duration(suggestion.interval.duration))"
                    )
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    if !suggestion.detail.isEmpty {
                        Text(suggestion.detail).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
                HStack(spacing: 8) {
                    switch suggestion.source {
                    case .idle:
                        Button("Remove idle time") { model.resolveIdle(suggestion, .remove) }.buttonStyle(.primary)
                        Button("Stop then") { model.resolveIdle(suggestion, .stopAtIdle) }.buttonStyle(.outline)
                        Button("Keep") { model.resolveIdle(suggestion, .keep) }.buttonStyle(.ghost)
                    case .longTimer:
                        Button("Stop now") {
                            model.stop()
                            model.dismiss(suggestion)
                        }
                        .buttonStyle(.primary)
                        Button("Keep running") { model.dismiss(suggestion) }.buttonStyle(.ghost)
                    case .calendar, .commits:
                        ProjectPicker(model: model, selection: $projectId).frame(maxWidth: 240)
                        Button("Add session") { if let projectId { model.accept(suggestion, projectId: projectId) } }
                            .buttonStyle(.primary).disabled(projectId == nil)
                        Button("Dismiss") { model.dismiss(suggestion) }.buttonStyle(.ghost)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .card(padding: 16)
        .onAppear { projectId = suggestion.projectId }
    }

    private var symbol: String {
        switch suggestion.source {
        case .idle: "moon.zzz.fill"
        case .longTimer: "hourglass"
        case .calendar: "calendar"
        case .commits: "arrow.triangle.branch"
        }
    }

    private var tint: Color {
        switch suggestion.source {
        case .idle: ProjectTint.color("indigo")
        case .longTimer: Theme.warning
        case .calendar: ProjectTint.color("coral")
        case .commits: ProjectTint.color("teal")
        }
    }
}

struct ReplacedCard: View {
    let model: AppModel
    let record: Overwritten
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: record.reason == .frozen ? "lock.doc" : "arrow.triangle.2.circlepath")
                .font(.body).foregroundStyle(.secondary)
                .frame(width: 34, height: 34)
                .background(Control.muted, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.snapshot.displayTitle).font(.headline).lineLimit(1)
                    Text(verbatim: model.label(record.snapshot.projectId)).font(.callout).foregroundStyle(.secondary)
                    Text(explanation).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    if record.reason != .frozen {
                        Button("Restore this version") { model.restore(record) }.buttonStyle(.primary)
                    }
                    Button("Dismiss") { model.dismiss(record) }.buttonStyle(.ghost)
                }
            }
            Spacer(minLength: 0)
        }
        .card(padding: 16)
    }

    private var explanation: String {
        let range = Display.range(record.snapshot, zone: model.timeZone)
        return switch record.reason {
        case .newerElsewhere: String(localized: "A later edit on another device replaced this Mac’s (\(range)).")
        case .replacedByThisMac: String(localized: "This Mac’s later edit replaced the server’s version (\(range)).")
        case .frozen: String(localized: "Billed by an issued invoice: the invoiced version stays.")
        case .deletedElsewhere: String(localized: "Deleted on another device. Restore adds it again.")
        case .refused:
            record.message.map { String(localized: "Refused: \($0)") }
                ?? String(localized: "The server refused this edit.")
        }
    }
}
