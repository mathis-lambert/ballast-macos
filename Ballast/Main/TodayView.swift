import BallastCore
import SwiftUI

/// Today: the timer, the day as a ribbon, four numbers, the day's sessions, and where the week's time went.
struct TodayView: View {
    @Bindable var model: AppModel

    var body: some View {
        let day = model.workingDay.interval(containing: model.now)
        let today = model.today
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(
                    title: Display.longDay(model.now, zone: model.timeZone),
                    subtitle: today.isEmpty
                        ? String(localized: "Nothing tracked yet today.")
                        : String(
                            localized: "\(Display.duration(model.seconds(today))) tracked over \(today.count) sessions")
                ) {
                    Button {
                        model.editor = EntryEditorRequest()
                    } label: {
                        Label("New session", systemImage: "plus")
                    }
                    .buttonStyle(.outline)
                    .disabled(model.activeProjects.isEmpty)
                    .help("Add a finished session (⌘N)")
                }

                HeroTimer(model: model, style: .page)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Your day").font(.headline)
                        Spacer()
                        Text(verbatim: "05:00 → 05:00").font(.caption).foregroundStyle(.tertiary)
                    }
                    DayRibbon(model: model, day: day, entries: today, height: 34)
                }
                .card(padding: 16)

                StatRow(model: model)

                HStack(alignment: .top, spacing: 16) {
                    Panel(title: String(localized: "Today’s sessions"), symbol: "clock") {
                        Text(verbatim: Display.duration(model.seconds(today))).monospacedDigit()
                    } content: {
                        if today.isEmpty {
                            EmptyState(
                                symbol: "sparkles", title: String(localized: "A blank page"),
                                message: String(
                                    localized: "Start the timer above, or press ⌘K and type “1h30 review Acme”."))
                        } else {
                            VStack(spacing: 2) {
                                ForEach(today.reversed()) { entry in
                                    SessionRow(model: model, entry: entry)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)

                    VStack(spacing: 16) {
                        BudgetPanel(model: model)
                        WeekProjectsPanel(model: model)
                    }
                    .frame(width: 300)
                }
            }
            .padding(28)
            .frame(maxWidth: 1080)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(MainSection.today.title)
    }
}

// MARK: - Hero timer

/// The timer, large. Running: the project, the title (click to rename), the elapsed time, Stop and Switch.
/// Idle: what you are on, the project, Start, and the last projects one click away.
struct HeroTimer: View {
    enum Style { case page, panel }
    @Bindable var model: AppModel
    let style: Style

    var body: some View {
        Group {
            if let entry = model.running { running(entry) } else { idle }
        }
        .shellAnimation(value: model.running?.id)
    }

    private var idle: some View {
        VStack(alignment: .leading, spacing: style == .page ? 14 : 10) {
            HStack(spacing: 10) {
                Image(systemName: "play.circle.fill")
                    .font(style == .page ? .title : .title2)
                    .foregroundStyle(Theme.accent)
                    .symbolRenderingMode(.hierarchical)
                TextField("What are you working on?", text: $model.timerTitle)
                    .textFieldStyle(.plain)
                    .font(style == .page ? .title3 : .body)
                    .onSubmit(model.toggleTimer)
                    .accessibilityLabel("Description")
            }
            HStack(spacing: 8) {
                ProjectPicker(
                    model: model,
                    selection: Binding(get: { model.nextTimerProject }, set: { model.timerProject = $0 }))
                Button(action: model.toggleTimer) {
                    HStack(spacing: 6) {
                        Text("Start")
                        if style == .page { KeyCap("⌘T", onInk: true) }
                    }
                }
                .buttonStyle(.primary)
                .disabled(model.nextTimerProject == nil)
                .help("Start the timer (\(ShortcutText.toggleTimer))")
            }
            if !model.recentProjects.isEmpty {
                ResumeStrip(model: model, limit: style == .page ? 4 : 3)
            }
        }
        .padding(style == .page ? 18 : 12)
        .background(Control.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Control.border)
        )
        .shadow(color: .black.opacity(0.04), radius: 2, y: 1)
    }

    private func running(_ entry: TimeEntry) -> some View {
        let tint = model.project(entry.projectId)?.tint ?? Theme.accent
        return VStack(alignment: .leading, spacing: style == .page ? 16 : 10) {
            HStack(alignment: .center, spacing: 12) {
                ProjectBadge(model: model, projectId: entry.projectId)
                Spacer(minLength: 8)
                Text("since \(Display.time(entry.startedAt, zone: model.timeZone))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                InlineTitle(entry: entry, model: model, font: style == .page ? .title3.weight(.semibold) : .headline)
                Spacer(minLength: 8)
                LiveClock(
                    entry: entry,
                    font: style == .page
                        ? .system(size: 40, weight: .semibold).monospacedDigit() : .title2.weight(.semibold))
            }
            HStack(spacing: 8) {
                Button(action: { model.stop() }) {
                    HStack(spacing: 6) {
                        Image(systemName: "stop.fill").imageScale(.small)
                        Text("Stop")
                        if style == .page { KeyCap("⌘.", onInk: true) }
                    }
                    .frame(maxWidth: style == .panel ? .infinity : nil)
                }
                .buttonStyle(.primary)
                .help("Stop the timer (\(ShortcutText.toggleTimer))")
                SwitchMenu(model: model)
                    .frame(maxWidth: style == .page ? 260 : .infinity)
                if style == .page { Spacer() }
            }
        }
        .padding(style == .page ? 18 : 12)
        .liveLens(tint, radius: Theme.cardRadius)
    }
}

/// The project as a coloured pill: "● Acme · Website".
struct ProjectBadge: View {
    let model: AppModel
    let projectId: UUID
    var body: some View {
        let tint = model.project(projectId)?.tint ?? Theme.accent
        HStack(spacing: 6) {
            ProjectMark(tint: tint, size: 7)
            Text(model.label(projectId)).font(.callout.weight(.medium)).lineLimit(1)
        }
        .padding(.horizontal, 9).frame(height: 24)
        .background(tint.opacity(0.14), in: Capsule())
    }
}

/// The last projects tracked as chips: one click resumes the project with its last description.
struct ResumeStrip: View {
    let model: AppModel
    var limit = 4
    var body: some View {
        ViewThatFits(in: .horizontal) {
            chips(limit)
            chips(max(1, limit - 1))
            chips(1)
        }
    }

    private func chips(_ count: Int) -> some View {
        HStack(spacing: 6) {
            Text("Resume").font(.caption).foregroundStyle(.tertiary)
            ForEach(model.recentProjects.prefix(count), id: \.projectId) { item in
                ResumeChip(model: model, projectId: item.projectId, title: item.title)
            }
        }
    }
}

private struct ResumeChip: View {
    let model: AppModel
    let projectId: UUID
    let title: String
    @State private var hovered = false
    var body: some View {
        let project = model.project(projectId)
        let tint = project?.tint ?? Theme.accent
        Button {
            model.start(projectId: projectId, title: title)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: hovered ? "play.fill" : "circle.fill")
                    .font(.system(size: hovered ? 8 : 6))
                    .foregroundStyle(tint)
                    .frame(width: 9)
                Text(title.isEmpty ? project?.name ?? "" : title).lineLimit(1)
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8).frame(height: 22)
            .background(hovered ? tint.opacity(0.16) : Control.muted, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(Motion.quick, value: hovered)
        .help("Start \(model.label(projectId))\(title.isEmpty ? "" : " · \(title)")")
    }
}

/// The running session's title, editable in place: click, type, Return.
struct InlineTitle: View {
    let entry: TimeEntry
    let model: AppModel
    var font: Font = .headline
    @State private var text = ""
    @State private var editing = false
    @FocusState private var focused: Bool

    var body: some View {
        if editing {
            TextField("Description", text: $text)
                .textFieldStyle(.plain).font(font)
                .focused($focused)
                .onAppear { focused = true }
                .onSubmit {
                    model.rename(entry, text)
                    editing = false
                }
                .onExitCommand { editing = false }
        } else {
            Button {
                text = entry.title
                editing = true
            } label: {
                HStack(spacing: 6) {
                    Text(entry.title.isEmpty ? String(localized: "Add a description") : entry.title)
                        .font(font).lineLimit(2)
                        .foregroundStyle(entry.title.isEmpty ? .secondary : .primary)
                    Image(systemName: "pencil").imageScale(.small).foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
            .help("Rename")
        }
    }
}

/// Switch: stop the running session and start another project at the same instant.
struct SwitchMenu: View {
    let model: AppModel
    @State private var target: UUID?
    var body: some View {
        Combobox(
            options: projectOptions(model), selection: $target, placeholder: String(localized: "Switch to…"),
            searchPrompt: String(localized: "Search a project or a client…")
        )
        .onChange(of: target) { _, id in
            if let id {
                model.switchTo(id)
                target = nil
            }
        }
        .accessibilityLabel("Switch project")
    }
}

// MARK: - Numbers

private struct StatRow: View {
    let model: AppModel
    var body: some View {
        let days = model.weekDays
        let week = days.reduce(0) { $0 + $1.seconds }
        let weekEntries = model.week
        let billable = weekEntries.filter(\.billable).reduce(0) { $0 + $1.seconds(at: model.now) }
        let share = week > 0 ? billable / week : 0
        let worked = days.filter { $0.seconds > 0 }.count
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            StatTile(
                label: String(localized: "Today"), value: Display.duration(model.seconds(model.today)),
                symbol: "sun.max"
            ) {
                Text(model.running == nil ? String(localized: "Timer stopped") : String(localized: "Timer running"))
            }
            StatTile(label: String(localized: "This week"), value: Display.duration(week), symbol: "calendar") {
                WeekBars(model: model, days: days)
            }
            StatTile(
                label: String(localized: "Billable"), value: Display.percent(share), symbol: "eurosign.circle",
                tint: Theme.positive
            ) {
                ShareBar(value: share, tint: Theme.positive, width: 120)
            }
            StatTile(
                label: String(localized: "Daily average"),
                value: Display.duration(worked > 0 ? week / Double(worked) : 0),
                symbol: "gauge.with.dots.needle.50percent"
            ) {
                Text("over \(worked) days worked")
            }
        }
    }
}

/// Seven small bars, today in the accent.
struct WeekBars: View {
    let model: AppModel
    let days: [(day: Date, seconds: TimeInterval)]
    var height: CGFloat = 18
    var body: some View {
        let peak = max(days.map(\.seconds).max() ?? 0, 4 * 3600)
        let today = model.workingDay.day(of: model.now)
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(days, id: \.day) { day in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(model.workingDay.day(of: day.day) == today ? Theme.accent : Color.primary.opacity(0.18))
                    .frame(width: 8, height: max(2, height * day.seconds / peak))
                    .help("\(Display.weekday(day.day, zone: model.timeZone)) · \(Display.duration(day.seconds))")
            }
        }
        .frame(height: height, alignment: .bottom)
    }
}

// MARK: - Side panels

/// The running (or last) contract: a ring of hours used, and the days left.
struct BudgetPanel: View {
    let model: AppModel
    var body: some View {
        if let (budget, used) = model.currentBudget {
            let volume = NSDecimalNumber(decimal: Decimal(string: budget.volumeHours) ?? 0).doubleValue * 3600
            let share = volume > 0 ? used / volume : 0
            let tint = share > 1 ? Theme.danger : share >= 0.8 ? Theme.warning : Theme.accent
            Panel(title: model.client(budget.clientId)?.name ?? String(localized: "Budget"), symbol: "chart.pie") {
                HStack(spacing: 16) {
                    ZStack {
                        Circle().stroke(Control.muted, lineWidth: 8)
                        Circle().trim(from: 0, to: min(1, share))
                            .stroke(tint, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text(verbatim: Display.percent(share)).font(.callout.weight(.semibold)).monospacedDigit()
                    }
                    .frame(width: 70, height: 70)
                    .animation(Motion.shell, value: share)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: "\(Display.hours(used)) / \(Display.hours(volume))")
                            .font(.headline).monospacedDigit()
                        Text("\(model.workingDay.daysLeft(until: budget.to, from: model.now)) days left in this period")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// This week per project, as share bars.
private struct WeekProjectsPanel: View {
    let model: AppModel
    var body: some View {
        let rows = model.seconds(byProject: model.week)
        let total = rows.reduce(0) { $0 + $1.seconds }
        Panel(title: String(localized: "This week"), symbol: "square.stack.3d.up") {
            Button("See all") { model.show(.insights) }.buttonStyle(.plain).foregroundStyle(.secondary)
        } content: {
            if rows.isEmpty {
                Text("No sessions this week.").font(.callout).foregroundStyle(.secondary)
            }
            VStack(spacing: 10) {
                ForEach(rows.prefix(5), id: \.projectId) { row in
                    let project = model.project(row.projectId)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            ProjectMark(tint: project?.tint ?? .secondary, size: 7)
                            Text(project?.name ?? "").font(.callout).lineLimit(1)
                            Spacer()
                            Text(verbatim: Display.duration(row.seconds)).font(.callout).monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        GeometryReader { geometry in
                            Capsule().fill(Control.muted)
                                .overlay(alignment: .leading) {
                                    Capsule().fill(project?.tint ?? .secondary)
                                        .frame(width: geometry.size.width * (total > 0 ? row.seconds / total : 0))
                                }
                        }
                        .frame(height: 4)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.showSessions(of: row.projectId) }
                }
            }
            if !model.unbilled.isEmpty {
                Divider()
                ForEach(model.unbilled.prefix(3), id: \.clientId) { row in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("To bill · \(model.client(row.clientId)?.name ?? "")").font(.callout)
                            Text(verbatim: Display.hours(row.seconds)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(
                            verbatim: row.value.sorted { $0.key < $1.key }
                                .map { Display.money($0.value, currency: $0.key) }
                                .joined(separator: " + ") + (row.complete ? "" : " +")
                        )
                        .font(.callout.weight(.semibold)).monospacedDigit()
                    }
                }
            }
        }
    }
}
