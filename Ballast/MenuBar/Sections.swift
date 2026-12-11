import BallastCore
import SwiftUI

struct TodaySection: View {
    let model: AppModel
    @State private var showAll = false

    var body: some View {
        let entries = model.today.reversed()
        VStack(alignment: .leading, spacing: 4) {
            SectionHeader(title: String(localized: "Today"), value: Display.duration(model.seconds(model.today)))
            if entries.isEmpty {
                Text("Nothing tracked yet today.").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 4)
            }
            ForEach(Array(entries.prefix(showAll ? 50 : 5))) { entry in
                EntryRow(model: model, entry: entry)
            }
            if entries.count > 5 && !showAll {
                Button("Show \(entries.count - 5) more") { showAll = true }.buttonStyle(.ghost)
            }
        }
    }
}

private struct EntryRow: View {
    let model: AppModel
    let entry: TimeEntry
    var body: some View {
        let project = model.project(entry.projectId)
        HStack(spacing: 8) {
            ProjectMark(tint: project?.tint ?? .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.displayTitle).lineLimit(1).foregroundStyle(entry.title.isEmpty ? .secondary : .primary)
                Text("\(project?.name ?? "") · \(Display.range(entry, zone: model.timeZone))")
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if entry.isBilled {
                Image(systemName: "lock.fill").imageScale(.small).foregroundStyle(.secondary).help("Billed: read-only")
            }
            Text(Display.duration(entry.seconds(at: model.now))).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .hoverHighlight()
        .contextMenu {
            if !entry.isRunning {
                Button("Continue") { model.start(projectId: entry.projectId, title: entry.title) }
            }
            if !entry.isBilled {
                Button("Delete", role: .destructive) { model.delete(entry) }
            }
        }
    }
}

struct WeekSection: View {
    let model: AppModel
    var body: some View {
        let days = model.weekDays
        let total = days.reduce(0) { $0 + $1.seconds }
        let peak = max(days.map(\.seconds).max() ?? 0, 4 * 3600)
        let today = model.workingDay.day(of: model.now)
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: String(localized: "This week"), value: Display.duration(total))
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(days, id: \.day) { day in
                    let isToday = model.workingDay.day(of: day.day) == today
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(isToday ? Theme.accent : Color.primary.opacity(0.18))
                            .frame(height: max(2, 44 * day.seconds / peak))
                        Text(Display.weekday(day.day, zone: model.timeZone)).font(.caption)
                            .foregroundStyle(isToday ? .primary : .secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .help(Display.duration(day.seconds))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        "\(Display.weekday(day.day, zone: model.timeZone)) \(Display.duration(day.seconds))")
                }
            }
            .frame(height: 62, alignment: .bottom)
        }
    }
}

/// The running contract's budget and what is not invoiced yet.
struct MoneySection: View {
    let model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let (budget, used) = model.currentBudget {
                let volume = Decimal(string: budget.volumeHours) ?? 0
                let usedHours = Decimal(used) / 3600
                let share = volume > 0 ? NSDecimalNumber(decimal: usedHours / volume).doubleValue : 0
                let tint = share > 1 ? Theme.danger : share * 100 >= 80 ? Theme.warning : Theme.accent
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader(
                        title: model.client(budget.clientId)?.name ?? String(localized: "Budget"),
                        value:
                            "\(Display.hours(used)) / \(Display.hours(NSDecimalNumber(decimal: volume * 3600).doubleValue))"
                    )
                    GeometryReader { geometry in
                        Capsule().fill(Control.muted)
                            .overlay(alignment: .leading) {
                                Capsule().fill(tint).frame(width: geometry.size.width * min(1, max(0, share)))
                            }
                    }
                    .frame(height: 6)
                    .accessibilityHidden(true)
                    Text("\(model.workingDay.daysLeft(until: budget.to, from: model.now)) days left in this period")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            ForEach(model.unbilled.prefix(2), id: \.clientId) { row in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Not invoiced · \(model.client(row.clientId)?.name ?? "")").font(
                            .subheadline.weight(.medium))
                        Text(Display.hours(row.seconds)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(
                        row.value.sorted { $0.key < $1.key }.map { Display.money($0.value, currency: $0.key) }
                            .joined(separator: " + ") + (row.complete ? "" : " +")
                    )
                    .monospacedDigit()
                    .help(
                        row.complete
                            ? ""
                            : String(localized: "Sessions recorded offline get their rate once the server has them."))
                }
            }
        }
    }
}

// MARK: - Suggestions and replaced versions

struct SuggestionList: View {
    let model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: String(localized: "Suggestions"))
            ForEach(model.suggestions.prefix(4)) { suggestion in
                SuggestionRow(model: model, suggestion: suggestion)
            }
        }
    }
}

private struct SuggestionRow: View {
    let model: AppModel
    let suggestion: Suggestion
    @State private var projectId: UUID?

    var body: some View {
        let zone = model.timeZone
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(.secondary)
                Text(suggestion.title).font(.body.weight(.medium)).lineLimit(1)
            }
            Text(
                "\(Display.dayAndTime(suggestion.start, zone: zone))–\(Display.time(suggestion.end, zone: zone)) · \(Display.duration(suggestion.interval.duration)) · \(suggestion.detail)"
            )
            .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            HStack(spacing: 6) {
                switch suggestion.source {
                case .idle:
                    Button("Keep") { model.resolveIdle(suggestion, .keep) }.buttonStyle(.outline)
                    Button("Remove idle time") { model.resolveIdle(suggestion, .remove) }.buttonStyle(.outline)
                    Button("Stop then") { model.resolveIdle(suggestion, .stopAtIdle) }.buttonStyle(.ghost)
                case .longTimer:
                    Button("Keep running") { model.dismiss(suggestion) }.buttonStyle(.outline)
                    Button("Stop now") {
                        model.stop()
                        model.dismiss(suggestion)
                    }
                    .buttonStyle(.outline)
                case .calendar, .commits:
                    ProjectPicker(model: model, selection: $projectId)
                    Button("Add") { if let projectId { model.accept(suggestion, projectId: projectId) } }
                        .buttonStyle(.outline).disabled(projectId == nil)
                    IconButton(symbol: "xmark", label: String(localized: "Dismiss")) { model.dismiss(suggestion) }
                }
            }
        }
        .card(padding: 10)
        .onAppear { projectId = suggestion.projectId }
    }

    private var symbol: String {
        switch suggestion.source {
        case .idle: "moon.zzz"
        case .longTimer: "hourglass"
        case .calendar: "calendar"
        case .commits: "arrow.triangle.branch"
        }
    }
}

struct ReplacedList: View {
    let model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: String(localized: "Replaced versions"))
            ForEach(model.overwritten.prefix(3)) { record in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(record.snapshot.displayTitle).lineLimit(1)
                        Text(explanation(record)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    if record.reason != .frozen {
                        Button("Restore") { model.restore(record) }.buttonStyle(.outline)
                    }
                    IconButton(symbol: "xmark", label: String(localized: "Dismiss")) { model.dismiss(record) }
                }
                .card(padding: 10)
            }
        }
    }

    private func explanation(_ record: Overwritten) -> String {
        let range = Display.range(record.snapshot, zone: model.timeZone)
        return switch record.reason {
        case .newerElsewhere: String(localized: "A later edit on another device replaced this Mac’s (\(range)).")
        case .replacedByThisMac: String(localized: "This Mac’s later edit replaced the server’s version (\(range)).")
        case .frozen: String(localized: "Billed by an issued invoice: the invoiced version stays.")
        case .deletedElsewhere: String(localized: "Deleted on another device. Restore adds it again.")
        case .refused:
            record.message.map { String(localized: "Refused: \($0)") }
                ?? String(localized: "The server refused this edit.")
        }
    }
}

// MARK: - Sign in

struct SignInView: View {
    @Bindable var model: AppModel
    @State private var server = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sign in with Ballast").font(.headline)
            Text("Enter the address of your Ballast. You approve this Mac in the browser; nothing else is shared.")
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("ballast.example.com", text: $server)
                .ballastField()
                .onSubmit(submit)
                .disabled(model.connection == .signingIn)
                .accessibilityLabel("Server address")
            if let error = model.signInError {
                Text(error).font(.subheadline).foregroundStyle(Theme.danger).fixedSize(
                    horizontal: false, vertical: true)
            }
            if model.connection == .signingIn {
                HStack {
                    Text("Waiting for your approval in the browser…").font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { model.cancelSignIn() }.buttonStyle(.ghost)
                }
            } else {
                Button(action: submit) {
                    Text("Continue in the browser").frame(maxWidth: .infinity)
                }
                .buttonStyle(.primary)
                .disabled(server.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .onAppear { if server.isEmpty, let current = model.account?.server { server = current.absoluteString } }
    }

    private func submit() { Task { await model.signIn(server) } }
}
