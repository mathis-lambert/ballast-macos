import ActivityKit
import Foundation
import FoundationModels

/// Writes descriptions with Apple's on-device model (Apple Intelligence): the timeline never leaves the Mac.
public struct OnDeviceSummarizer: SessionSummarizer {
    public let kind = SummarizerKind.onDevice

    public init() {}

    public func unavailability() async -> SummarizerUnavailability? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(.appleIntelligenceNotEnabled): .appleIntelligenceOff
        case .unavailable(.modelNotReady): .modelNotReady
        case .unavailable: .deviceNotEligible
        }
    }

    @Generable
    struct Proposal {
        @Guide(description: "The description: one short invoice line, at most 80 characters")
        var title: String
        @Guide(description: "Whether this session continues the earlier session given, if any")
        var continuesEarlier: Bool
    }

    public func summarize(_ request: SummaryRequest) async throws -> SessionSummary {
        let session = LanguageModelSession(instructions: SummaryPrompt.instructions(language: request.language))
        // The model reads about 4,000 tokens in all: keep the timeline well under.
        let response = try await session.respond(
            to: SummaryPrompt.prompt(request, limit: 2500), generating: Proposal.self,
            options: GenerationOptions(temperature: 0.3))
        let proposal = response.content
        let sources = request.remote.prefix(5).compactMap { item -> SessionSummary.Source? in
            guard case .connector(let provider) = item.kind else { return nil }
            return SessionSummary.Source(provider: provider, title: item.detail, url: item.url)
        }
        return SessionSummary(
            title: proposal.title.trimmingCharacters(in: .whitespacesAndNewlines.union(["."])),
            continues: proposal.continuesEarlier
                ? request.earlier.map { SessionSummary.Continuation(entryId: $0.entryId, title: $0.title) } : nil,
            sources: Array(sources))
    }
}
