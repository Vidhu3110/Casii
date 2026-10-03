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

    /// The embedder over the bundled WeSpeaker + PLDA models, loaded once,
    /// or why it couldn't load. Without it every line is Unknown.
    private static let loadedEmbedder: (embedder: SpeakerEmbedder?, problem: String?) = {
        guard let folder = Bundle.main.url(forResource: "SpeakerModels", withExtension: "bundle") else {
            return (nil, "SpeakerModels.bundle is missing from the app")
        }
        do {
            return (try SpeakerEmbedder(modelFolder: folder), nil)
        } catch {
            return (nil, String(describing: error))
        }
    }()

    static var embedder: SpeakerEmbedder? { loadedEmbedder.embedder }
    static var embedderProblem: String? { loadedEmbedder.problem }

    // MARK: - Reading

    func profiles() -> [SpeakerProfile] {
        ((try? database.fetchSpeakerProfiles()) ?? []).map(\.profile)
    }

    /// Decrypted centroids for matching. A profile that can't be opened is
    /// left out, and the result isn't cached, so a temporary failure (the
    /// Keychain before first unlock) doesn't leave every line Unknown until
    /// the app restarts.
    func voices() -> [VoiceProfile] {
        if let cached = lock.withLock({ cachedVoices }) { return cached }
        guard let rows = try? database.fetchSpeakerProfiles() else { return [] }
        var voices: [VoiceProfile] = []
        for row in rows {
            guard let sealed = row.sealedCentroid, let centroid = try? openEmbedding(sealed) else { continue }
            voices.append(VoiceProfile(id: row.profile.id, centroid: centroid, sampleCount: row.profile.sampleCount))
        }
        if voices.count == rows.count {
            lock.withLock { cachedVoices = voices }
        } else {
            logger.error("\(rows.count - voices.count, privacy: .public) voice profile(s) couldn't be opened")
        }
        return voices
    }

    /// What Diagnostics shows about voice matching.
    struct Health: Sendable {
        var embedderProblem: String?
        var profileCount: Int
        /// Names of profiles whose stored voice can't be decrypted; they
        /// are listed under Voices but never match anything.
        var unreadable: [String]
    }

    func health() -> Health {
        let rows = (try? database.fetchSpeakerProfiles()) ?? []
        let unreadable = rows.filter { row in
            guard let sealed = row.sealedCentroid, let centroid = try? openEmbedding(sealed) else { return true }
            return centroid.isEmpty
        }
        return Health(embedderProblem: Self.embedderProblem, profileCount: rows.count, unreadable: unreadable.map(\.profile.displayName))
    }

    private func invalidate() {
        lock.withLock { cachedVoices = nil }
    }

    // MARK: - Enrollment

    /// One embedding per voiced window of a recording (16 kHz mono).
    private func windowEmbeddings(_ samples: [Float], config: STTConfig) throws -> [[Float]] {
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
        return embeddings
    }

    struct Enrollment: Sendable {
        let profile: SpeakerProfile
        /// Unknown lines from today that now match the new voice.
        let relabelled: Int
    }

    /// Builds a profile from a recording (16 kHz mono): the recording is
    /// split into windows, each embedded, and the average stored. Enrolling
    /// the owner again replaces their voice. Today's Unknown lines that
    /// match the new voice are relabelled.
    @discardableResult
    func enroll(name: String, isOwner: Bool, samples: [Float], config: STTConfig = .current) throws -> Enrollment {
        let embeddings = try windowEmbeddings(samples, config: config)
        // At least a third of the target duration must be usable speech.
        let needed = max(2, Int(config.enrollmentDuration / config.enrollmentWindow / 3))
        guard embeddings.count >= needed, let centroid = SpeakerAttributor.centroid(of: embeddings) else {
            throw RegistryError.notEnoughSpeech
        }
        let sealed = try sealEmbedding(centroid)

        let profile: SpeakerProfile
        if isOwner, let owner = profiles().first(where: \.isOwner) {
            try database.updateSpeakerCentroid(id: owner.id, sealedCentroid: sealed, sampleCount: embeddings.count)
            var updated = owner
            updated.sampleCount = embeddings.count
            profile = updated
        } else {
            profile = SpeakerProfile(
                id: UUID(),
                name: isOwner ? String(localized: "You") : name,
                isOwner: isOwner,
                sampleCount: embeddings.count,
                createdAt: .now,
                updatedAt: .now
            )
            try database.insertSpeakerProfile(profile, sealedCentroid: sealed)
        }
        invalidate()
        let relabelled = try relabelUnknowns(on: .now, to: profile.id, centroid: centroid, threshold: config.speakerSimilarityThreshold, config: config)
        logger.info("Enrolled a voice from \(embeddings.count, privacy: .public) windows; relabelled \(relabelled, privacy: .public) lines")
        return Enrollment(profile: profile, relabelled: relabelled)
    }

    // MARK: - Checking

    /// "Test recognition": how a fresh recording scores against every
    /// enrolled voice, window by window, the way live lines are scored.
    struct VoiceCheck: Sendable {
        struct Score: Sendable, Identifiable {
            let id: UUID
            let name: String
            let isOwner: Bool
            /// Mean similarity of the recording's windows to this voice.
            let similarity: Float
            /// Windows that would have been labelled as this voice.
            let windowsMatched: Int
        }

        let windows: Int
        /// Best first.
        let scores: [Score]
        let threshold: Float

        var recognized: Score? {
            guard let best = scores.first, best.similarity >= threshold else { return nil }
            return best
        }
    }

    func check(samples: [Float], config: STTConfig = .current) throws -> VoiceCheck {
        let embeddings = try windowEmbeddings(samples, config: config)
        guard !embeddings.isEmpty else { throw RegistryError.notEnoughSpeech }
        let names = Dictionary(uniqueKeysWithValues: profiles().map { ($0.id, $0) })
        let voices = voices()
        let attributor = SpeakerAttributor(profiles: voices, config: config)
        let winners = embeddings.map { attributor.candidate(attributor.bestMatch($0)).profileID }
        let scores = voices.compactMap { voice -> VoiceCheck.Score? in
            guard let profile = names[voice.id] else { return nil }
            let similarities = embeddings.map { SpeakerEmbedder.cosine($0, voice.centroid) }
            return VoiceCheck.Score(
                id: voice.id,
                name: profile.displayName,
                isOwner: profile.isOwner,
                similarity: similarities.reduce(0, +) / Float(similarities.count),
                windowsMatched: winners.filter { $0 == voice.id }.count
            )
        }
        return VoiceCheck(windows: embeddings.count, scores: scores.sorted { $0.similarity > $1.similarity }, threshold: config.speakerSimilarityThreshold)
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
        let relabelled = try relabelUnknowns(on: segment.startedAt, to: profileID, centroid: centroid, threshold: config.speakerRelabelThreshold, config: config)
        logger.info("Assigned a segment and relabelled \(relabelled, privacy: .public) more")
        return relabelled
    }

    /// Labels a day's Unknown segments that match `centroid` at `threshold`
    /// and match no other voice better. Very short segments carry too little
    /// voice to compare reliably and are left alone.
    private func relabelUnknowns(on day: Date, to profileID: UUID, centroid: [Float], threshold: Float, config: STTConfig) throws -> Int {
        let others = voices().filter { $0.id != profileID }
        var relabelled = 0
        for segment in try database.fetchUnknownSpeakerSegments(on: day) {
            guard segment.duration >= config.minSegmentDurationForSpeakerChange,
                  let sealed = segment.sealedEmbedding,
                  let embedding = try? openEmbedding(sealed) else { continue }
            let similarity = SpeakerEmbedder.cosine(embedding, centroid)
            guard similarity >= threshold,
                  others.allSatisfy({ SpeakerEmbedder.cosine(embedding, $0.centroid) < similarity }) else { continue }
            try database.confirmSpeaker(profileID, forSegment: segment.id, similarity: similarity)
            relabelled += 1
        }
        return relabelled
    }

    // MARK: - Second pass

    /// Once a conversation has ended, takes another look at its Unknown
    /// lines with hindsight (see `SpeakerAttributor.conversationRelabels`).
    /// Returns how many lines were relabelled.
    @discardableResult
    func reattribute(conversation id: UUID, config: STTConfig = .current) -> Int {
        guard let stored = try? database.fetchSpeakerSegments(conversationID: id), !stored.isEmpty else { return 0 }
        let segments = stored.map { segment in
            ConversationSegment(
                id: segment.id,
                startedAt: segment.startedAt,
                duration: segment.duration,
                profileID: segment.profileID,
                bestProfileID: segment.bestProfileID,
                bestSimilarity: segment.bestSimilarity,
                embedding: segment.sealedEmbedding.flatMap { try? openEmbedding($0) }
            )
        }
        let relabels = SpeakerAttributor(profiles: voices(), config: config).conversationRelabels(segments)
        for (profileID, entries) in Dictionary(grouping: relabels, by: \.value) {
            try? database.setSpeaker(profileID, forSegments: entries.map(\.key))
        }
        if !relabels.isEmpty {
            logger.info("Second pass relabelled \(relabels.count, privacy: .public) of \(segments.count, privacy: .public) lines")
        }
        return relabels.count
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
