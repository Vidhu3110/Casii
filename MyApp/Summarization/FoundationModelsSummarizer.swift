import Foundation
import FoundationModels

/// Summarizer backed by Apple's on-device Foundation Models framework.
/// Needs an Apple Intelligence-capable iPhone (15 Pro or newer).
nonisolated final class FoundationModelsSummarizer: Summarizer {
    /// Roughly 2,500 tokens, leaving room in the 4,096-token window for the
    /// instructions, schema and response.
    private static let maxInputCharacters = 9_000

    private static let languageNote = """
    The transcript is ambient speech recorded on the speaker's phone. It may be English, \
    or Hindi and English mixed and written in Latin letters (romanized Hinglish, e.g. \
    "kal tak doc bhej dunga" means "I'll send the doc by tomorrow"). Transcription errors \
    are common; do not invent details that aren't there. Lines may start with the speaker's \
    name: "You:" is the person whose phone this is, other names ("Papa:") are people they \
    know, and "Unknown:" is someone not recognized. Use those names. You MUST respond in English.
    """

    func summarizeConversation(_ transcripts: [Transcript]) async throws -> ConversationNote {
        let text = Self.clipped(transcripts.sorted { $0.createdAt < $1.createdAt }.map(\.text).joined(separator: "\n"))
        guard !text.isEmpty else { return ConversationNote(title: "", summary: "", bullets: []) }
        // A few words aren't worth summarizing: the model can only pad them
        // with guesses. Show what was said instead.
        if let verbatim = Self.verbatimNote(text) { return verbatim }
        try ensureAvailable()
        let session = LanguageModelSession(instructions: """
        \(Self.languageNote) You write faithful notes on one conversation. Rules: state only what \
        was explicitly said; never guess context, feelings or reasons; if a line is garbled or makes \
        no sense, leave it out instead of interpreting it; prefer the speakers' own words; keep it \
        short. A thin conversation gets one sentence and no bullets.
        """)
        let response = try await respond {
            try await session.respond(
                to: "Write notes on this conversation:\n\n\(text)",
                generating: ConversationNoteOutput.self,
                options: Self.faithful
            )
        }
        let output = response.content
        return ConversationNote(
            title: output.title.trimmingCharacters(in: .whitespacesAndNewlines),
            summary: output.summary.trimmingCharacters(in: .whitespacesAndNewlines),
            bullets: output.bullets.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        )
    }

    func summarizeDay(_ day: Date, conversationSummaries: [String]) async throws -> DailySummary {
        try ensureAvailable()
        let parts = conversationSummaries.filter { !$0.isEmpty }
        guard !parts.isEmpty else {
            return DailySummary(date: day, summaryText: "A quiet day — nothing was captured.", highlights: [])
        }
        let list = Self.clipped(parts.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))
        let session = LanguageModelSession(instructions: "\(Self.languageNote) You write a calm, short summary of someone's day from summaries of their conversations, addressed to them as \"you\".")
        let response = try await respond {
            try await session.respond(to: "Here are the day's conversations, in order:\n\n\(list)", generating: DailySummaryOutput.self, options: Self.faithful)
        }
        return DailySummary(date: day, summaryText: response.content.summary, highlights: response.content.highlights)
    }

    func extractCommitments(_ transcript: Transcript, saidAt: Date) async throws -> [Commitment] {
        try ensureAvailable()
        let window = Self.clipped(transcript.text)
        guard !window.isEmpty else { return [] }

        let weekday = saidAt.formatted(.dateTime.weekday(.wide))
        let time = saidAt.formatted(.dateTime.hour().minute())
        let session = LanguageModelSession(instructions: """
        \(Self.languageNote) You turn what the phone's owner said into reminders. Include every \
        separate thing they said they will do or attend: promises ("I'll send it", "kal bhej dunga"), \
        plans ("I will sleep by 11", "gym jaunga"), appointments and events ("I have a meeting at 12 \
        tomorrow", "kal doctor ke paas jaana hai"), deadlines, and things to remember ("remind me to \
        pay the bill"). A sentence with two things gives two reminders. Lines starting "You:" are the \
        owner; "Unknown:" lines may be the owner whose voice wasn't recognized, so include their \
        first-person plans. Lines starting with any other name are that person: skip their plans, but \
        keep something they asked the owner to do if the owner agreed. Skip things already done, \
        general facts, opinions and maybes. Return an empty list if nothing fits.

        Example. "You: Kal subah 7 baje gym jaunga, and I have a dentist appointment on Friday at 4." \
        gives "Go to the gym" (day "tomorrow", time "7 am") and "Dentist appointment" (day "friday", \
        time "4").
        """)
        let response = try await respond {
            try await session.respond(
                to: "This was said on \(weekday) at \(time):\n\n\(window)",
                generating: CommitmentExtractionOutput.self,
                options: Self.faithful
            )
        }
        var seen = Set<String>()
        return response.content.commitments.compactMap { extracted in
            let text = extracted.text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            guard !text.isEmpty, seen.insert(text.lowercased()).inserted else { return nil }
            return Commitment(
                id: UUID(),
                transcriptId: transcript.id,
                text: Self.capitalizedFirst(text),
                dueAt: DueDateResolver.resolve(day: extracted.day, time: extracted.time, context: text, saidAt: saidAt),
                status: .suggested
            )
        }
    }

    // MARK: - Helpers

    /// Greedy decoding: the most likely tokens, no sampling variety.
    private static let faithful = GenerationOptions(samplingMode: .greedy)

    /// For conversations too short to summarize: the words themselves,
    /// without speaker names, and a title from the first few words.
    static func verbatimNote(_ named: String, minimumWords: Int = STTConfig.current.minWordsForAINote) -> ConversationNote? {
        let spoken = named.split(separator: "\n").map { line -> String in
            let text = String(line)
            guard let colon = text.firstIndex(of: ":"), text.distance(from: text.startIndex, to: colon) <= 20 else { return text }
            return text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        let words = spoken.joined(separator: " ").split(separator: " ")
        guard words.count < minimumWords else { return nil }
        let title = words.prefix(6).joined(separator: " ") + (words.count > 6 ? "…" : "")
        return ConversationNote(title: title, summary: spoken.joined(separator: " "), bullets: [])
    }

    private func ensureAvailable() throws {
        guard SystemLanguageModel.default.isAvailable else {
            throw SummarizerError.modelUnavailable
        }
    }

    /// Maps the framework's rate-limit error so the pipeline can back off.
    private func respond<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as LanguageModelError {
            if case .rateLimited(let info) = error {
                let reset: Date? = info.resetDate
                throw SummarizerError.rateLimited(retryAfter: reset)
            }
            throw error
        }
    }

    private static func clipped(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > maxInputCharacters ? String(trimmed.suffix(maxInputCharacters)) : trimmed
    }

    private static func capitalizedFirst(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }
}
