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

    init(entry: TimeEntry? = nil, projectId: UUID? = nil) {
        self.entry = entry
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

/// Adds or edits a session, inside the palette. A billed session opens read-only: the invoice holds it.
/// Return in the description or ⌘S saves; Escape goes back without saving.
struct EntryEditor: View {
    let model: AppModel
    let request: EntryEditorRequest
    /// Called after a save or a delete, and on Cancel.
    let done: () -> Void
    /// Bumped by the palette for ⌘S.
    var saveSignal = 0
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
        readOnly = request.entry?.isBilled ?? false
        _title = State(initialValue: request.entry?.title ?? request.title ?? "")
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
        VStack(alignment: .leading, spacing: 14) {
            if readOnly {
                Label("An invoice holds this session, so it can’t be changed here.", systemImage: "lock.fill")
                    .font(.callout).foregroundStyle(.secondary)
            }
            fields
            if let validation {
                Label(validation, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(Theme.danger)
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
        if let suggestion = request.suggestion {
            model.accept(suggestion, as: entry)
        } else {
            model.save(entry)
        }
        validation = nil
        model.showToast(
            request.entry == nil ? String(localized: "Session added") : String(localized: "Session saved"),
            detail: "\(Display.duration(entry.seconds(at: .now))) · \(model.label(projectId))")
        done()
    }
}
