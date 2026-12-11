import BallastCore
import SwiftUI

/// Adds or edits a session from the calendar. A billed session opens read-only: the invoice holds it.
struct EntryEditor: View {
    let model: AppModel
    let request: EntryEditorRequest
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var projectId: UUID?
    @State private var start: Date
    @State private var end: Date
    @State private var running: Bool
    @State private var billable: Bool
    @State private var validation: String?
    @FocusState private var focused: Bool
    private let editsRunningEntry: Bool
    private let readOnly: Bool

    init(model: AppModel, request: EntryEditorRequest) {
        self.model = model
        self.request = request
        let projectId = request.entry?.projectId ?? model.nextTimerProject
        editsRunningEntry = request.entry?.isRunning ?? false
        readOnly = request.entry?.isBilled ?? false
        _title = State(initialValue: request.entry?.title ?? "")
        _projectId = State(initialValue: projectId)
        let start = request.entry?.startedAt ?? request.start ?? .now.addingTimeInterval(-3600)
        _start = State(initialValue: start)
        _end = State(
            initialValue: request.entry?.endedAt ?? request.end ?? min(.now, start.addingTimeInterval(3600)))
        _running = State(initialValue: editsRunningEntry)
        _billable = State(
            initialValue: request.entry?.billable ?? projectId.flatMap(model.project)?.billable ?? true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(request.entry == nil ? "Add a session" : readOnly ? "Billed session" : "Edit the session")
                    .font(.title3.weight(.semibold))
                Text(
                    readOnly
                        ? "An invoice holds this session, so it can’t be changed here."
                        : "Ballast keeps the rate the session was recorded with while its project stays the same."
                )
                .font(.subheadline).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 18) {
                FieldRow(label: String(localized: "Description")) {
                    TextField("What did you work on?", text: $title).ballastField().focused($focused)
                }
                FieldRow(label: String(localized: "Project")) {
                    ProjectPicker(model: model, selection: $projectId)
                }
                HStack(alignment: .top, spacing: 12) {
                    FieldRow(label: String(localized: "Start")) {
                        DateTimeField(date: $start, calendar: model.workingDay.calendar)
                    }
                    if !running {
                        FieldRow(label: String(localized: "End")) {
                            DateTimeField(date: $end, calendar: model.workingDay.calendar)
                        }
                    }
                }
                Badge(text: Display.duration((running ? Date.now : end).timeIntervalSince(start))).monospacedDigit()
                SwitchRow(
                    title: String(localized: "Billable"),
                    detail: String(localized: "Counts towards the unbilled total and the next invoice."),
                    isOn: $billable)
                if editsRunningEntry {
                    SwitchRow(
                        title: String(localized: "Timer running"),
                        detail: String(localized: "Turn off to set an end time."), isOn: $running)
                }
            }
            .disabled(readOnly)
            if let validation {
                Label(validation, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(Theme.danger)
            }
            HStack(spacing: 8) {
                if let entry = request.entry, !readOnly {
                    Button {
                        model.delete(entry)
                        dismiss()
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .buttonStyle(BallastButtonStyle(kind: .destructiveGhost))
                }
                Spacer()
                if readOnly {
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.primary)
                } else {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.outline)
                    Button("Save", action: save).keyboardShortcut(.defaultAction).buttonStyle(.primary)
                        .disabled(projectId == nil)
                }
            }
            .padding(.top, 4)
        }
        .padding(24).frame(width: 480)
        .onAppear { focused = !readOnly }
        .onChange(of: projectId) { _, id in
            if request.entry == nil, let project = id.flatMap(model.project) { billable = project.billable }
        }
    }

    private func save() {
        guard let projectId else { return }
        let ended = running ? nil : end
        if let ended, ended <= start {
            validation = String(localized: "The end must come after the start.")
            return
        }
        if (ended ?? start) > .now.addingTimeInterval(60) {
            validation = String(localized: "A session can’t be in the future.")
            return
        }
        var entry = request.entry ?? TimeEntry(projectId: projectId, startedAt: start)
        entry.projectId = projectId
        entry.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.startedAt = start
        entry.endedAt = ended
        entry.billable = billable
        model.save(entry)
        dismiss()
    }
}
