import Foundation

/// Picks the transcription engine. WhisperKit (romanized Hinglish) when the
/// package is linked; Apple's SpeechTranscriber (en_IN) otherwise.
nonisolated enum TranscriberProvider {
    static var isWhisperKitLinked: Bool {
        #if canImport(WhisperKit)
        true
        #else
        false
        #endif
    }

    /// Follows `STTConfig.liveModel` (Hindi2Hinglish Prime by default).
    static func live() -> Transcriber {
        #if canImport(WhisperKit)
        return WhisperKitTranscriber()
        #else
        return SpeechTranscriberService()
        #endif
    }

    /// The overnight pass uses the user's chosen quality, or nil when there is
    /// nothing better than the live engine to re-run with.
    static func overnight(quality: TranscriptionQuality) -> Transcriber? {
        #if canImport(WhisperKit)
        return quality == .accurate ? WhisperKitTranscriber(model: .hinglishPrime) : nil
        #else
        return nil
        #endif
    }
}
