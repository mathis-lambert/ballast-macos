import BallastCore
import SwiftUI

/// Every session of the last 100 days as a journal grouped by working day: search, filter by project or by
/// state, move with ↑↓, Return to edit, ⌫ to delete; the selected one opens in the inspector.
struct SessionsView: View {
    @Bindable var model: AppModel
    @State private var query = ""
    @State private var filter = Filter.all
    @State private var selection: UUID?
    /// Opens with the first selection; ⌥⌘I hides or shows it.
    @State private var inspector = SessionsView.inspectorAtFirst
    /// Snapshots open it from the start.
    static var inspectorAtFirst = false

    enum Filter: Hashable { case all, billable, unbilled, billed }

    var body: some View {
        let entries = filtered
        let days = grouped(entries)
        let selected = selection.flatMap { id in model.history.first { $0.id == id } }
        VStack(spacing: 0) {
            FilterBar(model: model, filter: $filter, count: entries.count, total: model.seconds(entries))
            Divider()
            if entries.isEmpty {
                EmptyState(
                    symbol: query.isEmpty ? "tray" : "magnifyingglass",
                    title: query.isEmpty ? String(localized: "No sessions") : String(localized: "No results"),
                    message: query.isEmpty
                        ? String(localized: "Sessions you track appear here, grouped by day.")
                        : String(localized: "Nothing matches “\(query)”. Try a project or a client.")
                ) {
                    if model.sessionProject != nil || filter != .all {
                        Button("Clear filters") {
                            model.sessionProject = nil
                            filter = .all
                        }
                        .buttonStyle(.outline)
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                List(selection: $selection) {
                    ForEach(days, id: \.day) { group in
                        Section {
                            ForEach(group.entries) { entry in
                                SessionRow(model: model, entry: entry)
                                    .tag(entry.id)
                                    .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6))
                                    .listRowSeparator(.hidden)
                            }
                        } header: {
                            DayHeader(model: model, day: group.day, entries: group.entries)
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let entry = ids.first.flatMap({ id in model.history.first { $0.id == id } }) {
                        SessionMenu(model: model, entry: entry)
                    }
                } primaryAction: { ids in
                    if let entry = ids.first.flatMap({ id in model.history.first { $0.id == id } }) {
                        model.edit(entry)
                    }
                }
                .onDeleteCommand {
                    if let selected, !selected.isBilled { model.delete(selected) }
                }
                .onKeyPress(.return) {
                    guard let selected else { return .ignored }
                    model.edit(selected)
                    return .handled
                }
                .onKeyPress(.space) {
                    guard let selected, !selected.isRunning else { return .ignored }
                    model.start(projectId: selected.projectId, title: selected.title)
                    return .handled
                }
            }
        }
        .onChange(of: selection) { _, id in if id != nil { inspector = true } }
        .navigationTitle(MainSection.sessions.title)
        .navigationSubtitle(model.sessionProject.map { model.label($0) } ?? "")
        .searchable(text: $query, placement: .toolbar, prompt: Text("Search sessions"))
        .inspector(isPresented: $inspector) {
            Group {
                if let selected {
                    SessionInspector(model: model, entry: selected).id(selected.id)
                } else {
                    EmptyState(
                        symbol: "cursorarrow.click", title: String(localized: "No session selected"),
                        message: String(localized: "Pick a session to see and edit it here. ↑↓ moves, Return edits.")
                    )
                    .padding(.horizontal, 20)
                }
            }
            .inspectorColumnWidth(min: 280, ideal: 320, max: 420)
        }
        .toolbar {
            ToolbarItem {
                Button {
                    model.editor = EntryEditorRequest()
                } label: {
                    Label("New session", systemImage: "plus")
                }
                .help("New session (⌘N)")
            }
            ToolbarItem {
                Button {
                    inspector.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.trailing")
                }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .help("Show or hide the inspector (⌥⌘I)")
            }
        }
    }

    private var filtered: [TimeEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        return model.history.reversed().filter { entry in
            if let project = model.sessionProject, entry.projectId != project { return false }
            switch filter {
            case .all: break
            case .billable: if !entry.billable { return false }
            case .unbilled: if !entry.billable || entry.isBilled { return false }
            case .billed: if !entry.isBilled { return false }
            }
            guard !trimmed.isEmpty else { return true }
            return [entry.title, model.label(entry.projectId)]
                .contains { $0.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    private func grouped(_ entries: [TimeEntry]) -> [(day: String, entries: [TimeEntry])] {
        var order: [String] = []
        var groups: [String: [TimeEntry]] = [:]
        for entry in entries {
            let day = model.workingDay.day(of: entry.startedAt)
            if groups[day] == nil { order.append(day) }
            groups[day, default: []].append(entry)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }
}

/// The filters above the journal: a project, a state, and what they add up to.
private struct FilterBar: View {
    @Bindable var model: AppModel
    @Binding var filter: SessionsView.Filter
    let count: Int
    let total: TimeInterval

    var body: some View {
        // The widest layout that fits: with the count, without it, then the states as a menu.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                project(width: 220)
                states.fixedSize()
                Spacer(minLength: 8)
                summary
            }
            HStack(spacing: 10) {
                project(width: 200)
                states.fixedSize()
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                project(width: nil)
                Picker("State", selection: $filter) {
                    ForEach(Self.states, id: \.value) { Text($0.label).tag($0.value) }
                }
                .labelsHidden().pickerStyle(.menu).fixedSize()
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private static var states: [(value: SessionsView.Filter, label: String)] {
        [
            (.all, String(localized: "All")), (.billable, String(localized: "Billable")),
            (.unbilled, String(localized: "To bill")), (.billed, String(localized: "Billed")),
        ]
    }

    private var states: some View { SegmentedControl(selection: $filter, options: Self.states) }

    private var summary: some View {
        Text("\(count) sessions · \(Display.duration(total))")
            .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            .contentTransition(.numericText())
            .lineLimit(1).fixedSize()
            .animation(Motion.quick, value: count)
    }

    private func project(width: CGFloat?) -> some View {
        HStack(spacing: 4) {
            Combobox(
                options: projectOptions(model),
                selection: $model.sessionProject,
                placeholder: String(localized: "All projects"),
                searchPrompt: String(localized: "Search a project or a client…")
            )
            .frame(width: width)
            .frame(minWidth: 120)
            if model.sessionProject != nil {
                IconButton(symbol: "xmark.circle.fill", label: String(localized: "Clear")) {
                    model.sessionProject = nil
                }
            }
        }
    }
}

/// "Thursday 10 December", a ribbon of the day, and its total.
private struct DayHeader: View {
    let model: AppModel
    let day: String
    let entries: [TimeEntry]
    var body: some View {
        let start = model.workingDay.start(of: day)
        let interval = model.workingDay.interval(containing: start)
        HStack(spacing: 12) {
            Text(verbatim: Display.longDay(start, zone: model.timeZone))
                .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .lineLimit(1).layoutPriority(1)
            if interval.contains(model.now) {
                Badge(text: String(localized: "Today"), tint: Theme.accent)
            }
            DayRibbon(model: model, day: interval, entries: entries, height: 8, showsHours: false)
                .frame(maxWidth: 220)
            Spacer()
            Text(verbatim: Display.duration(model.seconds(entries)))
                .font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.top, 10).padding(.bottom, 4).padding(.horizontal, 4)
    }
}

/// The selected session, editable in place. Changes are saved with Return or ⌘S, and taken back with Escape.
private struct SessionInspector: View {
    let model: AppModel
    let entry: TimeEntry

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    ProjectBadge(model: model, projectId: entry.projectId)
                    Spacer()
                    if entry.isRunning {
                        Badge(text: String(localized: "Running"), tint: Theme.accent)
                    } else if entry.isBilled {
                        Badge(text: String(localized: "Billed"), tint: Theme.positive)
                    }
                }
                if entry.isRunning {
                    LiveClock(entry: entry, font: .system(size: 34, weight: .semibold).monospacedDigit())
                } else {
                    Text(verbatim: Display.duration(entry.seconds(at: model.now)))
                        .font(.system(size: 34, weight: .semibold)).monospacedDigit()
                }
                Text(
                    verbatim:
                        "\(Display.shortDay(entry.startedAt, zone: model.timeZone)) · \(Display.range(entry, zone: model.timeZone))"
                )
                .font(.callout).foregroundStyle(.secondary)
                Divider()
                EntryEditor(model: model, request: EntryEditorRequest(entry: entry), inline: true)
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    if !entry.hourlyRate.isEmpty, let rate = Decimal(string: entry.hourlyRate), !entry.currency.isEmpty
                    {
                        LabeledContent("Rate") {
                            Text(verbatim: "\(Display.money(rate, currency: entry.currency)) / h").monospacedDigit()
                        }
                        LabeledContent("Value") {
                            Text(
                                verbatim: Display.money(
                                    rate * Decimal(entry.seconds(at: model.now)) / 3600, currency: entry.currency)
                            )
                            .monospacedDigit()
                        }
                    }
                    LabeledContent("Updated") {
                        Text(entry.updatedAt.formatted(.relative(presentation: .named)))
                    }
                }
                .font(.callout).foregroundStyle(.secondary)
            }
            .padding(18)
        }
    }
}
