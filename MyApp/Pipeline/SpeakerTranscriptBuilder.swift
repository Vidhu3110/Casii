import Foundation

/// Turns a transcribed chunk into stored speaker segments and transcript
/// text. Each segment becomes one `[[seg:<id>]] text` line; its speaker is
/// kept in `speaker_segment`, so it can be corrected later without
/// rewriting the transcript.
nonisolated struct SpeakerTranscriptBuilder {
    let database: RecordingDatabase
    let registry: SpeakerRegistry

    func build(
        _ output: TranscriptionOutput,
        transcriptID: UUID,
        chunk: AudioChunk,
        state: inout SpeakerAttributor.State
    ) -> String {
        guard !output.segments.isEmpty else { return output.text }
        let attributor = SpeakerAttributor(profiles: registry.voices(), config: .current)
        let (attributions, earlier) = attributor.attribute(output.segments, state: &state)

        let rows = zip(output.segments, attributions).map { segment, attribution in
            StoredSpeakerSegment(
                id: segment.id,
                transcriptID: transcriptID,
                chunkID: chunk.id,
                startedAt: chunk.startedAt.addingTimeInterval(segment.start),
                duration: segment.duration,
                profileID: attribution.identity.profileID,
                bestProfileID: attribution.bestProfile,
                bestSimilarity: attribution.bestSimilarity,
                sealedEmbedding: segment.embedding.flatMap { try? registry.sealEmbedding($0) }
            )
        }
        try? database.insertSpeakerSegments(rows)
        // Segments from an earlier chunk that turned out to start a new speaker.
        if let earlier {
            try? database.setSpeaker(earlier.identity.profileID, forSegments: earlier.ids)
        }
        return output.segments
            .map { "\(SpeakerTurnLine.marker(for: $0.id)) \($0.text)" }
            .joined(separator: "\n")
    }
}
