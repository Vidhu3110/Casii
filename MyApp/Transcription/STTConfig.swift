import Foundation

/// The speech-to-text models that can serve the live pipeline. Switchable at
/// runtime (Diagnostics) so they can be A/B compared on real audio.
nonisolated enum STTModelChoice: String, CaseIterable, Identifiable, Sendable {
    /// Oriserve Whisper-Hindi2Hinglish-Prime (large-v3-turbo fine-tune),
    /// 4-bit palettized Core ML for the Neural Engine. Downloaded once over Wi-Fi.
    case hinglishPrime
    /// Oriserve Whisper-Hindi2Hinglish-Swift (whisper-base fine-tune), bundled
    /// in the app. Used while Prime is downloading, or for A/B.
    case hinglishSwift
    /// A converted model dropped into Documents/LocalModels/small.
    case localFolder

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .hinglishPrime: "Hindi2Hinglish Prime (889 MB)"
        case .hinglishSwift: "Hindi2Hinglish Swift (bundled)"
        case .localFolder: "Local folder (LocalModels/small)"
        }
    }

    /// Stored on every chunk so diagnostics show which model produced it.
    var variantName: String {
        switch self {
        case .hinglishPrime: STTConfig.primeVariant
        case .hinglishSwift: "Oriserve_Whisper-Hindi2Hinglish-Swift (bundled)"
        case .localFolder: "LocalModels/small"
        }
    }

    var transcriptModel: Transcript.Model {
        switch self {
        case .hinglishPrime: .large
        case .hinglishSwift: .hinglishSwift
        case .localFolder: .tiny
        }
    }
}

/// Every speech-to-text threshold in one place: capture gating, decoding,
/// the post-decode hallucination filter and glossary correction.
nonisolated struct STTConfig: Sendable {
    // MARK: Model

    static let primeRepo = "nitinh/whisperkit-hinglish-coreml"
    static let primeVariant = "Oriserve_Whisper-Hindi2Hinglish-Prime_889MB"

    /// The live pipeline's model. Overridable at runtime for A/B testing.
    var liveModel: STTModelChoice = .hinglishPrime
    /// Both Hindi2Hinglish models emit romanized Hinglish under the English
    /// token. Never "hi" (Devanagari, and it translates English words) and
    /// never auto-detect.
    var language = "en"

    // MARK: Decoding

    /// Never feed a previous chunk's output in as the prompt; garbage would
    /// condition the next chunk. WhisperKit has no such switch: it doesn't
    /// carry text between windows, and the only prompt we pass is the
    /// glossary. Kept here to document the decision.
    var conditionOnPreviousText = false
    var suppressBlank = true
    /// Each fallback decodes the whole 30 s window again at a higher
    /// temperature. With 5, a low-confidence window could be decoded up to
    /// 6 times (heat), and high-temperature output is what the
    /// hallucination filter tends to drop anyway.
    var temperatureFallbackCount = 2
    var temperatureIncrementOnFallback: Float = 0.2
    var compressionRatioThreshold: Float = 2.4
    var logProbThreshold: Float = -1.0
    var noSpeechThreshold: Float = 0.6
    /// Segment timings are needed (diarization, diagnostics).
    var withoutTimestamps = false
    /// Models whose text decoder runs on the CPU instead of the Neural
    /// Engine. Prime returned "nan" for whole stretches of real speech on
    /// the phone (4 of 14 chunks in one test); fp16 overflow on the ANE is the
    /// likely cause, and its 4-layer decoder is cheap on the CPU.
    var cpuTextDecoderModels: Set<STTModelChoice> = [.hinglishPrime]
    /// If segments still come back as NaN, they're re-decoded with this
    /// model instead of being dropped.
    var nanFallbackModel: STTModelChoice? = .hinglishSwift

    // MARK: Capture and pre-STT gate

    /// Energy VAD: a buffer is voiced when its RMS exceeds
    /// max(vadMinimumRMS, adaptive noise floor × vadFloorMultiplier).
    var vadMinimumRMS: Float = 0.012
    var vadFloorMultiplier: Float = 3.0
    var silenceToCloseChunk: TimeInterval = 2.0
    var maxChunkDuration: TimeInterval = 90
    var preRollDuration: TimeInterval = 0.5
    /// A chunk reaches Whisper only if all three hold.
    var minVoicedSeconds: TimeInterval = 1.0
    var minVoicedRatio: Double = 0.25
    /// RMS over the whole chunk, pre-roll and silence tail included.
    var minChunkRMS: Float = 0.005

    // MARK: Post-STT hallucination filter

    var minSegmentAvgLogprob: Float = -1.0
    var maxSegmentNoSpeechProb: Float = 0.6
    var maxSegmentCompressionRatio: Float = 2.4
    var repeatedNgramSize = 3
    var maxNgramRepeats = 3
    /// Case-insensitive substrings that mark a segment as hallucinated.
    var hallucinationBlocklist = [
        "[Music]", "[BLANK_AUDIO]", "[Applause]", "Thanks for watching", "Subtitles by",
        "Amara.org", "please subscribe", "like and subscribe", "www.", ".com"
    ]

    // MARK: Glossary

    static let defaultGlossary = ["Zentrix", "Orbilo", "Priya", "Rohan", "Mumbai"]
    /// Models that get the glossary as decoder prompt tokens. Not Prime:
    /// measured on real chunks, a 2-term prompt cut its output to the first
    /// sentence and the 5-term glossary made it emit "nan". The fine-tune
    /// evidently never saw prompts. Glossary correction still runs for all.
    var glossaryPromptModels: Set<STTModelChoice> = [.hinglishSwift, .localFolder]
    var glossaryMaxEditDistance = 2
    var glossaryMinTermLength = 5
    /// Don't "correct" words the English spell checker knows ("roman").
    var glossarySkipsDictionaryWords = true

    // MARK: Speakers

    /// Cosine similarity (centered PLDA space) a segment needs to a profile's
    /// centroid to be attributed to it; below it the segment is Unknown.
    var speakerSimilarityThreshold: Float = 0.70
    /// Segments shorter than this inherit the current speaker instead of
    /// switching ("Haan." never becomes its own speaker).
    var minSegmentDurationForSpeakerChange: TimeInterval = 1.5
    /// Consecutive segments that must agree on a different speaker before
    /// the active speaker changes.
    var consecutiveSegmentsToSwitchSpeaker = 2
    /// A single segment at or above this similarity switches immediately.
    /// Without it, a one-sentence reply (one segment) is never confirmed and
    /// gets attributed to whoever spoke before: on the two-speaker test that
    /// gave the other speaker's words to "You" (81% vs 94% accuracy).
    var strongMatchSimilarity: Float = 0.80
    /// Similarity needed to relabel other same-day Unknown segments after a
    /// "Who was this?" correction. Kept separate because a profile built from
    /// one or two lines is noisy: on the test recording the guest's remaining
    /// line scored 0.61 against a 2-line profile (best other voice 0.30).
    var speakerRelabelThreshold: Float = 0.70
    /// Second pass over an ended conversation: an Unknown line is given to
    /// a voice when it's this similar to that voice's lines from the same
    /// conversation (same room, same distance from the phone), and clearly
    /// closer to them than to anyone else's. Derived from the measured
    /// ranges above rather than tuned: against the mean of 2–3 same-person
    /// lines, pairwise 0.45 becomes ≈ 0.57, while other people's ≤ 0.28
    /// stays ≤ ≈ 0.35. Check Diagnostics → Voices on real days.
    var conversationRelabelThreshold: Float = 0.55
    var conversationRelabelMargin: Float = 0.15
    /// Confidently matched lines a voice needs in the conversation before
    /// the second pass compares Unknown lines against them.
    var conversationMinAnchors = 2
    /// Voice enrollment: how long to record, and the window each embedding
    /// is taken over.
    var enrollmentDuration: TimeInterval = 30
    var enrollmentWindow: TimeInterval = 3
    /// Enrollment windows quieter than this are skipped.
    var enrollmentMinWindowRMS: Float = 0.01

    // MARK: Summaries

    /// Conversations shorter than this aren't sent to the language model;
    /// their card shows the words themselves instead of a guessed summary.
    var minWordsForAINote = 25

    // MARK: Display

    /// A transcript whose average log-probability is below this gets a
    /// low-confidence marker in the timeline.
    var lowConfidenceLogprob: Float = -0.6

    // MARK: Current values

    private static let liveModelKey = "sttLiveModel"

    /// Defaults plus the runtime model override.
    static var current: STTConfig {
        var config = STTConfig()
        if let raw = UserDefaults.standard.string(forKey: liveModelKey),
           let choice = STTModelChoice(rawValue: raw) {
            config.liveModel = choice
        }
        return config
    }

    static func setLiveModel(_ choice: STTModelChoice) {
        UserDefaults.standard.set(choice.rawValue, forKey: liveModelKey)
    }
}

/// The user's vocabulary: names and terms Whisper should spell correctly.
/// Edited in Settings; passed as the decoder prompt and used to correct
/// near-miss spellings afterwards.
nonisolated enum Glossary {
    static let key = "sttGlossary"

    static var terms: [String] {
        get {
            UserDefaults.standard.stringArray(forKey: key) ?? STTConfig.defaultGlossary
        }
        set {
            let cleaned = newValue
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            UserDefaults.standard.set(cleaned, forKey: key)
        }
    }

    /// The decoder prompt, e.g. "Zentrix, Orbilo, Priya, Rohan, Mumbai."
    static func promptText(_ terms: [String]) -> String? {
        terms.isEmpty ? nil : terms.joined(separator: ", ") + "."
    }
}
