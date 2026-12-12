import BallastCore
import SwiftUI

/// Prefilled values for the session editor: an existing session, or times drawn in the calendar.
struct EntryEditorRequest: Identifiable {
    let id = UUID()
    var entry: TimeEntry?
    var projectId: UUID?
    var start: Date?
    var end: Date?
}

/// The session being dragged and where it would land, owned by the grid.
private struct CalendarDrag {
    let entry: TimeEntry
    var move: CalendarMove
}

/// Timeit's week calendar, on Ballast's working day: each column runs from 05:00 to 05:00, so a late evening
/// stays in the day it belongs to.
struct CalendarView: View {
    @Bindable var model: AppModel
    @State private var drag: CalendarDrag?
    @State private var editor: EntryEditorRequest?
    private let hourHeight: CGFloat = 52

    var body: some View {
        let days = model.calendarDays
        let entries = model.calendarEntries
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: 58)
                ForEach(days, id: \.start) { day in
                    dayHeader(day, entries: entries.filter { day.contains($0.startedAt) })
                }
            }
            .padding(.trailing, 12).padding(.vertical, 10)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            ForEach(0..<24, id: \.self) { hour in
                                Text(verbatim: String(format: "%02d:00", (WorkingDay.startHour + hour) % 24))
                                    .font(.caption2).monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 50, height: hourHeight, alignment: .topTrailing)
                                    .padding(.trailing, 8).offset(y: -6)
                                    .id(hour)
                            }
                        }
                        ForEach(days, id: \.start) { day in
                            DayColumn(
                                model: model, day: day, hourHeight: hourHeight,
                                entries: entries.filter { day.contains($0.startedAt) },
                                drag: $drag, editor: $editor)
                        }
                    }
                    .padding(.top, 10).padding(.trailing, 12)
                }
                // 08:00, three hours into the working day.
                .onAppear { proxy.scrollTo(3, anchor: .top) }
            }
        }
        .navigationTitle(weekTitle)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ControlGroup {
                    Button {
                        model.showCalendarWeek(-1)
                    } label: {
                        Label("Previous week", systemImage: "chevron.left")
                    }
                    Button("Today") { model.showCalendarWeek(0) }
                    Button {
                        model.showCalendarWeek(1)
                    } label: {
                        Label("Next week", systemImage: "chevron.right")
                    }
                }
                .fixedSize()
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    editor = EntryEditorRequest()
                } label: {
                    Label("Add a session", systemImage: "plus")
                }
                .disabled(model.activeProjects.isEmpty)
            }
        }
        .sheet(item: $editor) { request in
            EntryEditor(model: model, request: request).tint(Theme.accent)
        }
        .task {
            // The "now" line and the running session move once a minute while the window is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                model.tick()
            }
        }
        .onAppear { model.reload() }
    }

    private var weekTitle: String {
        let week = model.calendarWeek
        let style = Date.FormatStyle(timeZone: model.timeZone).day().month(.abbreviated)
        let last = week.end.addingTimeInterval(-86_400)
        return "\(week.start.formatted(style)) – \(last.formatted(style.year()))"
    }

    private func dayHeader(_ day: DateInterval, entries: [TimeEntry]) -> some View {
        let today = day.contains(model.now)
        let seconds = model.seconds(entries)
        return VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text(day.start.formatted(Date.FormatStyle(timeZone: model.timeZone).weekday(.abbreviated)))
                    .font(.callout)
                    .foregroundStyle(today ? Theme.accent : .secondary)
                Text(day.start.formatted(Date.FormatStyle(timeZone: model.timeZone).day()))
                    .font(.title3.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(today ? .white : .primary)
                    .frame(minWidth: 24, minHeight: 24)
                    .background {
                        if today { Circle().fill(Theme.accent) }
                    }
            }
            Text(verbatim: seconds > 0 ? Display.duration(seconds) : " ")
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct DayColumn: View {
    let model: AppModel
    let day: DateInterval
    let hourHeight: CGFloat
    /// Sessions started in this working day.
    let entries: [TimeEntry]
    @Binding var drag: CalendarDrag?
    @Binding var editor: EntryEditorRequest?
    /// Minutes since the day started covered by a drag on empty space, while it is drawn.
    @State private var drawing: ClosedRange<Int>?

    var body: some View {
        let now = model.now
        let preview = drag.map { $0.move.applied(to: $0.entry, calendar: model.workingDay.calendar) }
        let today = day.contains(now)
        let weekend = model.workingDay.calendar.isDateInWeekend(day.start)
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                Rectangle().fill(
                    today ? Theme.accent.opacity(0.03) : weekend ? Color.primary.opacity(0.02) : .clear)
                ForEach(0..<24, id: \.self) { hour in
                    Rectangle().fill(Theme.hairline).frame(height: 0.5).offset(y: CGFloat(hour) * hourHeight)
                }
                Rectangle().fill(Theme.hairline).frame(width: 0.5)
                // Empty space: drag to draw a session, or double-click to add one at that time.
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(count: 2, coordinateSpace: .local) { point in
                        let minute = min(
                            CalendarLayout.minutesPerDay - 15,
                            CalendarLayout.quarterHour(atY: point.y, hourHeight: hourHeight))
                        let start = date(atMinute: minute)
                        guard start < .now else { return }
                        editor = EntryEditorRequest(start: start)
                    }
                    .gesture(
                        DragGesture(minimumDistance: 4, coordinateSpace: .local)
                            .onChanged { value in
                                let range = CalendarLayout.drawnRange(
                                    fromY: value.startLocation.y, toY: value.location.y, hourHeight: hourHeight)
                                if range != drawing { drawing = range }
                            }
                            .onEnded { _ in
                                if let drawing { addSession(covering: drawing) }
                                drawing = nil
                            }
                    )
                ForEach(CalendarLayout.slots(for: entries, now: now)) { slot in
                    if let entry = entries.first(where: { $0.id == slot.id }) {
                        let top = offset(entry.startedAt)
                        let bottom = offset(entry.endedAt ?? now)
                        let width = max(20, (geometry.size.width - 8) / CGFloat(slot.columns))
                        let height = max(26, bottom - top - 3)
                        CalendarEntry(
                            model: model, entry: entry, hourHeight: hourHeight, dayWidth: geometry.size.width,
                            drag: $drag, editor: $editor
                        )
                        .frame(width: width - 3, height: height)
                        .position(x: 5 + CGFloat(slot.column) * width + (width - 3) / 2, y: top + height / 2)
                    }
                }
                // The landing spot is drawn in the column it lands in, so no column needs to sit above another.
                if let preview, let end = preview.endedAt, day.contains(preview.startedAt) {
                    let top = offset(preview.startedAt)
                    let height = max(26, offset(end) - top - 3)
                    DropPreview(label: Display.range(preview, zone: model.timeZone), tint: tint(preview.projectId))
                        .frame(width: geometry.size.width - 8, height: height)
                        .position(x: geometry.size.width / 2, y: top + height / 2)
                        .allowsHitTesting(false)
                }
                if let drawing {
                    let start = date(atMinute: drawing.lowerBound)
                    let end = date(atMinute: drawing.upperBound)
                    let top = CGFloat(drawing.lowerBound) / 60 * hourHeight
                    let height = max(20, CGFloat(drawing.count - 1) / 60 * hourHeight - 3)
                    DropPreview(
                        label:
                            "\(Display.time(start, zone: model.timeZone)) – \(Display.time(end, zone: model.timeZone))",
                        tint: Theme.accent
                    )
                    .frame(width: geometry.size.width - 8, height: height)
                    .position(x: geometry.size.width / 2, y: top + height / 2)
                    .allowsHitTesting(false)
                }
                if today {
                    HStack(spacing: 0) {
                        Circle().fill(Theme.accent).frame(width: 7, height: 7).offset(x: -3.5)
                        Rectangle().fill(Theme.accent).frame(height: 1)
                    }
                    .offset(y: offset(now) - 3.5).allowsHitTesting(false)
                }
            }
            .frame(height: 24 * hourHeight)
            .clipped()
        }
        .frame(height: 24 * hourHeight)
    }

    private func tint(_ projectId: UUID) -> Color { model.project(projectId)?.tint ?? Theme.accent }

    /// Elapsed time from the start of the working day, so a DST night only stretches or shortens the column's end.
    private func offset(_ date: Date) -> CGFloat {
        let hours = min(24, max(0, date.timeIntervalSince(day.start) / 3600))
        return CGFloat(hours) * hourHeight
    }
    private func date(atMinute minute: Int) -> Date { day.start.addingTimeInterval(Double(minute) * 60) }

    /// Opens the session editor on the drawn times. Sessions cannot reach into the future, so the end stops at now.
    private func addSession(covering minutes: ClosedRange<Int>) {
        let start = date(atMinute: minutes.lowerBound)
        guard start < .now else { return }
        editor = EntryEditorRequest(start: start, end: min(date(atMinute: minutes.upperBound), .now))
    }
}

/// Where a session will be: the landing spot of a moved session, or one being drawn.
private struct DropPreview: View {
    let label: String
    let tint: Color
    var body: some View {
        Text(verbatim: label)
            .font(.caption.weight(.semibold)).monospacedDigit()
            .padding(.horizontal, 7).padding(.vertical, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(tint, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            )
    }
}

private struct CalendarEntry: View {
    let model: AppModel
    let entry: TimeEntry
    let hourHeight: CGFloat
    let dayWidth: CGFloat
    @Binding var drag: CalendarDrag?
    @Binding var editor: EntryEditorRequest?
    @State private var hovered = false

    /// Finished sessions that no invoice holds can be moved or resized; the running one keeps its live end.
    private var movable: Bool { !entry.isRunning && !entry.isBilled }

    var body: some View {
        let project = model.project(entry.projectId)
        let tint = project?.tint ?? Theme.accent
        let dragging = drag?.entry.id == entry.id
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(verbatim: entry.title.isEmpty ? project?.name ?? "" : entry.title)
                        .font(.callout.weight(.semibold))
                        .lineLimit(geometry.size.height > 66 ? 3 : 1)
                    Spacer(minLength: 0)
                    if entry.isBilled {
                        Image(systemName: "lock.fill").imageScale(.small).foregroundStyle(.secondary)
                    }
                }
                if geometry.size.height > 44 {
                    Text(verbatim: model.label(entry.projectId)).font(.caption).lineLimit(1).foregroundStyle(
                        .secondary)
                }
                if geometry.size.height > 68 {
                    Group {
                        if entry.isRunning {
                            Text("Running")
                        } else {
                            Text(verbatim: Display.duration(entry.seconds(at: model.now)))
                        }
                    }
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.leading, 3)
            .background(tint.opacity(hovered ? 0.24 : 0.15), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1.5).fill(tint.opacity(entry.isRunning || hovered ? 1 : 0.7))
                    .frame(width: 3).padding(.vertical, 3).padding(.leading, 2)
            }
            .scaleEffect(hovered && movable ? 1.015 : 1)
            .shadow(color: .black.opacity(hovered ? 0.10 : 0), radius: 6, y: 2)
            .animation(Motion.quick, value: hovered)
            .opacity(dragging ? 0.4 : 1)
            .overlay(alignment: .bottom) {
                if movable {
                    Color.clear.frame(height: 8).contentShape(Rectangle())
                        .pointerStyle(.frameResize(position: .bottom))
                        .highPriorityGesture(dragGesture(resizing: true, minimumDistance: 3))
                }
            }
            .gesture(dragGesture(resizing: false, minimumDistance: 5))
            .onTapGesture { editor = EntryEditorRequest(entry: entry) }
            .onHover { hovered = $0 }
            .contextMenu {
                Button("Edit…", systemImage: "pencil") { editor = EntryEditorRequest(entry: entry) }
                if !entry.isRunning {
                    Button("Continue", systemImage: "play") {
                        model.start(projectId: entry.projectId, title: entry.title)
                    }
                }
                if !entry.isBilled {
                    Divider()
                    Button("Delete", systemImage: "trash", role: .destructive) { model.delete(entry) }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                "\(entry.displayTitle), \(model.label(entry.projectId)), \(Display.duration(entry.seconds(at: model.now)))"
            )
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { editor = EntryEditorRequest(entry: entry) }
            .help(
                entry.isBilled
                    ? String(
                        localized:
                            "\(entry.displayTitle)\n\(Display.range(entry, zone: model.timeZone))\nBilled: read-only")
                    : String(
                        localized: "\(entry.displayTitle)\n\(Display.range(entry, zone: model.timeZone))\nClick to edit"
                    )
            )
        }
    }

    private func dragGesture(resizing: Bool, minimumDistance: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: minimumDistance)
            .onChanged { value in
                guard movable else { return }
                let move = CalendarMove(
                    dx: value.translation.width, dy: value.translation.height, hourHeight: hourHeight,
                    dayWidth: dayWidth, resizing: resizing)
                if drag?.move != move { drag = CalendarDrag(entry: entry, move: move) }
            }
            .onEnded { _ in
                if let drag, drag.entry.id == entry.id { model.move(entry, drag.move) }
                drag = nil
            }
    }
}
