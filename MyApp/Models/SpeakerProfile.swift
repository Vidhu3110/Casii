import Foundation

/// An enrolled voice. The centroid embedding is stored sealed in the
/// database and only decrypted for matching; it never appears here.
nonisolated struct SpeakerProfile: Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    /// The phone's owner ("You"). Commitments are only taken from their words.
    var isOwner: Bool
    var sampleCount: Int
    let createdAt: Date
    var updatedAt: Date

    var displayName: String {
        isOwner ? String(localized: "You") : name
    }
}

/// How a transcript segment's speaker is shown.
nonisolated struct SpeakerRef: Equatable, Sendable {
    let profileID: UUID?
    let name: String
    let isOwner: Bool
    /// Similarity to the labelled profile; 1 when the user confirmed it,
    /// 0 when the label came from smoothing rather than a match.
    var confidence: Float? = nil

    var isUnknown: Bool { profileID == nil }

    /// Labelled, but without a strong voice match: shown, not hidden.
    var isLowConfidence: Bool {
        guard profileID != nil, let confidence else { return false }
        return confidence < STTConfig.current.strongMatchSimilarity
    }

    static let unknown = SpeakerRef(profileID: nil, name: String(localized: "Unknown"), isOwner: false)
}

/// One segment's stored attribution, as the registry and pipeline see it.
nonisolated struct StoredSpeakerSegment: Sendable {
    let id: UUID
    let transcriptID: UUID
    let chunkID: UUID
    let startedAt: Date
    let duration: Double
    var profileID: UUID?
    let bestProfileID: UUID?
    let bestSimilarity: Float?
    /// Sealed with `Vault.sealForBackground`; dropped once the day is sealed.
    let sealedEmbedding: Data?
}
