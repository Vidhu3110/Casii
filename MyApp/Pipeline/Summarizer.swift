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
    @Guide(description: "One entry per separate thing the owner will do or attend. Empty if none.")
    var commitments: [ExtractedCommitment]
}

/// The model copies the day and time out as spoken; `DueDateResolver`
/// does the date arithmetic, which a small model gets wrong.
@Generable
nonisolated struct ExtractedCommitment {
    @Guide(description: "The reminder in English, 2 to 8 words, keeping what, who and where, e.g. \"Go to sleep\", \"Attend the meeting\", \"Send the report to Priya\", \"Call the doctor\". Not a single bare word. Leave the day and time out of it.")
    var text: String

    @Guide(description: "The day as said, in English: \"today\", \"tonight\", \"tomorrow\", \"day after tomorrow\", a weekday like \"friday\", or \"next week\". \"aaj\" is today, \"kal\" about the future is tomorrow, \"parso\" is day after tomorrow. Omit if no day was said.")
    var day: String?

    @Guide(description: "The clock time as said, e.g. \"11\", \"11:30\", \"5 pm\", \"9 am\", \"noon\". \"6 baje\" is \"6\", \"shaam 6 baje\" is \"6 pm\", \"raat 11 baje\" is \"11 pm\", \"subah 9 baje\" is \"9 am\". Omit if no time was said.")
    var time: String?
}
