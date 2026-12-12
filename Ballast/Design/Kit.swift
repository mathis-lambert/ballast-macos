import BallastCore
import SwiftUI

// The main window's pieces, built on Components.swift: page headers, stat tiles, the day ribbon, the live
// clock, hover actions and the undo toast.

extension Theme {
    /// The main window's content behind cards: a step off the surface, like Linear's canvas.
    static let canvas = Color(light: 0xF7F7F8, dark: 0x161618)
}

// MARK: - Page

/// The top of a main-window page: a title, a line under it, and actions on the right.
struct PageHeader<Actions: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title2.weight(.semibold))
                if let subtitle {
                    Text(subtitle).font(.callout).foregroundStyle(.secondary).contentTransition(.numericText())
                }
            }
            Spacer(minLength: 12)
            actions
        }
    }
}

extension PageHeader where Actions == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// A titled card: a header line (title, optional trailing value or control), then the content.
struct Panel<Trailing: View, Content: View>: View {
    let title: String
    var symbol: String? = nil
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).foregroundStyle(.secondary).imageScale(.small) }
                Text(title).font(.headline)
                Spacer(minLength: 8)
                trailing.font(.callout).foregroundStyle(.secondary)
            }
            content
        }
        .card(padding: 16)
    }
}

extension Panel where Trailing == EmptyView {
    init(title: String, symbol: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, symbol: symbol, trailing: { EmptyView() }, content: content)
    }
}

/// A metric: a label, a large value that rolls when it changes, and a footnote or a small chart under it.
struct StatTile<Footer: View>: View {
    let label: String
    let value: String
    var symbol: String? = nil
    var tint: Color? = nil
    @ViewBuilder var footer: Footer
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol).imageScale(.small).foregroundStyle(tint ?? .secondary)
                }
                Text(label).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(verbatim: value)
                .font(.title.weight(.semibold)).monospacedDigit()
                .contentTransition(.numericText())
                .lineLimit(1).minimumScaleFactor(0.6)
            footer.font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
        .card(padding: 14)
        .scaleEffect(hovered ? 1.01 : 1)
        .onHover { hovered = $0 }
        .animation(Motion.shell, value: hovered)
        .animation(Motion.shell, value: value)
        .accessibilityElement(children: .combine)
    }
}

extension StatTile where Footer == EmptyView {
    init(label: String, value: String, symbol: String? = nil, tint: Color? = nil) {
        self.init(label: label, value: value, symbol: symbol, tint: tint) { EmptyView() }
    }
}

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

// MARK: - Rows

/// Icon buttons that appear on the right of a row under the pointer, Linear's way.
struct HoverActions<Content: View>: View {
    let visible: Bool
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 2) { content }
            .opacity(visible ? 1 : 0)
            .offset(x: visible ? 0 : 6)
            .animation(Motion.quick, value: visible)
            .allowsHitTesting(visible)
    }
}

/// A session as a line: dot, title and project, badges, time range and duration; actions on hover.
struct SessionRow: View {
    let model: AppModel
    let entry: TimeEntry
    var showsProject = true
    var compact = false
    @State private var hovered = false

    var body: some View {
        let project = model.project(entry.projectId)
        let tint = project?.tint ?? .secondary
        HStack(spacing: 10) {
            ProjectMark(tint: tint, size: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.displayTitle).lineLimit(1)
                    .foregroundStyle(entry.title.isEmpty ? .secondary : .primary)
                if showsProject {
                    Text(model.label(entry.projectId)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            // The title gets the room first; the time range gives way.
            .layoutPriority(1)
            Spacer(minLength: 6)
            if entry.isBilled {
                Image(systemName: "lock.fill").imageScale(.small).foregroundStyle(.tertiary).help("Billed: read-only")
            } else if !entry.billable {
                Badge(text: String(localized: "Not billable")).fixedSize()
            }
            if !compact {
                Text(verbatim: Display.range(entry, zone: model.timeZone))
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Group {
                if entry.isRunning {
                    LiveClock(entry: entry, font: .callout.weight(.semibold)).foregroundStyle(tint)
                } else {
                    Text(verbatim: Display.duration(entry.seconds(at: model.now)))
                        .font(.callout.weight(.medium)).monospacedDigit()
                }
            }
            .fixedSize()
            .frame(minWidth: 58, alignment: .trailing)
        }
        // Actions float over the times under the pointer, so they take no room at rest.
        .overlay(alignment: .trailing) {
            HoverActions(visible: hovered) {
                if !entry.isRunning {
                    IconButton(symbol: "play.fill", label: String(localized: "Continue")) {
                        model.start(projectId: entry.projectId, title: entry.title)
                    }
                }
                if !compact {
                    IconButton(symbol: "pencil", label: String(localized: "Edit")) { model.edit(entry) }
                    if !entry.isBilled {
                        IconButton(symbol: "trash", label: String(localized: "Delete")) { model.delete(entry) }
                    }
                }
            }
            .padding(2)
            .background(Control.surface, in: RoundedRectangle(cornerRadius: Control.radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Control.radius, style: .continuous).strokeBorder(Control.border)
            }
            .shadow(color: .black.opacity(0.08), radius: 4, y: 1)
            .opacity(hovered ? 1 : 0)
            .allowsHitTesting(hovered)
            .animation(Motion.quick, value: hovered)
            .padding(.trailing, 80)
        }
        .padding(.horizontal, 10).frame(minHeight: compact ? 38 : 44)
        .background(
            RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous)
                .fill(entry.isRunning ? tint.opacity(0.10) : hovered ? Control.hover : .clear)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(count: 2) { model.edit(entry) }
        .contextMenu { SessionMenu(model: model, entry: entry) }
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
        Button("Show Project’s Sessions", systemImage: "line.3.horizontal.decrease") {
            model.showSessions(of: entry.projectId)
        }
        if !entry.isBilled {
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) { model.delete(entry) }
        }
    }
}

// MARK: - Toast

/// A message at the bottom of the window for a few seconds, with Undo when the action can be taken back.
struct Toast: Identifiable {
    let id = UUID()
    let message: String
    let undo: (() -> Void)?
}

struct ToastHost: View {
    let model: AppModel
    var body: some View {
        ZStack {
            if let toast = model.toast {
                ToastView(model: model, toast: toast)
                    .id(toast.id)
                    .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(Motion.shell, value: model.toast?.id)
    }
}

private struct ToastView: View {
    let model: AppModel
    let toast: Toast
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.positive)
            Text(toast.message).font(.callout.weight(.medium))
            if let undo = toast.undo {
                Divider().frame(height: 14)
                Button {
                    undo()
                    model.clearToast(toast.id)
                } label: {
                    HStack(spacing: 6) {
                        Text("Undo").font(.callout.weight(.semibold))
                        KeyCap("⌘Z")
                    }
                }
                .buttonStyle(.plain)
                .keyboardShortcut("z")
            }
        }
        .padding(.horizontal, 14).frame(height: 40)
        .glass(.panel, radius: 20)
        .panelShadow()
        .task {
            try? await Task.sleep(for: .seconds(5))
            model.clearToast(toast.id)
        }
    }
}

// MARK: - Empty

/// An empty place: an icon tile, a title, a line, and an action.
struct EmptyState<Action: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder var action: Action
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title2).foregroundStyle(.secondary)
                .frame(width: 52, height: 52)
                .background(Control.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Control.border))
                .shadow(color: .black.opacity(0.05), radius: 6, y: 3)
            VStack(spacing: 4) {
                Text(title).font(.headline)
                Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }
            action
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }
}

extension EmptyState where Action == EmptyView {
    init(symbol: String, title: String, message: String) {
        self.init(symbol: symbol, title: title, message: message) { EmptyView() }
    }
}

// MARK: - Formats

extension Display {
    /// "Friday 11 December".
    static func longDay(_ date: Date, zone: TimeZone) -> String {
        date.formatted(Date.FormatStyle(timeZone: zone).weekday(.wide).day().month(.wide))
    }
    /// "Thu 10 Dec".
    static func shortDay(_ date: Date, zone: TimeZone) -> String {
        date.formatted(Date.FormatStyle(timeZone: zone).weekday(.abbreviated).day().month(.abbreviated))
    }
    /// "42 %".
    static func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }
}
