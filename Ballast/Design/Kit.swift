import BallastCore
import SwiftUI

// Pieces shared by the menu-bar panel and the palette, built on Components.swift: the live clock, the day
// ribbon and the session menu.

// MARK: - Live clock

/// The running session's elapsed time, ticking each second. The one place a `TimelineView` runs.
struct LiveClock: View {
    let entry: TimeEntry
    var font: Font = .title2.weight(.semibold)
    var body: some View {
        TimelineView(.periodic(from: entry.startedAt, by: 1)) { context in
            Text(verbatim: Display.duration(entry.seconds(at: context.date), seconds: true))
                .font(font).monospacedDigit()
                .contentTransition(.numericText(countsDown: false))
                .animation(.snappy(duration: 0.25), value: Int(entry.seconds(at: context.date)))
        }
    }
}

// MARK: - Day ribbon

/// A working day (05:00 to 05:00) as one horizontal strip: each session a coloured block, gaps left empty,
/// a mark at now. Hovering a block names it; clicking opens it.
struct DayRibbon: View {
    let model: AppModel
    let day: DateInterval
    let entries: [TimeEntry]
    var height: CGFloat = 28
    var showsHours = true
    @State private var hovered: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: min(6, height / 3), style: .continuous).fill(Control.muted)
                    ForEach(1..<8, id: \.self) { tick in
                        Rectangle().fill(Theme.hairline).frame(width: 1)
                            .offset(x: width * CGFloat(tick) / 8)
                    }
                    ForEach(entries) { entry in
                        let range = span(entry, width: width)
                        let tint = model.project(entry.projectId)?.tint ?? Theme.accent
                        let isHovered = hovered == entry.id
                        let inset = min(8, height * 0.3)
                        RoundedRectangle(cornerRadius: min(4, height / 4), style: .continuous)
                            .fill(tint.opacity(isHovered ? 1 : 0.8))
                            .overlay(alignment: .trailing) {
                                if entry.isRunning {
                                    Rectangle().fill(.white.opacity(0.7)).frame(width: 2)
                                }
                            }
                            .frame(width: max(3, range.width), height: height - (isHovered ? inset / 2 : inset))
                            .offset(x: range.x)
                            .onHover { hovered = $0 ? entry.id : (hovered == entry.id ? nil : hovered) }
                            .onTapGesture { model.edit(entry) }
                            .help(
                                Text(
                                    verbatim:
                                        "\(entry.displayTitle)\n\(model.label(entry.projectId))\n\(Display.range(entry, zone: model.timeZone)) · \(Display.duration(entry.seconds(at: model.now)))"
                                ))
                    }
                    if day.contains(model.now) {
                        let x = width * fraction(model.now)
                        Capsule().fill(Theme.accent).frame(width: 2, height: height + 4).offset(x: x - 1)
                            .allowsHitTesting(false)
                    }
                }
                .animation(Motion.quick, value: hovered)
            }
            .frame(height: height)
            if showsHours {
                HStack(spacing: 0) {
                    ForEach(0..<8, id: \.self) { tick in
                        Text(verbatim: String(format: "%02d", (WorkingDay.startHour + tick * 3) % 24))
                            .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timeline of the day, \(entries.count) sessions")
    }

    private func fraction(_ date: Date) -> CGFloat {
        CGFloat(min(1, max(0, date.timeIntervalSince(day.start) / day.duration)))
    }

    private func span(_ entry: TimeEntry, width: CGFloat) -> (x: CGFloat, width: CGFloat) {
        let start = fraction(entry.startedAt)
        let end = fraction(entry.endedAt ?? model.now)
        return (width * start, width * (end - start))
    }
}

/// The actions on a session, for context menus.
struct SessionMenu: View {
    let model: AppModel
    let entry: TimeEntry
    var body: some View {
        Button(entry.isBilled ? "View…" : "Edit…", systemImage: "pencil") { model.edit(entry) }
        if !entry.isRunning {
            Button("Continue", systemImage: "play") { model.start(projectId: entry.projectId, title: entry.title) }
            Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicate(entry) }
        } else {
            Button("Stop", systemImage: "stop") { model.stop() }
        }
        if !entry.isBilled {
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { model.delete(entry) }
        }
    }
}

// MARK: - Formats

extension Display {
    /// "Thu 10 Dec".
    static func shortDay(_ date: Date, zone: TimeZone) -> String {
        date.formatted(Date.FormatStyle(timeZone: zone).weekday(.abbreviated).day().month(.abbreviated))
    }
}
