import ActivityKit
import BallastCore
import SwiftUI

/// What the editor opens on: a session, or a new one with what is known of it.
struct EntryEditorRequest: Identifiable {
    let id = UUID()
    var entry: TimeEntry?
    var projectId: UUID?
    var title: String?
    var start: Date?
    var end: Date?
    /// Saving records this suggestion as the session and settles it.
    var suggestion: Suggestion?
    /// A new session that opens as a running timer (from `start`).
    var running = false

    /// `title` replaces the session's in the form (a proposed description).
    init(entry: TimeEntry? = nil, projectId: UUID? = nil, title: String? = nil) {
        self.entry = entry
        self.title = title
        self.projectId = projectId
    }

    init(_ suggestion: Suggestion) {
        self.suggestion = suggestion
        projectId = suggestion.projectId
        title = suggestion.title
        start = suggestion.start
        end = suggestion.end
    }
}

/// Adds or edits a session, inside the palette. A session in a statement opens read-only: change it on the web.
/// Return in the description or ⌘S saves; Escape goes back without saving.
struct EntryEditor: View {
    let model: AppModel
    let request: EntryEditorRequest
    /// Called after a save or a delete, and on Cancel.
    let done: () -> Void
    /// Bumped by the palette for ⌘S.
    let saveSignal: Int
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

    init(model: AppModel, request: EntryEditorRequest, saveSignal: Int = 0, done: @escaping () -> Void) {
        self.model = model
        self.request = request
        self.saveSignal = saveSignal
        self.done = done
        let projectId = request.entry?.projectId ?? request.projectId ?? model.nextTimerProject
        editsRunningEntry = request.entry?.isRunning ?? false
        readOnly = request.entry?.isHeld ?? false
        _title = State(initialValue: request.title ?? request.entry?.title ?? "")
        _projectId = State(initialValue: projectId)
        let start = request.entry?.startedAt ?? request.start ?? .now.addingTimeInterval(-3600)
        _start = State(initialValue: start)
        _end = State(
            initialValue: request.entry?.endedAt ?? request.end ?? min(.now, start.addingTimeInterval(3600)))
        _running = State(initialValue: editsRunningEntry || (request.entry == nil && request.running))
        _billable = State(
            initialValue: request.entry?.billable ?? projectId.flatMap(model.project)?.billable ?? true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if readOnly {
                Label("A statement holds this session, so it can’t be changed here.", systemImage: "lock.fill")
                    .font(.callout).foregroundStyle(.secondary)
            }
            fields
            if let validation {
                ErrorText(validation)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            Spacer(minLength: 0)
            actions
        }
        .animation(Motion.quick, value: validation)
        .onAppear { focused = !readOnly }
        .onChange(of: projectId) { _, id in
            if request.entry == nil, let project = id.flatMap(model.project) { billable = project.billable }
        }
        .onChange(of: saveSignal) { if !readOnly { save() } }
    }

    /// "1h30", or what is wrong with the times.
    private var length: String {
        let seconds = (running ? Date.now : end).timeIntervalSince(start)
        return seconds > 0 ? Display.duration(seconds) : "–"
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 14) {
            FieldRow(label: String(localized: "Description")) {
                TextField("What did you work on?", text: $title).ballastField().focused($focused)
                    .onSubmit { if !readOnly { save() } }
            }
            FieldRow(label: String(localized: "Project")) {
                ProjectPicker(model: model, selection: $projectId)
            }
            HStack(alignment: .top, spacing: 12) {
                FieldRow(label: String(localized: "From")) {
                    DateTimeField(date: $start, calendar: model.workingDay.calendar)
                }
                if !running {
                    FieldRow(label: String(localized: "To")) {
                        DateTimeField(date: $end, calendar: model.workingDay.calendar)
                    }
                }
            }
            SwitchRow(
                title: String(localized: "Billable"),
                detail: String(localized: "Counts towards the time to bill and the next statement."),
                isOn: $billable)
            if editsRunningEntry || request.running {
                SwitchRow(
                    title: String(localized: "Timer running"),
                    detail: String(localized: "Turn off to set an end time."), isOn: $running)
            }
        }
        .disabled(readOnly)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if let entry = request.entry, !readOnly {
                Button {
                    model.delete(entry)
                    done()
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .buttonStyle(BallastButtonStyle(kind: .destructiveGhost))
            }
            Badge(text: length).monospacedDigit()
            Spacer()
            if readOnly {
                Button("Close", action: done).buttonStyle(.primary)
            } else {
                Button(action: done) {
                    HStack(spacing: 6) {
                        Text("Cancel")
                        KeyCap("esc")
                    }
                }
                .buttonStyle(.ghost)
                Button(action: save) {
                    HStack(spacing: 6) {
                        Text(request.entry == nil ? "Add session" : "Save")
                        KeyCap("⌘S", onInk: true)
                    }
                }
                .buttonStyle(.primary).disabled(projectId == nil)
            }
        }
    }

    private func save() {
        guard let projectId else { return }
        let ended = running ? nil : end
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var entry = TimeEntry(
            projectId: projectId, title: title, startedAt: start, endedAt: ended, billable: billable)
        if let opened = request.entry, var current = model.current(opened) {
            // The session may have changed since the form opened (its timer stopped, say): only what was edited here
            // changes.
            if projectId != opened.projectId { current.projectId = projectId }
            if title != opened.title { current.title = title }
            if start != opened.startedAt { current.startedAt = start }
            if ended != opened.endedAt { current.endedAt = ended }
            if billable != opened.billable { current.billable = billable }
            entry = current
        }
        validation =
            title.utf16.count > TimeEntry.titleLimit
            ? String(localized: "A description holds \(TimeEntry.titleLimit) characters at most.")
            : model.problem(start: entry.startedAt, end: entry.endedAt)
        guard validation == nil else { return }
        model.record(entry, isNew: request.entry == nil, suggestion: request.suggestion, announce: true)
        done()
    }
}
