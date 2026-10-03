import Foundation

/// A run of speech with no silence longer than a few minutes.
/// Summarized on its own so each summary fits the on-device model's context.
nonisolated struct Conversation: Identifiable, Equatable {
    let id: UUID
    let startedAt: Date
    var endedAt: Date
    /// The final note, stored as JSON (older rows hold a plain sentence).
    /// Set once the conversation has closed; sealed with its day.
    var summary: String?
    /// A rolling note refreshed while the conversation is still going.
    /// Cleared when the final note is written.
    var liveSummary: String? = nil

    var note: ConversationNote? { ConversationNote.decode(summary) }
    var liveNote: ConversationNote? { ConversationNote.decode(liveSummary) }
    var isOpen: Bool { summary == nil }
}

/// What a conversation card shows: a short title, a summary and a few
/// bullet points, like a page of notes.
nonisolated struct ConversationNote: Codable, Equatable, Sendable {
    var title: String
    var summary: String
    var bullets: [String]

    var encoded: String {
        guard let data = try? JSONEncoder().encode(self) else { return summary }
        return String(decoding: data, as: UTF8.self)
    }

    /// Reads a stored note; plain text from older builds becomes a summary.
    static func decode(_ stored: String?) -> ConversationNote? {
        guard let stored, !stored.isEmpty else { return nil }
        if stored.hasPrefix("{"), let note = try? JSONDecoder().decode(ConversationNote.self, from: Data(stored.utf8)) {
            return note
        }
        return ConversationNote(title: "", summary: stored, bullets: [])
    }
}
