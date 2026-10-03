import AVFoundation
import Foundation

/// Owns the whole engine: capture, chunking, the live pipeline, the overnight
/// job, notifications and the vault. One shared instance, so the UI, the
/// notification actions and the background task all talk to the same thing.
@MainActor
final class AppEngine {
    static let shared = AppEngine()

    let vault: Vault
    let database: RecordingDatabase
    let powerGuard = PowerGuard()
    let scheduler = CommitmentScheduler()
    let summarizer: Summarizer = FoundationModelsSummarizer()
    let pipeline: LivePipeline
    let speakerRegistry: SpeakerRegistry

    private let chunkWriter: ChunkWriter
    private let capture: CaptureService
    private var didLaunch = false

    /// Fired on the main actor whenever stored data changes.
    var onDataChanged: (() -> Void)?
    /// Live 0–1 input level while capturing.
    var onAudioLevel: ((Double) -> Void)?
    /// Capture stopped on its own (interruption that couldn't resume).
    var onCaptureStopped: ((String) -> Void)?
    /// The microphone is running but delivering silence (another app has it).
    var onSilentInputChanged: ((Bool) -> Void)?

    private init() {
        let vault = Vault.shared
        vault.prepare()
        let database = RecordingDatabase(vault: vault)
        let chunkWriter = ChunkWriter(database: database)
        let speakerRegistry = SpeakerRegistry(database: database, vault: vault)
        let pipeline = LivePipeline(
            database: database,
            summarizer: summarizer,
            scheduler: scheduler,
            powerGuard: powerGuard,
            transcriber: TranscriberProvider.live(),
            registry: speakerRegistry
        )
        self.vault = vault
        self.database = database
        self.chunkWriter = chunkWriter
        self.pipeline = pipeline
        self.speakerRegistry = speakerRegistry
        self.capture = CaptureService(vad: EnergyVAD(), chunkWriter: chunkWriter)

        chunkWriter.onChunkClosed = {
            Task { await pipeline.kick() }
        }
        powerGuard.onChange = {
            Task { await pipeline.kick() }
        }
        capture.onAudioLevel = { level in
            Task { @MainActor in AppEngine.shared.onAudioLevel?(level) }
        }
        capture.onSilentInputChanged = { silent in
            Task { @MainActor in AppEngine.shared.onSilentInputChanged?(silent) }
        }
        capture.onInterruptionNeedsAttention = { message in
            Task { @MainActor in AppEngine.shared.handleCaptureStopped(message) }
        }
        Task {
            await pipeline.setOnChange {
                Task { @MainActor in AppEngine.shared.onDataChanged?() }
            }
        }
    }

    func launch() {
        guard !didLaunch else { return }
        didLaunch = true
        BackupExclusion.applyToAppData()
        try? database.recoverInterruptedChunks()
        powerGuard.start()
        #if canImport(WhisperKit)
        // Fetch Prime in the background (Wi-Fi only) so it's ready to take
        // over from the bundled model.
        if !WhisperKitTranscriber.isReady(.hinglishPrime) {
            WhisperKitTranscriber.startPrimeDownload()
        }
        #endif
        Task { await pipeline.kick() }
        NightlyJob.schedule()
    }

    // MARK: - Capture

    var isCapturing: Bool { capture.isRunning }

    func startCapture() async throws {
        var granted = AVAudioApplication.shared.recordPermission == .granted
        if !granted {
            granted = await AVAudioApplication.requestRecordPermission()
        }
        guard granted else { throw CaptureError.permissionDenied }
        try await capture.start()
    }

    func stopCapture() {
        capture.stop()
    }

    private func handleCaptureStopped(_ message: String) {
        capture.stop()
        onCaptureStopped?(message)
        Task { await scheduler.notifyListeningStopped(message) }
    }

    // MARK: - Batch work

    private var nightlyJob: NightlyJob {
        NightlyJob(database: database, pipeline: pipeline, summarizer: summarizer, vault: vault, registry: speakerRegistry)
    }

    func runNightly() async {
        await nightlyJob.run(retranscribe: true)
        NightlyJob.schedule()
        onDataChanged?()
    }

    /// The overnight pass minus re-transcription, for when the app opens.
    func runForegroundCatchUp() async {
        await nightlyJob.run(retranscribe: false)
        onDataChanged?()
    }

    func processNow() {
        Task { await pipeline.kick() }
    }

    /// Runs on every app open, before anything else: no finished day should
    /// stay in plaintext just because the overnight task never ran.
    func sealPastDays() async {
        await scheduler.removeExpiredSuggestions()
        let job = SealJob(database: database, vault: vault)
        await Task.detached(priority: .userInitiated) {
            _ = job.sealFinishedDays()
        }.value
    }

    // MARK: - Recovery key

    private var recovery: RecoveryService {
        RecoveryService(database: database, vault: vault)
    }

    var hasRecoveryKey: Bool { vault.hasRecoveryKey }

    /// Creates (or replaces) the recovery key; the result is shown once.
    func installNewRecoveryKey() async -> RecoveryKey {
        let recovery = recovery
        return await Task.detached(priority: .userInitiated) {
            recovery.installNewRecoveryKey()
        }.value
    }

    /// After Face ID unlocks, wraps any day key sealed before the recovery
    /// key existed.
    func didUnlock() {
        let recovery = recovery
        Task.detached(priority: .utility) {
            recovery.wrapMissingDayKeys()
        }
    }

    /// When the device key stops working but no day has been sealed yet,
    /// there is nothing for the recovery key to rescue: make a new key.
    func resetDeviceKeyIfNothingSealed() -> Bool {
        guard let batches = try? database.fetchBatchIds(), batches.isEmpty else { return false }
        vault.replaceDeviceKey()
        return true
    }

    func unlock(withRecoveryKey text: String, replaceDeviceKey: Bool) async throws {
        let recovery = recovery
        try await Task.detached(priority: .userInitiated) {
            _ = try recovery.unlock(with: text, replaceDeviceKey: replaceDeviceKey)
        }.value
    }

    // MARK: - Voices

    func speakerProfiles() -> [SpeakerProfile] {
        speakerRegistry.profiles()
    }

    /// Returns how many of today's Unknown lines now match the new voice.
    func enrollVoice(name: String, isOwner: Bool, samples: [Float]) async throws -> Int {
        let registry = speakerRegistry
        let enrollment = try await Task.detached(priority: .userInitiated) {
            try registry.enroll(name: name, isOwner: isOwner, samples: samples)
        }.value
        onDataChanged?()
        return enrollment.relabelled
    }

    func checkVoice(samples: [Float]) async throws -> SpeakerRegistry.VoiceCheck {
        let registry = speakerRegistry
        return try await Task.detached(priority: .userInitiated) {
            try registry.check(samples: samples)
        }.value
    }

    func renameSpeaker(_ id: UUID, to name: String) {
        try? speakerRegistry.rename(id, to: name)
        onDataChanged?()
    }

    func deleteSpeaker(_ id: UUID) {
        try? speakerRegistry.delete(id)
        onDataChanged?()
    }

    /// Returns how many other Unknown segments from that day were relabelled.
    func assignSpeaker(segment: UUID, to target: SpeakerRegistry.AssignmentTarget) async throws -> Int {
        let registry = speakerRegistry
        let relabelled = try await Task.detached(priority: .userInitiated) {
            try registry.assign(segment: segment, to: target)
        }.value
        onDataChanged?()
        return relabelled
    }

    // MARK: - Commitments

    func confirmCommitment(_ id: UUID) async {
        try? database.updateCommitmentStatus(id: id, status: .confirmed)
        scheduler.cancelSuggestion(for: id)
        if let commitment = try? database.fetchCommitment(id: id) {
            await scheduler.scheduleReminder(for: commitment)
        }
        onDataChanged?()
    }

    func dismissCommitment(_ id: UUID) {
        try? database.updateCommitmentStatus(id: id, status: .dismissed)
        scheduler.cancelAll(for: id)
        onDataChanged?()
    }

    func setCommitmentDone(_ id: UUID, done: Bool) async {
        try? database.updateCommitmentStatus(id: id, status: done ? .done : .confirmed)
        scheduler.cancelAll(for: id)
        if !done, let commitment = try? database.fetchCommitment(id: id) {
            await scheduler.scheduleReminder(for: commitment)
        }
        onDataChanged?()
    }

    func deleteCommitment(_ id: UUID) {
        try? database.deleteCommitment(id: id)
        scheduler.cancelAll(for: id)
        onDataChanged?()
    }

    func updateDueDate(_ id: UUID, to date: Date?) async {
        try? database.updateCommitmentDueDate(id: id, dueAt: date)
        if let commitment = try? database.fetchCommitment(id: id), commitment.status == .confirmed {
            scheduler.cancelAll(for: id)
            await scheduler.scheduleReminder(for: commitment)
        }
        onDataChanged?()
    }
}
