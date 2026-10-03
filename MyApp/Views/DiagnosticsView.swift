import SwiftUI

/// The device-test screen: raw chunks, their pipeline status and transcripts,
/// plus the conditions that decide whether work runs.
struct DiagnosticsView: View {
    var model: RecorderViewModel

    @State private var snapshot = DiagnosticsSnapshot()
    @State private var isRunningNightly = false
    @State private var liveModel = STTConfig.current.liveModel

    var body: some View {
        List {
            Section("Now") {
                LabeledContent("Capture", value: snapshot.isCapturing ? "Running" : "Stopped")
                LabeledContent("Speech engine", value: snapshot.engineName)
                LabeledContent("Processing", value: snapshot.blockingReason ?? "Allowed")
                if let until = snapshot.rateLimitedUntil {
                    LabeledContent("AI rate-limited until", value: until.formatted(date: .omitted, time: .shortened))
                }
                LabeledContent("Encryption", value: snapshot.protection)
                LabeledContent("Unsealed rows", value: "\(snapshot.plaintextRows)")
            }

            Section("Microphone") {
                if snapshot.capture.isEmpty {
                    Text("Listening hasn't been started on this build yet.")
                        .foregroundStyle(Theme.textSecondary)
                }
                ForEach(snapshot.capture, id: \.0) { name, value in
                    LabeledContent(name, value: value)
                        .font(.footnote)
                }
            }

            Section {
                Picker("Live model", selection: $liveModel) {
                    ForEach(STTModelChoice.allCases) { choice in
                        Text(choice.displayName).tag(choice)
                    }
                }
                .onChange(of: liveModel) { _, choice in
                    STTConfig.setLiveModel(choice)
                }
                ForEach(snapshot.modelReadiness, id: \.0) { name, ready in
                    LabeledContent(name, value: ready)
                        .font(.footnote)
                }
            } header: {
                Text("Speech to text")
            } footer: {
                Text("Switches the model for new chunks, for A/B comparison. Prime downloads in the background on Wi-Fi; until it's ready the bundled Swift model is used, and each chunk below shows which model it got.")
            }

            Section("Chunks") {
                ForEach(AudioChunk.Status.allCases, id: \.self) { status in
                    LabeledContent(status.rawValue.capitalized, value: "\(snapshot.counts[status] ?? 0)")
                }
            }

            Section {
                if snapshot.models.isEmpty {
                    Text("No model has run on this phone yet.")
                        .foregroundStyle(Theme.textSecondary)
                }
                ForEach(snapshot.models, id: \.model) { metrics in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(metrics.model)
                            .font(.subheadline.weight(.medium))
                        Text(Self.describe(metrics))
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            } header: {
                Text("Models")
            } footer: {
                Text("Seconds of compute per minute of audio. Under 60 is faster than real time. Memory is the app's peak footprint.")
            }

            if !model.isPreview {
                Section {
                    Button("Process pending now") {
                        AppEngine.shared.processNow()
                    }
                    Button("Retry failed chunks") {
                        _ = try? AppEngine.shared.database.retryFailedChunks()
                        AppEngine.shared.processNow()
                        Task { await refresh() }
                    }
                    .disabled((snapshot.counts[.failed] ?? 0) == 0)
                    Button(isRunningNightly ? "Running overnight pass…" : "Run overnight pass now") {
                        isRunningNightly = true
                        Task {
                            await AppEngine.shared.runNightly()
                            isRunningNightly = false
                            await refresh()
                        }
                    }
                    .disabled(isRunningNightly)
                } footer: {
                    Text("The overnight pass seals finished days and deletes old audio, as it would at night.")
                }
            }

            Section("Recent chunks") {
                if snapshot.recent.isEmpty {
                    Text("No chunks yet. Speak for a few seconds while listening.")
                        .foregroundStyle(Theme.textSecondary)
                }
                ForEach(snapshot.recent) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(row.chunk.startedAt, format: .dateTime.hour().minute().second())
                                .monospacedDigit()
                            Text("· \(Int(row.chunk.endedAt.timeIntervalSince(row.chunk.startedAt)))s")
                                .monospacedDigit()
                                .foregroundStyle(Theme.textSecondary)
                            Spacer()
                            Text(row.chunk.status.rawValue)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(row.chunk.status == .failed ? Theme.danger : Theme.textSecondary)
                        }
                        if let text = row.transcript, !text.isEmpty {
                            Text(text)
                                .font(.footnote)
                                .lineLimit(3)
                        }
                        if let stt = row.stt {
                            STTMetricsView(metrics: stt)
                        }
                        if let error = row.error, row.chunk.status == .failed || row.chunk.attempts > 0 {
                            Text(error)
                                .font(.caption.monospaced())
                                .foregroundStyle(Theme.danger)
                                .lineLimit(4)
                                .textSelection(.enabled)
                        }
                        if row.chunk.attempts > 0 {
                            Text("\(row.chunk.attempts) failed attempt(s)")
                                .font(.caption)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .font(.subheadline)
                }
            }
        }
        .themedList()
        .navigationTitle("Diagnostics")
        .refreshable { await refresh() }
        .task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private static func describe(_ metrics: ModelMetrics) -> String {
        var parts: [String] = []
        if let load = metrics.loadSeconds {
            parts.append("load \(load.formatted(.number.precision(.fractionLength(1))))s")
        }
        parts.append("peak \(Int(metrics.peakMemoryMB)) MB")
        if let perMinute = metrics.secondsPerMinute {
            parts.append("\(perMinute.formatted(.number.precision(.fractionLength(1)))) s/min over \(metrics.runs) runs")
        }
        return parts.joined(separator: " · ")
    }

    private func refresh() async {
        guard !model.isPreview else { return }
        snapshot = await DiagnosticsSnapshot.load(from: AppEngine.shared)
    }
}

struct DiagnosticsSnapshot {
    struct Row: Identifiable {
        let chunk: AudioChunk
        let transcript: String?
        var error: String?
        var stt: ChunkDiagnostics?
        var id: UUID { chunk.id }
    }

    var isCapturing = false
    var engineName = "—"
    var blockingReason: String?
    var rateLimitedUntil: Date?
    var protection = "—"
    var plaintextRows = 0
    var counts: [AudioChunk.Status: Int] = [:]
    var recent: [Row] = []
    var models: [ModelMetrics] = []
    var capture: [(String, String)] = []
    var modelReadiness: [(String, String)] = []

    @MainActor
    static func load(from engine: AppEngine) async -> DiagnosticsSnapshot {
        let database = engine.database
        var snapshot = DiagnosticsSnapshot()
        snapshot.isCapturing = engine.isCapturing
        snapshot.engineName = TranscriberProvider.isWhisperKitLinked ? "WhisperKit" : "Apple (en-IN)"
        snapshot.blockingReason = engine.powerGuard.blockingReason
        snapshot.rateLimitedUntil = await engine.pipeline.rateLimitedUntil
        snapshot.protection = engine.vault.protection.rawValue
        snapshot.plaintextRows = (try? database.plaintextRecordCount()) ?? 0
        snapshot.counts = (try? database.chunkStatusCounts()) ?? [:]
        snapshot.models = ModelMetricsStore.all()
        snapshot.capture = CaptureDiagnostics.current()
        let errors = (try? database.fetchChunkErrors()) ?? [:]
        let stt = (try? database.fetchChunkDiagnostics()) ?? [:]
        #if canImport(WhisperKit)
        snapshot.modelReadiness = STTModelChoice.allCases.map { choice in
            (choice.displayName, WhisperKitTranscriber.isReady(choice) ? "Ready" : "Not available")
        }
        #endif
        snapshot.recent = ((try? database.fetchRecentChunks(limit: 50)) ?? []).map { chunk in
            Row(chunk: chunk, transcript: (try? database.fetchTranscript(chunkId: chunk.id))?.text, error: errors[chunk.id], stt: stt[chunk.id])
        }
        return snapshot
    }
}

/// One chunk's speech-to-text numbers: what the gate measured, which model
/// decoded it, how confident it was, and what the filter dropped.
private struct STTMetricsView: View {
    let metrics: ChunkDiagnostics

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(measurements)
            if let model = metrics.modelVariant {
                Text(model)
            }
            if let decoding = decoding {
                Text(decoding)
            }
            if let gate = metrics.gateReason {
                Text("Gated: \(gate)")
                    .foregroundStyle(Theme.caution)
            }
            if let filter = metrics.filterSummary {
                Text("Filter: \(filter)")
                    .foregroundStyle(filter.contains("dropped") ? Theme.caution : Theme.textSecondary)
            }
        }
        .font(.caption.monospaced())
        .foregroundStyle(Theme.textSecondary)
        .textSelection(.enabled)
    }

    private var measurements: String {
        var parts: [String] = []
        if let ratio = metrics.voicedRatio { parts.append(String(format: "voiced %.0f%%", ratio * 100)) }
        if let seconds = metrics.voicedSeconds { parts.append(String(format: "%.1fs", seconds)) }
        if let rms = metrics.rms { parts.append(String(format: "rms %.4f", rms)) }
        return parts.isEmpty ? "no gate measurements (older chunk)" : parts.joined(separator: " · ")
    }

    private var decoding: String? {
        var parts: [String] = []
        if let value = metrics.avgLogprob { parts.append(String(format: "logprob %.2f", value)) }
        if let value = metrics.noSpeechProb { parts.append(String(format: "noSpeech %.2f", value)) }
        if let value = metrics.compressionRatio { parts.append(String(format: "compress %.2f", value)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

#Preview {
    NavigationStack {
        DiagnosticsView(model: RecorderViewModel())
    }
}
