import Foundation

/// Who a stretch of speech belongs to: an enrolled profile, or nobody known.
nonisolated enum SpeakerIdentity: Hashable, Sendable {
    case profile(UUID)
    case unknown

    var profileID: UUID? {
        if case .profile(let id) = self { return id }
        return nil
    }
}

/// A decoded segment with its timing and voice embedding.
nonisolated struct SpokenSegment: Sendable {
    let id: UUID
    var text: String
    let start: Double
    let end: Double
    let embedding: [Float]?

    var duration: Double { end - start }
}

/// A stored segment of an ended conversation, for the second pass.
nonisolated struct ConversationSegment: Sendable {
    let id: UUID
    let startedAt: Date
    let duration: Double
    let profileID: UUID?
    let bestProfileID: UUID?
    let bestSimilarity: Float?
    /// nil once the day is sealed.
    let embedding: [Float]?
}

/// The registry's view of an enrolled voice: just what matching needs.
nonisolated struct VoiceProfile: Sendable {
    let id: UUID
    var centroid: [Float]
    var sampleCount: Int
}

/// One segment's attribution, before and after smoothing.
nonisolated struct SegmentAttribution: Sendable {
    let segmentID: UUID
    /// The closest profile, whatever its similarity.
    let bestProfile: UUID?
    let bestSimilarity: Float?
    /// What the segment is labelled after smoothing.
    var identity: SpeakerIdentity
}

/// Matches segments against the global registry and smooths the result.
///
/// A segment is a candidate for the profile it's most similar to when that
/// similarity reaches the threshold, otherwise for Unknown. New labels are
/// never invented. Short segments ("Haan.") inherit the current speaker,
/// and the active speaker only changes after several consecutive segments
/// agree on someone else, or one segment matches them strongly.
nonisolated struct SpeakerAttributor {
    let profiles: [VoiceProfile]
    let config: STTConfig

    /// Carries across chunks of one conversation.
    struct State: Sendable {
        var active: SpeakerIdentity?
        var pending: SpeakerIdentity?
        /// Segments supporting `pending`, so they can be relabelled once the
        /// switch is confirmed.
        var pendingSegments: [UUID] = []
    }

    func bestMatch(_ embedding: [Float]?) -> (profile: UUID?, similarity: Float?) {
        guard let embedding else { return (nil, nil) }
        var best: (UUID, Float)?
        for profile in profiles {
            let similarity = SpeakerEmbedder.cosine(embedding, profile.centroid)
            if similarity > (best?.1 ?? -.infinity) {
                best = (profile.id, similarity)
            }
        }
        return (best?.0, best?.1)
    }

    func candidate(_ match: (profile: UUID?, similarity: Float?)) -> SpeakerIdentity {
        guard let profile = match.profile, let similarity = match.similarity,
              similarity >= config.speakerSimilarityThreshold else { return .unknown }
        return .profile(profile)
    }

    /// Attributes one chunk's segments in order. Returns the attributions
    /// and the IDs of earlier segments (from previous chunks) that turned
    /// out to belong to a newly confirmed speaker.
    func attribute(_ segments: [SpokenSegment], state: inout State) -> (attributions: [SegmentAttribution], relabelEarlier: (ids: [UUID], identity: SpeakerIdentity)?) {
        var attributions: [SegmentAttribution] = []
        var relabelEarlier: (ids: [UUID], identity: SpeakerIdentity)?
        let matches = segments.map { bestMatch($0.embedding) }
        let candidates = matches.map(candidate)

        // A segment without an embedding (too short, or the embedder
        // failed) says nothing about the voice, so it never switches.
        let carriesVoice = segments.map { $0.duration >= config.minSegmentDurationForSpeakerChange && $0.embedding != nil }

        for (index, segment) in segments.enumerated() {
            let isLong = carriesVoice[index]
            var identity: SpeakerIdentity

            if state.active == nil {
                // Nobody active yet: take the first long segment's speaker,
                // looking ahead past short ones.
                let firstLong = segments.indices.dropFirst(index).first { carriesVoice[$0] } ?? index
                state.active = candidates[firstLong]
                identity = candidates[firstLong]
            } else if !isLong {
                // Too short to carry a reliable voice: inherit.
                identity = state.active ?? .unknown
            } else if candidates[index] == state.active {
                state.pending = nil
                state.pendingSegments = []
                identity = candidates[index]
            } else {
                if state.pending == candidates[index] {
                    state.pendingSegments.append(segment.id)
                } else {
                    state.pending = candidates[index]
                    state.pendingSegments = [segment.id]
                }
                let isStrong = candidates[index] != .unknown
                    && (matches[index].similarity ?? 0) >= config.strongMatchSimilarity
                if isStrong || state.pendingSegments.count >= config.consecutiveSegmentsToSwitchSpeaker {
                    let newSpeaker = candidates[index]
                    state.active = newSpeaker
                    // The supporting segments were this speaker all along.
                    let currentIDs = Set(segments.map(\.id))
                    for position in attributions.indices where state.pendingSegments.contains(attributions[position].segmentID) {
                        attributions[position].identity = newSpeaker
                    }
                    let earlier = state.pendingSegments.filter { !currentIDs.contains($0) }
                    if !earlier.isEmpty {
                        relabelEarlier = (earlier, newSpeaker)
                    }
                    state.pending = nil
                    state.pendingSegments = []
                    identity = newSpeaker
                } else {
                    identity = state.active ?? .unknown
                }
            }

            attributions.append(SegmentAttribution(
                segmentID: segment.id,
                bestProfile: matches[index].profile,
                bestSimilarity: matches[index].similarity,
                identity: identity
            ))
        }
        return (attributions, relabelEarlier)
    }

    /// Second pass over an ended conversation, with hindsight. Only
    /// Unknown lines change, and only to a voice:
    /// 1. a long line whose own best match clears the threshold. Live
    ///    smoothing holds a lone match back until a second one agrees, and
    ///    a one-sentence reply never gets that second one.
    /// 2. a long line that sounds like this voice's confidently matched
    ///    lines from the same conversation (`conversationRelabelThreshold`).
    ///    Those were recorded in the same room at the same distance, so
    ///    they're a closer reference than the enrollment recording.
    /// 3. a short line ("Haan.") between two lines of the same voice,
    ///    which is what live inheritance would have done.
    /// Returns segment ID → profile ID.
    func conversationRelabels(_ segments: [ConversationSegment]) -> [UUID: UUID] {
        let segments = segments.sorted { $0.startedAt < $1.startedAt }
        let minDuration = config.minSegmentDurationForSpeakerChange

        // The conversation's own reference for each voice.
        var anchors: [UUID: [[Float]]] = [:]
        for segment in segments {
            guard let profile = segment.profileID, segment.bestProfileID == profile,
                  (segment.bestSimilarity ?? 0) >= config.speakerSimilarityThreshold,
                  segment.duration >= minDuration, let embedding = segment.embedding else { continue }
            anchors[profile, default: []].append(embedding)
        }
        let references = anchors.compactMapValues { embeddings in
            embeddings.count >= config.conversationMinAnchors ? Self.centroid(of: embeddings) : nil
        }

        var labels = segments.map(\.profileID)
        var relabels: [UUID: UUID] = [:]
        for (index, segment) in segments.enumerated() where labels[index] == nil {
            guard segment.duration >= minDuration, let embedding = segment.embedding else { continue }
            if let profile = candidate(bestMatch(embedding)).profileID {
                labels[index] = profile
                relabels[segment.id] = profile
                continue
            }
            let scores = references.map { (profile: $0.key, similarity: SpeakerEmbedder.cosine(embedding, $0.value)) }
                .sorted { $0.similarity > $1.similarity }
            guard let best = scores.first, best.similarity >= config.conversationRelabelThreshold,
                  scores.dropFirst().allSatisfy({ best.similarity - $0.similarity >= config.conversationRelabelMargin }) else { continue }
            labels[index] = best.profile
            relabels[segment.id] = best.profile
        }

        // Short lines take the voice on both sides of them.
        for (index, segment) in segments.enumerated() where labels[index] == nil {
            // Long lines stay put even without an embedding: once a day is
            // sealed there's no telling why they were left Unknown.
            guard segment.duration < minDuration,
                  index > 0, index + 1 < segments.count,
                  let before = labels[index - 1], labels[index + 1] == before else { continue }
            relabels[segment.id] = before
        }
        return relabels
    }

    /// The profile's centroid after adding one more sample: a running
    /// average weighted by sample count.
    static func updatedCentroid(_ centroid: [Float], sampleCount: Int, adding embedding: [Float]) -> [Float] {
        guard centroid.count == embedding.count else { return embedding }
        let weight = Float(max(sampleCount, 0))
        return SpeakerEmbedder.normalized(zip(centroid, embedding).map { ($0 * weight + $1) / (weight + 1) })
    }

    /// Average of several unit embeddings (enrollment).
    static func centroid(of embeddings: [[Float]]) -> [Float]? {
        guard let first = embeddings.first else { return nil }
        var sum = [Float](repeating: 0, count: first.count)
        for embedding in embeddings where embedding.count == sum.count {
            for index in sum.indices { sum[index] += embedding[index] }
        }
        return SpeakerEmbedder.normalized(sum)
    }
}
