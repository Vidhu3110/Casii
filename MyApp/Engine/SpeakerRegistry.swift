import Foundation
import os

/// The global, persistent set of known voices.
///
/// Profiles (name, centroid, sample count) live in the database with their
/// centroids sealed by `Vault.sealForBackground`: voice embeddings are
/// biometric data, and matching has to work while the phone is locked.
nonisolated final class SpeakerRegistry: @unchecked Sendable {
    enum RegistryError: Error, LocalizedError {
        case embedderUnavailable
        case notEnoughSpeech
        case segmentHasNoVoice

        var errorDescription: String? {
            switch self {
            case .embedderUnavailable: String(localized: "The voice model couldn't load.")
            case .notEnoughSpeech: String(localized: "Not enough speech was heard. Try again a little closer to the phone.")
            case .segmentHasNoVoice: String(localized: "This line is too short to learn a voice from.")
            }
        }
    }

    private let database: RecordingDatabase
    private let vault: Vault
    private let logger = Logger(subsystem: "AllDayRecorder", category: "Speakers")
    private let lock = NSLock()
    private var cachedVoices: [VoiceProfile]?

    init(database: RecordingDatabase, vault: Vault) {
        self.database = database
        self.vault = vault
    }

    /// The embedder over the bundled WeSpeaker + PLDA models, loaded once.
    static let embedder: SpeakerEmbedder? = {
        guard let folder = Bundle.main.url(forResource: "SpeakerModels", withExtension: "bundle") else { return nil }
        return try? SpeakerEmbedder(modelFolder: folder)
    }()

    // MARK: - Reading

    func profiles() -> [SpeakerProfile] {
        ((try? database.fetchSpeakerProfiles()) ?? []).map(\.profile)
    }

    /// Decrypted centroids for matching.
    func voices() -> [VoiceProfile] {
        if let cached = lock.withLock({ cachedVoices }) { return cached }
        let voices = ((try? database.fetchSpeakerProfiles()) ?? []).compactMap { row -> VoiceProfile? in
            guard let sealed = row.sealedCentroid, let centroid = try? openEmbedding(sealed) else { return nil }
            return VoiceProfile(id: row.profile.id, centroid: centroid, sampleCount: row.profile.sampleCount)
        }
        lock.withLock { cachedVoices = voices }
        return voices
    }

    private func invalidate() {
        lock.withLock { cachedVoices = nil }
    }

    // MARK: - Enrollment

    /// Builds a profile from a recording (16 kHz mono): the recording is
    /// split into windows, each embedded, and the average stored. Enrolling
    /// the owner again replaces their voice.
    @discardableResult
    func enroll(name: String, isOwner: Bool, samples: [Float], config: STTConfig = .current) throws -> SpeakerProfile {
        guard let embedder = Self.embedder else { throw RegistryError.embedderUnavailable }
        let window = Int(config.enrollmentWindow * Double(SpeakerEmbedder.sampleRate))
        var embeddings: [[Float]] = []
        var start = 0
        while start + window <= samples.count {
            let slice = samples[start..<(start + window)]
            let rms = (slice.reduce(0) { $0 + $1 * $1 } / Float(slice.count)).squareRoot()
            if rms >= config.enrollmentMinWindowRMS, let embedding = try embedder.embed(slice) {
                embeddings.append(embedding)
            }
            start += window
        }
        // At least a third of the target duration must be usable speech.
        let needed = max(2, Int(config.enrollmentDuration / config.enrollmentWindow / 3))
        guard embeddings.count >= needed, let centroid = SpeakerAttributor.centroid(of: embeddings) else {
            throw RegistryError.notEnoughSpeech
        }
        let sealed = try sealEmbedding(centroid)

        if isOwner, let owner = profiles().first(where: \.isOwner) {
            try database.updateSpeakerCentroid(id: owner.id, sealedCentroid: sealed, sampleCount: embeddings.count)
            invalidate()
            var updated = owner
            updated.sampleCount = embeddings.count
            return updated
        }
        let profile = SpeakerProfile(
            id: UUID(),
            name: isOwner ? String(localized: "You") : name,
            isOwner: isOwner,
            sampleCount: embeddings.count,
            createdAt: .now,
            updatedAt: .now
        )
        try database.insertSpeakerProfile(profile, sealedCentroid: sealed)
        invalidate()
        logger.info("Enrolled a voice from \(embeddings.count, privacy: .public) windows")
        return profile
    }

    func rename(_ id: UUID, to name: String) throws {
        try database.renameSpeaker(id: id, to: name)
    }

    func delete(_ id: UUID) throws {
        try database.deleteSpeaker(id: id)
        invalidate()
    }

    // MARK: - Learning from corrections

    /// "Who was this?": labels a segment, folds its voice into the profile
    /// (a running average weighted by sample count), then relabels other
    /// Unknown segments from the same day that now match. Returns how many
    /// other segments were relabelled.
    @discardableResult
    func assign(segment segmentID: UUID, to target: AssignmentTarget, config: STTConfig = .current) throws -> Int {
        guard let segment = try database.fetchSpeakerSegment(id: segmentID),
              let sealed = segment.sealedEmbedding else { throw RegistryError.segmentHasNoVoice }
        let embedding = try openEmbedding(sealed)

        let profileID: UUID
        let centroid: [Float]
        switch target {
        case .existing(let id):
            guard let voice = voices().first(where: { $0.id == id }) else { throw RegistryError.segmentHasNoVoice }
            centroid = SpeakerAttributor.updatedCentroid(voice.centroid, sampleCount: voice.sampleCount, adding: embedding)
            try database.updateSpeakerCentroid(id: id, sealedCentroid: try sealEmbedding(centroid), sampleCount: voice.sampleCount + 1)
            profileID = id
        case .new(let name):
            let profile = SpeakerProfile(id: UUID(), name: name, isOwner: false, sampleCount: 1, createdAt: .now, updatedAt: .now)
            centroid = embedding
            try database.insertSpeakerProfile(profile, sealedCentroid: try sealEmbedding(centroid))
            profileID = profile.id
        }
        invalidate()
        try database.confirmSpeaker(profileID, forSegment: segmentID, similarity: 1)

        // Same-day Unknowns that match the updated voice.
        // Very short segments carry too little voice to compare reliably.
        let matches = try database.fetchUnknownSpeakerSegments(on: segment.startedAt).filter { other in
            guard other.id != segmentID, other.duration >= config.minSegmentDurationForSpeakerChange,
                  let sealed = other.sealedEmbedding,
                  let otherEmbedding = try? openEmbedding(sealed) else { return false }
            return SpeakerEmbedder.cosine(otherEmbedding, centroid) >= config.speakerRelabelThreshold
        }
        for match in matches {
            let similarity = match.sealedEmbedding.flatMap { try? openEmbedding($0) }.map { SpeakerEmbedder.cosine($0, centroid) } ?? 0
            try database.confirmSpeaker(profileID, forSegment: match.id, similarity: similarity)
        }
        logger.info("Assigned a segment and relabelled \(matches.count, privacy: .public) more")
        return matches.count
    }

    enum AssignmentTarget: Sendable {
        case existing(UUID)
        case new(name: String)
    }

    // MARK: - Embedding storage

    func sealEmbedding(_ embedding: [Float]) throws -> Data {
        let data = embedding.withUnsafeBufferPointer { Data(buffer: $0) }
        return try vault.sealForBackground(data)
    }

    func openEmbedding(_ sealed: Data) throws -> [Float] {
        let data = try vault.openFromBackground(sealed)
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}
