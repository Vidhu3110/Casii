#if canImport(WhisperKit)
import AVFoundation
import CoreML
import Foundation
import Network
import UIKit
import WhisperKit
import os

/// WhisperKit transcriber for romanized Hinglish.
///
/// Runs on CPU + Neural Engine: iOS revokes GPU access from backgrounded
/// apps but not the Neural Engine. The model comes from `STTConfig`:
/// Hindi2Hinglish Prime by default (downloaded once over Wi-Fi, in the
/// background), the bundled Hindi2Hinglish Swift while Prime isn't ready,
/// or a local drop-in folder for A/B tests.
///
/// After decoding, every segment goes through `HallucinationFilter`; dropped
/// segments never reach the transcript. Glossary terms are passed as the
/// decoder prompt and near-miss spellings corrected afterwards.
actor WhisperKitTranscriber: Transcriber {
    /// nil follows the live model in `STTConfig` (switchable at runtime);
    /// set for the overnight pass, which always uses Prime.
    private let fixedModel: STTModelChoice?
    private enum PipelineSlot { case primary, fallback }
    private var loaded: (model: STTModelChoice, pipeline: WhisperKit)?
    /// The NaN fallback (the bundled Swift model, ~140 MB), loaded on first need.
    private var fallbackLoaded: (model: STTModelChoice, pipeline: WhisperKit)?
    private static let logger = Logger(subsystem: "AllDayRecorder", category: "STT")

    init(model: STTModelChoice? = nil) {
        fixedModel = model
    }

    // MARK: - Model files

    static var modelsDirectory: URL {
        let dir = RecordingDatabase.directory.appendingPathComponent("Models", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        BackupExclusion.exclude(dir)
        return dir
    }

    static var primeFolder: URL {
        modelsDirectory
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent(STTConfig.primeRepo, isDirectory: true)
            .appendingPathComponent(STTConfig.primeVariant, isDirectory: true)
    }

    static var bundledSwiftFolder: URL? {
        Bundle.main.url(forResource: "HinglishLive", withExtension: "bundle")
    }

    static var localFolder: URL {
        TranscriptionQuality.small.localModelFolder
    }

    /// The folder holding a model's Core ML files, if it's ready to load.
    static func folder(for model: STTModelChoice) -> URL? {
        let folder: URL?
        switch model {
        case .hinglishPrime: folder = primeFolder
        case .hinglishSwift: folder = bundledSwiftFolder
        case .localFolder: folder = localFolder
        }
        guard let folder, hasModel(in: folder), hasTokenizer(in: folder) else { return nil }
        return folder
    }

    static func isReady(_ model: STTModelChoice) -> Bool {
        folder(for: model) != nil
    }

    private static func hasModel(in folder: URL) -> Bool {
        let fileManager = FileManager.default
        return ["AudioEncoder.mlmodelc", "TextDecoder.mlmodelc", "MelSpectrogram.mlmodelc"].allSatisfy {
            fileManager.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
    }

    /// WhisperKit loads a local tokenizer only if both files are present;
    /// otherwise it tries to download one, which fails offline.
    private static func hasTokenizer(in folder: URL) -> Bool {
        ["tokenizer.json", "tokenizer_config.json"].allSatisfy {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
    }

    // MARK: - Transcription

    /// One model's pass over a chunk, after the hallucination filter.
    private struct Decoded {
        var kept: [TranscriptionSegment]
        var all: [TranscriptionSegment]
        var dropReasons: [String]
        /// Time ranges of segments the decoder returned as NaN.
        var nanRanges: [ClosedRange<Float>]
    }

    func transcribe(_ chunk: URL) async throws -> TranscriptionOutput {
        let config = STTConfig.current
        let model = try resolveModel(config: config)
        let glossary = Glossary.terms
        var decoded = try await decode(chunk, with: model, slot: .primary, glossary: glossary, config: config)
        var variant = model.variantName

        // Prime occasionally decodes a stretch of real speech as "nan". Rather
        // than lose it, re-decode the chunk with the fallback model and take
        // its segments for exactly those stretches.
        if !decoded.nanRanges.isEmpty, let fallback = config.nanFallbackModel, fallback != model, Self.isReady(fallback) {
            let retry = try await decode(chunk, with: fallback, slot: .fallback, glossary: glossary, config: config)
            let recovered = retry.kept.filter { segment in
                let middle = (segment.start + segment.end) / 2
                return decoded.nanRanges.contains { $0.contains(middle) }
            }
            if !recovered.isEmpty {
                decoded.kept = (decoded.kept + recovered).sorted { $0.start < $1.start }
                variant += " + \(fallback.variantName) for \(recovered.count) NaN segment(s)"
                Self.logger.info("Recovered \(recovered.count, privacy: .public) segment(s) with the fallback model")
            }
        }

        let stats = STTChunkStats(
            modelVariant: variant,
            avgLogprob: Self.mean(decoded.all.map(\.avgLogprob)),
            maxNoSpeechProb: decoded.all.map(\.noSpeechProb).filter { !$0.isNaN }.max(),
            maxCompressionRatio: decoded.all.map(\.compressionRatio).filter { !$0.isNaN }.max(),
            filterSummary: decoded.all.isEmpty
                ? "no segments decoded"
                : "kept \(decoded.kept.count)/\(decoded.all.count)" + (decoded.dropReasons.isEmpty ? "" : "; dropped: " + decoded.dropReasons.joined(separator: ", "))
        )

        let corrector = GlossaryCorrector(terms: glossary, config: config)
        let rawText = TranscriptCleaner.clean(decoded.kept.map(\.text).joined(separator: " "))
        let dictionaryWords = config.glossarySkipsDictionaryWords
            ? await Self.dictionaryWords(among: corrector.candidates(in: rawText))
            : []
        var output = TranscriptionOutput(
            text: corrector.correct(rawText, keeping: dictionaryWords),
            language: "hi-Latn",
            model: model.transcriptModel,
            stats: stats
        )

        // One voice embedding per kept segment, for the speaker registry.
        if !output.text.isEmpty, let embedder = SpeakerRegistry.embedder,
           let samples = try? AudioProcessor.loadAudioAsFloatArray(fromPath: chunk.path) {
            output.segments = decoded.kept.compactMap { segment in
                let text = corrector.correct(TranscriptCleaner.clean(segment.text), keeping: dictionaryWords)
                guard !text.isEmpty else { return nil }
                let rate = Double(SpeakerEmbedder.sampleRate)
                let from = max(0, min(samples.count, Int(Double(segment.start) * rate)))
                let to = max(from, min(samples.count, Int(Double(segment.end) * rate)))
                return SpokenSegment(
                    id: UUID(),
                    text: text,
                    start: Double(segment.start),
                    end: Double(segment.end),
                    embedding: try? embedder.embed(samples[from..<to])
                )
            }
        }
        return output
    }

    private func decode(
        _ chunk: URL,
        with model: STTModelChoice,
        slot: PipelineSlot,
        glossary: [String],
        config: STTConfig
    ) async throws -> Decoded {
        let pipeline = try await loadedPipeline(model, slot: slot, config: config)
        // Prompt biasing only for models that tolerate it (see STTConfig).
        let prompt = config.glossaryPromptModels.contains(model) ? Glossary.promptText(glossary) : nil
        let options = DecodingOptions(
            task: .transcribe,
            language: config.language,
            temperature: 0,
            temperatureIncrementOnFallback: config.temperatureIncrementOnFallback,
            temperatureFallbackCount: config.temperatureFallbackCount,
            usePrefillPrompt: true,
            detectLanguage: false,
            // Without this the text carries "<|startoftranscript|>" and
            // "<|0.00|>" tokens.
            skipSpecialTokens: true,
            withoutTimestamps: config.withoutTimestamps,
            wordTimestamps: false,
            // The glossary only; never the previous chunk's output
            // (`conditionOnPreviousText` is false by construction).
            promptTokens: prompt.flatMap { pipeline.tokenizer?.encode(text: " " + $0) },
            suppressBlank: config.suppressBlank,
            compressionRatioThreshold: config.compressionRatioThreshold,
            logProbThreshold: config.logProbThreshold,
            noSpeechThreshold: config.noSpeechThreshold,
            chunkingStrategy: .vad
        )

        let started = ContinuousClock.now
        let (results, peakMB) = try await MemoryProbe.measurePeak {
            try await pipeline.transcribe(audioPath: chunk.path, decodeOptions: options)
        }
        let elapsed = started.duration(to: .now)
        ModelMetricsStore.recordRun(
            model: model.variantName,
            audioSeconds: Self.duration(of: chunk),
            computeSeconds: Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18,
            peakMemoryMB: peakMB
        )

        // Post-STT hallucination filter: dropped segments never reach the
        // transcript, diarization or the summarizer.
        let all = results.flatMap(\.segments)
        let filter = HallucinationFilter(config: config, promptText: prompt)
        var kept: [TranscriptionSegment] = []
        var reasons: [String] = []
        var nanRanges: [ClosedRange<Float>] = []
        for segment in all {
            if let reason = filter.dropReason(.init(
                text: segment.text,
                avgLogprob: segment.avgLogprob,
                noSpeechProb: segment.noSpeechProb,
                compressionRatio: segment.compressionRatio
            )) {
                reasons.append(reason)
                if reason.contains("NaN"), segment.end > segment.start {
                    nanRanges.append(segment.start...segment.end)
                }
            } else {
                kept.append(segment)
            }
        }
        if !reasons.isEmpty {
            Self.logger.info("Filtered \(reasons.count, privacy: .public) segment(s): \(reasons.joined(separator: ", "), privacy: .public)")
        }
        return Decoded(kept: kept, all: all, dropReasons: reasons, nanRanges: nanRanges)
    }

    /// The configured model if it's ready; for the live pipeline, the
    /// bundled Swift model while Prime is still downloading.
    private func resolveModel(config: STTConfig) throws -> STTModelChoice {
        let wanted = fixedModel ?? config.liveModel
        if Self.isReady(wanted) { return wanted }
        if wanted == .hinglishPrime {
            Self.startPrimeDownload()
        }
        guard fixedModel == nil, Self.isReady(.hinglishSwift) else {
            throw TranscriptionError.modelNotDownloaded
        }
        return .hinglishSwift
    }

    private static func mean(_ values: [Float]) -> Float? {
        let finite = values.filter { !$0.isNaN }
        return finite.isEmpty ? nil : finite.reduce(0, +) / Float(finite.count)
    }

    /// Lowercased words the English spell checker accepts.
    @MainActor
    private static func dictionaryWords(among words: Set<String>) -> Set<String> {
        guard !words.isEmpty else { return [] }
        let checker = UITextChecker()
        return words.filter { word in
            let range = NSRange(word.startIndex..., in: word)
            return checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: "en_US").location == NSNotFound
        }
    }

    private func loadedPipeline(_ model: STTModelChoice, slot: PipelineSlot, config: STTConfig) async throws -> WhisperKit {
        switch slot {
        case .primary:
            if let loaded, loaded.model == model { return loaded.pipeline }
            // One main model in memory: Prime alone is close to a gigabyte.
            loaded = nil
        case .fallback:
            if let fallbackLoaded, fallbackLoaded.model == model { return fallbackLoaded.pipeline }
            fallbackLoaded = nil
        }
        guard let folder = Self.folder(for: model) else { throw TranscriptionError.modelNotDownloaded }
        // Prime's 4-layer decoder runs on the CPU: on the Neural Engine its
        // fp16 activations can overflow into NaN. The encoder stays on the ANE.
        let decoderUnits: MLComputeUnits = config.cpuTextDecoderModels.contains(model) ? .cpuOnly : .cpuAndNeuralEngine

        let config = WhisperKitConfig(
            modelFolder: folder.path,
            // Tokenizer files sit next to the model; anything fetched must
            // land somewhere writable, never in the read-only app bundle.
            tokenizerFolder: Self.modelsDirectory,
            computeOptions: ModelComputeOptions(audioEncoderCompute: .cpuAndNeuralEngine, textDecoderCompute: decoderUnits),
            // Transcripts are private; keep them out of the device log.
            verbose: false,
            logLevel: .error,
            download: false
        )
        let started = ContinuousClock.now
        let (pipeline, peakMB) = try await MemoryProbe.measurePeak {
            try await WhisperKit(config)
        }
        let elapsed = started.duration(to: .now)
        ModelMetricsStore.recordLoad(
            model: model.variantName,
            seconds: Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18,
            memoryMB: peakMB
        )
        switch slot {
        case .primary: loaded = (model, pipeline)
        case .fallback: fallbackLoaded = (model, pipeline)
        }
        return pipeline
    }

    private static func duration(of url: URL) -> Double {
        guard let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate > 0 else { return 0 }
        return Double(file.length) / file.fileFormat.sampleRate
    }

    // MARK: - Prime download

    private static let downloadState = OSAllocatedUnfairLock(initialState: false)

    /// Downloads Prime (and its tokenizer) once, in the background, on
    /// unmetered Wi-Fi only. Transcription carries on with the bundled model.
    static func startPrimeDownload() {
        let alreadyRunning = downloadState.withLock { running -> Bool in
            defer { running = true }
            return running
        }
        guard !alreadyRunning else { return }
        Task.detached(priority: .utility) {
            defer { downloadState.withLock { $0 = false } }
            guard await isOnUnmeteredNetwork() else { return }
            do {
                let folder = try await WhisperKit.download(
                    variant: STTConfig.primeVariant,
                    downloadBase: modelsDirectory,
                    from: STTConfig.primeRepo
                )
                try await fetchPrimeTokenizer(into: folder)
                BackupExclusion.exclude(modelsDirectory)
                logger.info("Prime downloaded to \(folder.path, privacy: .public)")
            } catch {
                logger.error("Prime download failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// The Core ML repo ships no tokenizer; take it from the source model.
    private static func fetchPrimeTokenizer(into folder: URL) async throws {
        let base = "https://huggingface.co/Oriserve/Whisper-Hindi2Hinglish-Prime/resolve/main/"
        for name in ["tokenizer.json", "tokenizer_config.json", "config.json", "special_tokens_map.json", "added_tokens.json"] {
            let destination = folder.appendingPathComponent(name)
            guard !FileManager.default.fileExists(atPath: destination.path),
                  let url = URL(string: base + name) else { continue }
            let (data, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
            try data.write(to: destination, options: .atomic)
        }
    }

    private static func isOnUnmeteredNetwork() async -> Bool {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                monitor.cancel()
                continuation.resume(returning: path.status == .satisfied && !path.isExpensive && !path.isConstrained)
            }
            monitor.start(queue: DispatchQueue(label: "WhisperKitTranscriber.network"))
        }
    }
}
#endif
