import BallastCore
import SwiftUI

// Pieces shared by the menu-bar panel and the palette, built on Components.swift: the live clock and the session
// menu.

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
    /// "Fri 17:00–19:00".
    static func span(_ start: Date, _ end: Date, zone: TimeZone) -> String {
        "\(dayAndTime(start, zone: zone))–\(time(end, zone: zone))"
    }
    /// "Thu 10 Dec".
    static func shortDay(_ date: Date, zone: TimeZone) -> String {
        date.formatted(Date.FormatStyle(timeZone: zone).weekday(.abbreviated).day().month(.abbreviated))
    }
}
