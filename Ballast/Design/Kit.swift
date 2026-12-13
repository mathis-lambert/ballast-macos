import BallastCore
import SwiftUI

// Pieces shared by the menu-bar panel and the palette, built on Components.swift.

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
