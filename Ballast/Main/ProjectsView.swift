import BallastCore
import Charts
import SwiftUI

/// Projects by client: each a card with this week's hours, eight weeks of history, its rate, and a Start
/// button under the pointer. A client's header carries its contract and what is left to bill.
struct ProjectsView: View {
    @Bindable var model: AppModel
    @State private var showArchived = false
    @State private var query = ""

    var body: some View {
        let groups = grouped
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                PageHeader(
                    title: MainSection.projects.title,
                    subtitle: String(
                        localized: "\(model.activeProjects.count) active projects for \(model.clients.count) clients")
                ) {
                    Toggle("Archived", isOn: $showArchived).toggleStyle(.switch).controlSize(.small)
                }
                if groups.isEmpty {
                    EmptyState(
                        symbol: "square.stack.3d.up", title: String(localized: "No projects"),
                        message: String(
                            localized: "Projects are created in Ballast on the web and appear here once synced.")
                    ) {
                        if model.account != nil {
                            Button("Open Ballast") { model.openWeb("time") }.buttonStyle(.outline)
                        }
                    }
                }
                ForEach(groups, id: \.client.id) { group in
                    VStack(alignment: .leading, spacing: 12) {
                        ClientHeader(model: model, client: group.client)
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 250, maximum: 360), spacing: 14)], spacing: 14
                        ) {
                            ForEach(group.projects) { project in
                                ProjectCard(model: model, project: project)
                            }
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 1180)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(MainSection.projects.title)
        .searchable(text: $query, placement: .toolbar, prompt: Text("Filter projects"))
    }

    private var grouped: [(client: Client, projects: [Project])] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let visible = model.projects.filter { project in
            (showArchived || !project.archived)
                && (trimmed.isEmpty
                    || [project.name, model.client(project.clientId)?.name ?? ""]
                        .contains { $0.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil })
        }
        return model.clients.compactMap { client in
            let projects = visible.filter { $0.clientId == client.id }
            return projects.isEmpty ? nil : (client, projects)
        }
    }
}

private struct ClientHeader: View {
    let model: AppModel
    let client: Client
    var body: some View {
        let unbilled = model.unbilled.first { $0.clientId == client.id }
        let budget = model.budgets.first { $0.clientId == client.id && $0.projectId == nil }
        HStack(alignment: .center, spacing: 12) {
            Text(String(client.name.prefix(1)).uppercased())
                .font(.callout.weight(.bold)).foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Control.muted, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(client.name).font(.title3.weight(.semibold))
                if client.legalName != client.name {
                    Text(client.legalName).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let budget {
                let volume = Double(budget.volumeHours) ?? 0
                let used = Double(budget.usedHours) ?? 0
                HStack(spacing: 8) {
                    Text(verbatim: "\(budget.usedHours) / \(budget.volumeHours) h").font(.callout).monospacedDigit()
                    ShareBar(
                        value: volume > 0 ? used / volume : 0,
                        tint: used > volume ? Theme.danger : Theme.accent, width: 80)
                }
                .help("Contract \(budget.from) → \(budget.to)")
            }
            if let unbilled {
                Badge(
                    text: String(
                        localized:
                            "To bill \(unbilled.value.sorted { $0.key < $1.key }.map { Display.money($0.value, currency: $0.key) }.joined(separator: " + "))"
                    ),
                    tint: Theme.positive
                )
            }
        }
    }
}

private struct ProjectCard: View {
    let model: AppModel
    let project: Project
    @State private var hovered = false

    var body: some View {
        let weeks = weeklyHours
        let thisWeek = model.seconds(model.week.filter { $0.projectId == project.id })
        let running = model.running?.projectId == project.id
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(project.tint).frame(width: 10, height: 10)
                Text(project.name).font(.headline).lineLimit(1)
                Spacer(minLength: 4)
                if project.archived {
                    Badge(text: String(localized: "Archived"))
                } else if running {
                    Badge(text: String(localized: "Running"), tint: project.tint)
                } else {
                    Button {
                        model.start(projectId: project.id)
                    } label: {
                        Label("Start", systemImage: "play.fill")
                    }
                    .buttonStyle(BallastButtonStyle(kind: .secondary))
                    .controlSize(.small)
                    .opacity(hovered ? 1 : 0)
                    .help("Start a timer on \(project.name)")
                }
            }
            .frame(height: 26)
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: Display.duration(thisWeek)).font(.title2.weight(.semibold)).monospacedDigit()
                        .contentTransition(.numericText())
                    Text("this week").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Chart(weeks.indices, id: \.self) { index in
                    BarMark(x: .value("Week", index), y: .value("Hours", weeks[index]), width: 7)
                        .foregroundStyle(project.tint.opacity(index == weeks.count - 1 ? 1 : 0.45))
                        .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                }
                .chartXAxis(.hidden).chartYAxis(.hidden)
                .chartYScale(domain: 0...max(1, weeks.max() ?? 1))
                .frame(width: 96, height: 36)
                .accessibilityLabel("Hours over the last eight weeks")
            }
            HStack(spacing: 6) {
                if project.billable, let rate = project.hourlyRate.flatMap({ Decimal(string: $0) }) {
                    Badge(text: "\(Display.money(rate, currency: project.currency ?? "EUR")) / h")
                } else if !project.billable {
                    Badge(text: String(localized: "Not billable"))
                }
                Spacer()
                Text("Sessions")
                    .font(.caption.weight(.medium)).foregroundStyle(hovered ? .primary : .secondary)
                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                    .offset(x: hovered ? 2 : 0)
            }
        }
        .padding(16)
        .background(Control.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(hovered ? project.tint.opacity(0.5) : Control.border)
        }
        .overlay(alignment: .top) {
            if running {
                Capsule().fill(project.tint).frame(height: 2).padding(.horizontal, 16)
            }
        }
        .shadow(color: .black.opacity(hovered ? 0.08 : 0.04), radius: hovered ? 10 : 2, y: hovered ? 4 : 1)
        .offset(y: hovered ? -1 : 0)
        .opacity(project.archived ? 0.6 : 1)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture { model.showSessions(of: project.id) }
        .animation(Motion.shell, value: hovered)
        .contextMenu {
            if !project.archived {
                Button("Start Timer", systemImage: "play") { model.start(projectId: project.id) }
            }
            Button("Show Sessions", systemImage: "list.bullet") { model.showSessions(of: project.id) }
            Button("Add a Session…", systemImage: "plus") {
                model.editor = EntryEditorRequest(projectId: project.id)
            }
        }
    }

    /// Hours per week over the last eight weeks, the current one last.
    private var weeklyHours: [Double] {
        let calendar = model.workingDay.calendar
        let thisWeek = model.workingDay.week(containing: model.now)
        return (0..<8).reversed().map { back in
            guard let start = calendar.date(byAdding: .day, value: -7 * back, to: thisWeek.start),
                let end = calendar.date(byAdding: .day, value: 7, to: start)
            else { return 0 }
            let interval = DateInterval(start: start, end: end)
            return model.history.filter { $0.projectId == project.id && interval.contains($0.startedAt) }
                .reduce(0) { $0 + $1.seconds(at: model.now) } / 3600
        }
    }
}
