import AVFoundation
import Speech

/// Apple's on-device SpeechTranscriber. The fallback engine: fine for
/// English-only speech (en_IN), but it can't produce romanized Hinglish.
nonisolated final class SpeechTranscriberService: Transcriber {
    func transcribe(_ chunk: URL) async throws -> TranscriptionOutput {
        let preferred = Locale(identifier: "en_IN")
        let resolved = await SpeechTranscriber.supportedLocale(equivalentTo: preferred)
        let fallback = await SpeechTranscriber.supportedLocale(equivalentTo: .current)
        guard let locale = resolved ?? fallback else {
            throw TranscriptionError.unsupportedLocale
        }

        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let installationRequest = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await installationRequest.downloadAndInstall()
        }

        let audioFile = try AVAudioFile(forReading: chunk)
        guard audioFile.length > 0 else { throw TranscriptionError.emptyAudio }
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        let collector = Task {
            var text = ""
            for try await result in transcriber.results {
                text += String(result.text.characters)
            }
            return text
        }

        if let lastSample = try await analyzer.analyzeSequence(from: audioFile) {
            try await analyzer.finalizeAndFinish(through: lastSample)
        } else {
            await analyzer.cancelAndFinishNow()
        }

        let text = try await collector.value.trimmingCharacters(in: .whitespacesAndNewlines)
        return TranscriptionOutput(text: text, language: locale.identifier(.bcp47), model: .apple)
    }
}
