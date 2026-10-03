import Foundation

nonisolated struct TranscriptionOutput: Sendable {
    let text: String
    let language: String
    let model: Transcript.Model
    /// The kept segments in order, each with its voice embedding, for
    /// matching against the speaker registry. Empty if no embedder.
    var segments: [SpokenSegment] = []
    /// Decoder confidence and filter results, for Diagnostics.
    var stats: STTChunkStats?
}

/// Per-chunk speech-to-text numbers, stored without any transcript text.
nonisolated struct STTChunkStats: Sendable {
    var modelVariant: String
    /// Mean over all decoded segments, before filtering.
    var avgLogprob: Float?
    var maxNoSpeechProb: Float?
    var maxCompressionRatio: Float?
    /// e.g. "kept 2/4; dropped: blocklist "[Music]", avgLogprob -1.31"
    var filterSummary: String?
}

/// Everything Diagnostics shows about one chunk's trip through STT.
nonisolated struct ChunkDiagnostics: Sendable {
    var voicedSeconds: Double?
    var voicedRatio: Double?
    var rms: Double?
    var gateReason: String?
    var modelVariant: String?
    var avgLogprob: Double?
    var noSpeechProb: Double?
    var compressionRatio: Double?
    var filterSummary: String?
}

nonisolated enum TranscriptionError: Error {
    case unsupportedLocale
    case modelNotDownloaded
    case emptyAudio
}

nonisolated protocol Transcriber: Sendable {
    func transcribe(_ chunk: URL) async throws -> TranscriptionOutput
}

/// The overnight setting from the Settings sheet. Model files, language and
/// decoding thresholds live in `STTConfig`.
nonisolated enum TranscriptionQuality: String, CaseIterable, Identifiable, Sendable {
    case small
    case accurate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: String(localized: "Small")
        case .accurate: String(localized: "Accurate")
        }
    }

    var detail: String {
        switch self {
        case .small: String(localized: "Hindi2Hinglish Swift, about 140 MB, built into the app. Runs all day.")
        case .accurate: String(localized: "Hindi2Hinglish Prime, about 889 MB. Used for the overnight pass.")
        }
    }

    /// A converted model dropped in here (via Finder file sharing) replaces
    /// the downloaded one. Include `tokenizer.json` so it loads offline.
    var localModelFolder: URL {
        URL.documentsDirectory
            .appendingPathComponent("LocalModels", isDirectory: true)
            .appendingPathComponent(rawValue, isDirectory: true)
    }

    var hasLocalModel: Bool {
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: localModelFolder.path)) ?? []
        return contents.contains { $0.hasSuffix(".mlmodelc") }
    }
}
