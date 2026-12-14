import ActivityKit
import AppKit
import BallastCore
import SwiftUI

/// What the activity proposes, under the timer in the panel: starts, and the description of the session that
/// just stopped. Each answers in one click and never stands in the way.
struct ActivityProposals: View {
    let model: AppModel
    let activity: ActivityCenter

    var body: some View {
        VStack(spacing: 8) {
            if let review = activity.review {
                DescribeCard(model: model, activity: activity, review: review).id(review.id)
            }
            ForEach(activity.prompts) { prompt in
                PromptCard(model: model, activity: activity, prompt: prompt)
            }
            if let until = activity.preferences.pausedUntil, until > model.now {
                PausedRow(activity: activity, until: until, zone: model.timeZone)
            }
        }
        .shellAnimation(value: activity.prompts.map(\.id) + [activity.review.map { "\($0.id)" } ?? ""])
    }
}

/// "Activity in Hybird · Ellie since 14:05 — Start from 14:05 · Not now".
private struct PromptCard: View {
    let model: AppModel
    let activity: ActivityCenter
    let prompt: ActivityPrompt

    var body: some View {
        let project = activity.project(of: prompt)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: prompt.untracked ? "clock.badge.exclamationmark" : "waveform.path.ecg")
                    .foregroundStyle(Theme.accent).imageScale(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(activity.headline(prompt)).font(.callout.weight(.medium)).fixedSize(
                        horizontal: false, vertical: true)
                    HStack(spacing: 5) {
                        ProjectMark(tint: model.project(project)?.tint ?? .secondary, size: 6)
                        Text(activity.detail(prompt)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            HStack(spacing: 6) {
                Button(activity.action(prompt)) { activity.accept(prompt) }
                    .buttonStyle(.primary)
                Button("Not now") { activity.notNow(prompt) }.buttonStyle(.ghost)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 12, fill: Theme.well)
    }
}

/// The description proposed for the session that just stopped: editable in place, with the earlier session it
/// continues and what it rests on. Accept, Edit, Skip.
private struct DescribeCard: View {
    let model: AppModel
    let activity: ActivityCenter
    let review: DescriptionReview
    @State private var text = ""

    var body: some View {
        let entry = review.entry
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "text.append").foregroundStyle(Theme.accent).imageScale(.small)
                Text("Describe the session").font(.callout.weight(.medium))
                Spacer(minLength: 4)
                Text(verbatim: Display.duration(entry.seconds())).font(.caption).monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Text(model.label(entry.projectId)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            switch review.state {
            case .writing:
                Text("Writing a description…").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: Control.height, alignment: .leading)
                HStack {
                    Spacer()
                    Button("Skip") { activity.skip() }.buttonStyle(.ghost)
                }
            case .ready(let summary, let by):
                TextField("Description", text: $text).ballastField()
                    .onSubmit { activity.accept(review, title: text) }
                    .onAppear { text = summary.title }
                if let continues = summary.continues {
                    Label {
                        Text("Continues “\(continues.title)”").lineLimit(1)
                    } icon: {
                        Image(systemName: "arrow.turn.down.right")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                if !summary.sources.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(summary.sources.prefix(3).enumerated()), id: \.offset) { _, source in
                            Label {
                                Text(verbatim: source.title).lineLimit(1)
                            } icon: {
                                ConnectorLogo(provider: source.provider)
                            }
                            .help(activity.providerName(source.provider))
                            .font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
                HStack(spacing: 6) {
                    Button("Accept") { activity.accept(review, title: text) }.buttonStyle(.primary)
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Edit…") { activity.edit(review) }.buttonStyle(.outline)
                    Spacer(minLength: 4)
                    Button("Skip") { activity.skip() }.buttonStyle(.ghost)
                }
                Text(by == .onDevice ? "Written on this Mac" : "Written by your Ballast server")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .card(padding: 12, fill: Theme.well)
    }
}

private struct PausedRow: View {
    let activity: ActivityCenter
    let until: Date
    let zone: TimeZone

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "pause.circle").foregroundStyle(.secondary)
            Text("Activity paused until \(Display.time(until, zone: zone))").font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button("Resume") { activity.pause(for: nil) }.buttonStyle(.ghost).font(.caption)
        }
        .padding(.horizontal, 4)
    }
}

/// A connected service's mark in the text colour (template images in Assets, Connectors/), or a generic
/// plug for a service this version has no mark for.
struct ConnectorLogo: View {
    let provider: String
    var size: CGFloat = 12

    var body: some View {
        if NSImage(named: "Connectors/\(provider)") != nil {
            Image("Connectors/\(provider)").resizable().scaledToFit().frame(width: size, height: size)
        } else {
            Image(systemName: "powerplug")
        }
    }
}
