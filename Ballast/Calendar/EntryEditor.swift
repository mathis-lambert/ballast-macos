import BallastCore
import SwiftUI

/// Adds or edits a session, in a sheet or inline in the Sessions inspector. A billed session opens read-only:
/// the invoice holds it.
struct EntryEditor: View {
    let model: AppModel
    let request: EntryEditorRequest
    /// In the inspector: no heading or Cancel; Save shows once something changed, Escape takes it back.
    let inline: Bool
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

    init(model: AppModel, request: EntryEditorRequest, inline: Bool = false) {
        self.model = model
        self.request = request
        self.inline = inline
        let projectId = request.entry?.projectId ?? request.projectId ?? model.nextTimerProject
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
        VStack(alignment: .leading, spacing: inline ? 14 : 18) {
            if !inline { heading }
            fields
            if let validation {
                Label(validation, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(Theme.danger)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if inline { inlineActions } else { sheetActions }
        }
        .padding(inline ? 0 : 24).frame(width: inline ? nil : 480)
        .animation(Motion.quick, value: validation)
        .animation(Motion.quick, value: isDirty)
        .onAppear { focused = !readOnly && !inline }
        .onChange(of: projectId) { _, id in
            if request.entry == nil, let project = id.flatMap(model.project) { billable = project.billable }
        }
    }

    /// Something differs from the session as it was opened.
    private var isDirty: Bool {
        guard let entry = request.entry else { return true }
        return title != entry.title || projectId != entry.projectId || start != entry.startedAt
            || (running ? nil : end) != entry.endedAt || billable != entry.billable
    }

    private var heading: some View {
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
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: inline ? 14 : 18) {
            FieldRow(label: String(localized: "Description")) {
                TextField("What did you work on?", text: $title).ballastField().focused($focused)
                    .onSubmit { if inline && isDirty && !readOnly { save() } }
            }
            FieldRow(label: String(localized: "Project")) {
                ProjectPicker(model: model, selection: $projectId)
            }
            let dates =
                inline
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            dates {
                FieldRow(label: String(localized: "From")) {
                    DateTimeField(date: $start, calendar: model.workingDay.calendar)
                }
                if !running {
                    FieldRow(label: String(localized: "To")) {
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
    }

    private var inlineActions: some View {
        HStack(spacing: 8) {
            if let entry = request.entry, !readOnly {
                Button {
                    model.delete(entry)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .buttonStyle(BallastButtonStyle(kind: .destructiveGhost))
            }
            Spacer()
            if isDirty && !readOnly {
                Button("Revert", action: revert).buttonStyle(.ghost).keyboardShortcut(.cancelAction)
                Button(action: save) {
                    HStack(spacing: 6) {
                        Text("Save")
                        KeyCap("⌘S", onInk: true)
                    }
                }
                .buttonStyle(.primary).keyboardShortcut("s").disabled(projectId == nil)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
    }

    private func revert() {
        guard let entry = request.entry else { return }
        title = entry.title
        projectId = entry.projectId
        start = entry.startedAt
        end = entry.endedAt ?? .now
        running = entry.isRunning
        billable = entry.billable
        validation = nil
    }

    private var sheetActions: some View {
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
        validation = nil
        if inline {
            model.showToast(String(localized: "Session saved"))
        } else {
            dismiss()
        }
    }
}
