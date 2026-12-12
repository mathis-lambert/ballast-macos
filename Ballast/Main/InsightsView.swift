import BallastCore
import Charts
import SwiftUI

/// Where the time went over a week, a month or the last 90 days: totals, hours per day by project (hover a
/// day for its breakdown), the share of each client (hover a slice), and the hours of the week you work.
struct InsightsView: View {
    @Bindable var model: AppModel
    @State private var range = Range.week
    @State private var offset = 0

    enum Range: Hashable { case week, month, quarter }

    var body: some View {
        let period = self.period
        let entries = model.history.filter { period.contains($0.startedAt) }
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: MainSection.insights.title, subtitle: periodTitle(period)) {
                    HStack(spacing: 8) {
                        if range != .quarter {
                            ControlGroup {
                                Button {
                                    offset -= 1
                                } label: {
                                    Label("Previous", systemImage: "chevron.left")
                                }
                                .disabled(!canGoBack)
                                Button {
                                    offset += 1
                                } label: {
                                    Label("Next", systemImage: "chevron.right")
                                }
                                .disabled(offset >= 0)
                            }
                            .fixedSize()
                        }
                        SegmentedControl(
                            selection: $range,
                            options: [
                                (.week, String(localized: "Week")), (.month, String(localized: "Month")),
                                (.quarter, String(localized: "90 days")),
                            ]
                        )
                        .frame(width: 260)
                    }
                }
                KPIRow(model: model, entries: entries, period: period)
                Panel(title: String(localized: "Hours per day"), symbol: "chart.bar") {
                    Text(verbatim: Display.duration(model.seconds(entries))).monospacedDigit()
                } content: {
                    DailyChart(model: model, entries: entries, period: period)
                }
                HStack(alignment: .top, spacing: 16) {
                    Panel(title: String(localized: "By client"), symbol: "chart.pie") {
                        ClientDonut(model: model, entries: entries)
                    }
                    .frame(maxWidth: .infinity)
                    Panel(title: String(localized: "When you work"), symbol: "square.grid.3x3") {
                        RhythmGrid(model: model, entries: entries)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(28)
            .frame(maxWidth: 1180)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(MainSection.insights.title)
        .onChange(of: range) { offset = 0 }
        .animation(Motion.shell, value: offset)
        .animation(Motion.shell, value: range)
    }

    private var period: DateInterval {
        let calendar = model.workingDay.calendar
        let day = model.workingDay
        switch range {
        case .week:
            let anchor = calendar.date(byAdding: .day, value: 7 * offset, to: model.now) ?? model.now
            return day.week(containing: anchor)
        case .month:
            let anchor = calendar.date(byAdding: .month, value: offset, to: model.now) ?? model.now
            let month = calendar.dateInterval(of: .month, for: anchor) ?? day.week(containing: anchor)
            let start = day.interval(containing: month.start.addingTimeInterval(6 * 3600)).start
            let end = day.interval(containing: month.end.addingTimeInterval(6 * 3600)).start
            return DateInterval(start: start, end: end)
        case .quarter:
            let end = day.interval(containing: model.now).end
            let start = calendar.date(byAdding: .day, value: -90, to: end) ?? end
            return DateInterval(start: start, end: end)
        }
    }

    /// The history kept covers 100 days.
    private var canGoBack: Bool { period.start > model.now.addingTimeInterval(-100 * 86_400 + 31 * 86_400) }

    private func periodTitle(_ period: DateInterval) -> String {
        let style = Date.FormatStyle(timeZone: model.timeZone).day().month(.abbreviated)
        let last = period.end.addingTimeInterval(-86_400)
        return "\(period.start.formatted(style)) – \(last.formatted(style.year()))"
    }
}

// MARK: - Numbers

private struct KPIRow: View {
    let model: AppModel
    let entries: [TimeEntry]
    let period: DateInterval

    var body: some View {
        let total = model.seconds(entries)
        let billable = model.seconds(entries.filter(\.billable))
        let days = Set(entries.map { model.workingDay.day(of: $0.startedAt) }).count
        let longest = entries.map { $0.seconds(at: model.now) }.max() ?? 0
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            StatTile(label: String(localized: "Tracked"), value: Display.duration(total), symbol: "clock") {
                Text("\(entries.count) sessions over \(days) days")
            }
            StatTile(
                label: String(localized: "Billable value"), value: value(entries) ?? "—", symbol: "eurosign.circle",
                tint: Theme.positive
            ) {
                Text("\(Display.percent(total > 0 ? billable / total : 0)) of the time is billable")
            }
            StatTile(
                label: String(localized: "Per day worked"),
                value: Display.duration(days > 0 ? total / Double(days) : 0),
                symbol: "gauge.with.dots.needle.50percent")
            StatTile(label: String(localized: "Longest session"), value: Display.duration(longest), symbol: "timer")
        }
    }

    /// Billable sessions at their recorded rate, per currency; nil when none has a rate yet.
    private func value(_ entries: [TimeEntry]) -> String? {
        var totals: [String: Decimal] = [:]
        for entry in entries where entry.billable && !entry.currency.isEmpty {
            guard let rate = Decimal(string: entry.hourlyRate) else { continue }
            totals[entry.currency, default: 0] += rate * Decimal(Int(entry.seconds(at: model.now))) / 3600
        }
        guard !totals.isEmpty else { return nil }
        return totals.sorted { $0.key < $1.key }.map { Display.money($0.value, currency: $0.key) }
            .joined(separator: " + ")
    }
}

// MARK: - Hours per day

private struct DailyChart: View {
    let model: AppModel
    let entries: [TimeEntry]
    let period: DateInterval
    @State private var selected: String?

    var body: some View {
        let bars = self.bars
        let keys = days.map { model.workingDay.day(of: $0) }
        let projects = Array(Set(bars.map(\.projectId))).sorted { model.label($0) < model.label($1) }
        let every = keys.count > 40 ? 14 : keys.count > 8 ? 4 : 1
        VStack(alignment: .leading, spacing: 10) {
            Chart {
                ForEach(bars) { bar in
                    BarMark(x: .value("Day", bar.key), y: .value("Hours", bar.hours), width: .ratio(0.7))
                        .foregroundStyle(by: .value("Project", bar.project))
                        .opacity(selected == nil || selected == bar.key ? 1 : 0.35)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                }
                if let selected {
                    RuleMark(x: .value("Day", selected))
                        .foregroundStyle(Color.primary.opacity(0.001))
                        .annotation(
                            position: .top, spacing: 4,
                            overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                        ) {
                            DayCallout(
                                model: model, day: model.workingDay.start(of: selected),
                                bars: bars.filter { $0.key == selected })
                        }
                }
            }
            .chartXScale(domain: keys)
            .chartForegroundStyleScale(
                domain: projects.map { model.label($0) },
                range: projects.map { model.project($0)?.tint ?? .secondary }
            )
            .chartLegend(position: .bottom, alignment: .leading, spacing: 12)
            .chartXSelection(value: $selected)
            .chartYAxis {
                AxisMarks(position: .trailing) { value in
                    AxisGridLine().foregroundStyle(Theme.hairline)
                    AxisValueLabel {
                        if let hours = value.as(Double.self) { Text(verbatim: "\(Int(hours)) h") }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: keys.enumerated().filter { $0.offset % every == 0 }.map(\.element)) { value in
                    AxisValueLabel(centered: true) {
                        if let key = value.as(String.self) { Text(verbatim: label(key)) }
                    }
                }
            }
            .frame(height: 260)
            .animation(Motion.quick, value: selected)
            if bars.isEmpty {
                Text("No sessions in this period.").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    /// The working days of the period, oldest first.
    private var days: [Date] {
        var result: [Date] = []
        var day = model.workingDay.interval(containing: period.start)
        while day.start < period.end && result.count < 120 {
            result.append(day.start)
            day = model.workingDay.interval(containing: day.end.addingTimeInterval(60))
        }
        return result
    }

    /// "Mon 7" over a week, "7 Dec" over longer periods.
    private func label(_ key: String) -> String {
        let date = model.workingDay.start(of: key)
        let style = Date.FormatStyle(timeZone: model.timeZone)
        return period.duration > 8 * 86_400
            ? date.formatted(style.day().month(.abbreviated)) : date.formatted(style.weekday(.abbreviated).day())
    }

    private var bars: [DailyBar] {
        var totals: [String: [UUID: TimeInterval]] = [:]
        for entry in entries {
            totals[model.workingDay.day(of: entry.startedAt), default: [:]][entry.projectId, default: 0] +=
                entry.seconds(at: model.now)
        }
        return totals.flatMap { key, projects in
            projects.map {
                DailyBar(key: key, project: model.label($0.key), projectId: $0.key, hours: $0.value / 3600)
            }
        }
        .sorted { ($0.key, $0.project) < ($1.key, $1.project) }
    }
}

private struct DailyBar: Identifiable {
    let key: String
    let project: String
    let projectId: UUID
    let hours: Double
    var id: String { "\(key)-\(projectId)" }
}

/// The hovered day's projects and total, floating over the chart.
private struct DayCallout: View {
    let model: AppModel
    let day: Date
    let bars: [DailyBar]

    var body: some View {
        let total = bars.reduce(0) { $0 + $1.hours }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: Display.shortDay(day, zone: model.timeZone)).font(.caption.weight(.semibold))
                Spacer(minLength: 12)
                Text(verbatim: Display.duration(total * 3600)).font(.caption.weight(.semibold)).monospacedDigit()
            }
            if bars.isEmpty {
                Text("Nothing tracked").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(bars.sorted { $0.hours > $1.hours }) { bar in
                HStack(spacing: 6) {
                    ProjectMark(tint: model.project(bar.projectId)?.tint ?? .secondary, size: 6)
                    Text(verbatim: bar.project).font(.caption).lineLimit(1)
                    Spacer(minLength: 12)
                    Text(verbatim: Display.duration(bar.hours * 3600)).font(.caption).monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .frame(width: 220)
        .background(Control.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Control.border))
        .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
    }
}

// MARK: - By client

private struct ClientDonut: View {
    let model: AppModel
    let entries: [TimeEntry]
    @State private var angle: Double?

    private struct Slice: Identifiable {
        let clientId: UUID
        let name: String
        let seconds: TimeInterval
        let tint: Color
        var id: UUID { clientId }
    }

    var body: some View {
        let slices = self.slices
        let total = slices.reduce(0) { $0 + $1.seconds }
        let picked = pick(slices)
        HStack(spacing: 20) {
            ZStack {
                Chart(slices) { slice in
                    SectorMark(
                        angle: .value("Hours", slice.seconds),
                        innerRadius: .ratio(0.64),
                        outerRadius: .ratio(picked?.id == slice.id ? 1 : 0.94),
                        angularInset: 1.5
                    )
                    .cornerRadius(4)
                    .foregroundStyle(slice.tint)
                    .opacity(picked == nil || picked?.id == slice.id ? 1 : 0.4)
                }
                .chartAngleSelection(value: $angle)
                .chartLegend(.hidden)
                VStack(spacing: 1) {
                    Text(verbatim: Display.duration(picked?.seconds ?? total))
                        .font(.title3.weight(.semibold)).monospacedDigit()
                        .contentTransition(.numericText())
                    Text(verbatim: picked?.name ?? String(localized: "All clients"))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: 100)
                .allowsHitTesting(false)
            }
            .frame(width: 180, height: 180)
            .animation(Motion.shell, value: picked?.id)
            VStack(alignment: .leading, spacing: 8) {
                if slices.isEmpty {
                    Text("No sessions in this period.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(slices) { slice in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(slice.tint).frame(width: 8, height: 8)
                        Text(slice.name).font(.callout).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(verbatim: Display.percent(total > 0 ? slice.seconds / total : 0))
                            .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .fontWeight(picked?.id == slice.id ? .semibold : .regular)
                }
            }
        }
    }

    /// The slice under the pointer, from the cumulative angle the chart reports.
    private func pick(_ slices: [Slice]) -> Slice? {
        guard let angle else { return nil }
        var running = 0.0
        for slice in slices {
            running += slice.seconds
            if angle <= running { return slice }
        }
        return nil
    }

    private var slices: [Slice] {
        let palette = ["blue", "coral", "teal", "purple", "gold", "green", "pink", "indigo", "orange", "cyan"]
        var totals: [UUID: TimeInterval] = [:]
        for entry in entries {
            guard let client = model.client(ofProject: entry.projectId) else { continue }
            totals[client.id, default: 0] += entry.seconds(at: model.now)
        }
        return totals.sorted { $0.value > $1.value }.enumerated().map { index, item in
            // A client takes the colour of its most tracked project, else one of Ballast's twelve.
            let top = entries.filter { model.client(ofProject: $0.projectId)?.id == item.key }
                .reduce(into: [UUID: TimeInterval]()) { $0[$1.projectId, default: 0] += $1.seconds(at: model.now) }
                .max { $0.value < $1.value }?.key
            let tint = top.flatMap { model.project($0)?.tint } ?? ProjectTint.color(palette[index % palette.count])
            return Slice(
                clientId: item.key, name: model.client(item.key)?.name ?? "", seconds: item.value, tint: tint)
        }
    }
}

// MARK: - Rhythm

/// Weekdays by hours of the working day: the darker a cell, the more time tracked in that hour.
private struct RhythmGrid: View {
    let model: AppModel
    let entries: [TimeEntry]
    @State private var hovered: Cell?

    private struct Cell: Hashable {
        let weekday: Int
        let hour: Int
    }

    var body: some View {
        let grid = minutes
        let peak = max(1, grid.values.max() ?? 1)
        let days = model.workingDay.days(ofWeekContaining: model.now)
        VStack(alignment: .leading, spacing: 3) {
            ForEach(0..<7, id: \.self) { weekday in
                HStack(spacing: 3) {
                    Text(verbatim: Display.weekday(days[weekday], zone: model.timeZone))
                        .font(.caption2).foregroundStyle(.secondary).frame(width: 14, alignment: .leading)
                    ForEach(0..<24, id: \.self) { hour in
                        let cell = Cell(weekday: weekday, hour: hour)
                        let value = grid[cell] ?? 0
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(value > 0 ? Theme.accent.opacity(0.15 + 0.85 * value / peak) : Control.muted)
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                if hovered == cell {
                                    RoundedRectangle(cornerRadius: 2.5).strokeBorder(Color.primary.opacity(0.6))
                                }
                            }
                            .onHover { hovered = $0 ? cell : (hovered == cell ? nil : hovered) }
                    }
                }
            }
            HStack(spacing: 3) {
                Color.clear.frame(width: 14, height: 1)
                ForEach(0..<8, id: \.self) { tick in
                    Text(verbatim: String(format: "%02d", (WorkingDay.startHour + tick * 3) % 24))
                        .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text(caption(grid))
                .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                .contentTransition(.opacity)
        }
        .animation(Motion.quick, value: hovered)
    }

    private func caption(_ grid: [Cell: Double]) -> String {
        guard let hovered else { return String(localized: "Hover a cell to see its time.") }
        let days = model.workingDay.days(ofWeekContaining: model.now)
        let weekday = days[hovered.weekday].formatted(Date.FormatStyle(timeZone: model.timeZone).weekday(.wide))
        let hour = (WorkingDay.startHour + hovered.hour) % 24
        let minutes = Int(grid[hovered] ?? 0)
        return String(localized: "\(weekday), \(String(format: "%02d:00", hour)): \(minutes) min in this period")
    }

    /// Minutes per weekday (Monday first) and hour of the working day.
    private var minutes: [Cell: Double] {
        let calendar = model.workingDay.calendar
        var result: [Cell: Double] = [:]
        for entry in entries {
            var cursor = entry.startedAt
            let end = entry.endedAt ?? model.now
            while cursor < end {
                let dayStart = model.workingDay.interval(containing: cursor).start
                let hour = Int(cursor.timeIntervalSince(dayStart) / 3600)
                let next = min(end, dayStart.addingTimeInterval(Double(hour + 1) * 3600))
                let weekday = (calendar.component(.weekday, from: dayStart) + 5) % 7
                result[Cell(weekday: weekday, hour: min(23, hour)), default: 0] += next.timeIntervalSince(cursor) / 60
                cursor = next
            }
        }
        return result
    }
}
