import Foundation
import FoundationModels

nonisolated enum SummarizerError: Error {
    case modelUnavailable
    case rateLimited(retryAfter: Date?)
}

/// Summary and extraction stages. Foundation Models today; a llama.cpp
/// implementation can sit behind the same protocol on older iPhones.
nonisolated protocol Summarizer: Sendable {
    /// A note on one conversation (title, summary, bullets); sized to fit a
    /// 4,096-token context. Also used for the rolling note while it's going.
    func summarizeConversation(_ transcripts: [Transcript]) async throws -> ConversationNote
    /// The daily summary, built from per-conversation summaries.
    func summarizeDay(_ day: Date, conversationSummaries: [String]) async throws -> DailySummary
    /// Stage 2 of commitment detection: `transcript.text` is the candidate window.
    func extractCommitments(_ transcript: Transcript, saidAt: Date) async throws -> [Commitment]
}

@Generable
nonisolated struct DailySummaryOutput {
    @Guide(description: "A concise 2-4 sentence summary of the day, written in the second person")
    var summary: String

    @Guide(description: "Up to 5 short highlights: key moments, decisions or topics from the day")
    var highlights: [String]
}

@Generable
nonisolated struct ConversationNoteOutput {
    @Guide(description: "2 to 6 words naming the topic, using words that were actually spoken. No guessing.")
    var title: String

    @Guide(description: "One or two plain sentences stating only what was explicitly said. Never infer feelings, motives, places or background that weren't said.")
    var summary: String

    @Guide(description: "At most 3 concrete facts that were explicitly stated: names, numbers, decisions, plans. Leave empty unless something specific was clearly said.")
    var bullets: [String]
}

@Generable
nonisolated struct CommitmentExtractionOutput {
    @Guide(description: "Things the speaker personally promised to do. Empty if none.")
    var commitments: [ExtractedCommitment]
}

@Generable
nonisolated struct ExtractedCommitment {
    @Guide(description: "The commitment as a short imperative in English, e.g. \"Send the doc to Priya\"")
    var text: String

    @Guide(description: "Due date as YYYY-MM-DD if a day was mentioned (\"Friday\", \"kal\", \"tomorrow\"), resolved against today's date. Omit if none.")
    var dueDate: String?

    @Guide(description: "Due time as HH:mm in 24-hour time if a time of day was mentioned (\"by 5\", \"shaam tak\" means 18:00). Omit if none.")
    var dueTime: String?
}
