import Foundation

/// A transcript joined with its chunk's time range, for display in the journal feed.
nonisolated struct TimelineEntry: Identifiable, Equatable {
    let id: UUID
    let startedAt: Date
    let endedAt: Date
    let text: String
    var conversationId: UUID? = nil
    /// Speakers of the segments referenced in `text`.
    var speakers: [UUID: SpeakerRef] = [:]
    /// Whisper's average log-probability for the chunk.
    var transcriptionConfidence: Double? = nil

    var isLowTranscriptionConfidence: Bool {
        guard let transcriptionConfidence else { return false }
        return transcriptionConfidence < Double(STTConfig.current.lowConfidenceLogprob)
    }

    /// One line per segment, with its speaker resolved.
    var turns: [SpeakerTurnLine] { SpeakerTurnLine.parse(text, speakers: speakers) }

    /// Text for display: "You: …" / "Papa: …" lines when speakers are known,
    /// plain text otherwise. Never an index like "S1".
    var displayText: String {
        let turns = turns
        guard turns.contains(where: { $0.speakerName != nil }) else {
            return turns.map(\.text).joined(separator: " ")
        }
        return turns.map { turn in
            turn.speakerName.map { "\($0): \(turn.text)" } ?? turn.text
        }.joined(separator: "\n")
    }

    /// Text without speaker markup, for search.
    var plainText: String {
        turns.map(\.text).joined(separator: " ")
    }
}

/// One line of a transcript and who said it.
///
/// Stored lines look like `[[seg:<uuid>]] text`, pointing at a row in
/// `speaker_segment`, so a speaker can be reassigned later ("Who was this?")
/// without rewriting the transcript. Names are resolved at display time.
nonisolated struct SpeakerTurnLine: Identifiable, Equatable {
    let id: Int
    let segmentID: UUID?
    let speaker: SpeakerRef?
    let text: String

    var speakerName: String? { speaker?.name }
    var isOwner: Bool { speaker?.isOwner ?? false }
    /// Unknown and assignable: it has a stored segment to label.
    var canAssignSpeaker: Bool { segmentID != nil && (speaker?.isUnknown ?? true) }

    static func marker(for segmentID: UUID) -> String {
        "[[seg:\(segmentID.uuidString)]]"
    }

    static func segmentIDs(in text: String) -> Set<UUID> {
        Set(text.matches(of: /\[\[seg:([0-9A-Fa-f-]{36})\]\]/).compactMap { UUID(uuidString: String($0.1)) })
    }

    static func parse(_ text: String, speakers: [UUID: SpeakerRef] = [:]) -> [SpeakerTurnLine] {
        text.split(separator: "\n").enumerated().compactMap { index, raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            if let match = line.firstMatch(of: /^\[\[seg:([0-9A-Fa-f-]{36})\]\]\s*(.*)$/),
               let segmentID = UUID(uuidString: String(match.1)) {
                return SpeakerTurnLine(id: index, segmentID: segmentID, speaker: speakers[segmentID] ?? .unknown, text: String(match.2))
            }
            // Named lines, used by previews: "@You: …", "@Papa: …".
            if let match = line.firstMatch(of: /^@([^:]{1,40}):\s*(.*)$/) {
                let name = String(match.1)
                let isOwner = name == String(localized: "You")
                let ref = name == SpeakerRef.unknown.name
                    ? SpeakerRef.unknown
                    : SpeakerRef(profileID: UUID(), name: name, isOwner: isOwner)
                return SpeakerTurnLine(id: index, segmentID: nil, speaker: ref, text: String(match.2))
            }
            // Older builds wrote per-chunk indices; they mean nothing globally.
            if let match = line.firstMatch(of: /^S\d+:\s*(.*)$/) {
                return SpeakerTurnLine(id: index, segmentID: nil, speaker: .unknown, text: String(match.1))
            }
            return SpeakerTurnLine(id: index, segmentID: nil, speaker: nil, text: line)
        }
    }

    /// Text without speaker markup.
    static func plainText(_ text: String) -> String {
        parse(text).map(\.text).joined(separator: " ")
    }
}
