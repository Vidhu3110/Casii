import AVFoundation
import os

enum CaptureError: Error, LocalizedError {
    case activationFailed
    case activationTimedOut
    case noInputAvailable
    case permissionDenied

    var errorDescription: String? {
        switch self {
        case .activationFailed: "The audio session couldn't start"
        case .activationTimedOut: "The audio session didn't respond"
        case .noInputAvailable: "No microphone input is available"
        case .permissionDenied: "Microphone access is off"
        }
    }
}

/// Owns the AVAudioEngine and session, taps the mic, feeds frames to the VAD,
/// and handles interruptions and route changes on its own.
nonisolated final class CaptureService: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let vad: VoiceActivityDetector
    private let chunkWriter: ChunkWriter
    private(set) var isRunning = false

    /// Called (on the main queue) when the session couldn't resume automatically.
    var onInterruptionNeedsAttention: (@Sendable (String) -> Void)?

    /// Called on the main queue when the input turns digitally silent (all
    /// zeros, usually another app holding the microphone) or recovers.
    var onSilentInputChanged: (@Sendable (Bool) -> Void)?
    /// When the last buffer with any signal at all arrived.
    private let lastSignalAt = OSAllocatedUnfairLock(initialState: Date.distantPast)
    private var reportedSilent = false

    /// Normalized 0–1 input level, about ten times a second, for the waveform.
    var onAudioLevel: (@Sendable (Double) -> Void)?
    private var lastLevelReport = Date.distantPast
    /// When the tap last delivered audio; the watchdog restarts a mic that
    /// has silently stopped.
    private let lastBufferAt = OSAllocatedUnfairLock(initialState: Date.distantPast)
    private var watchdog: Timer?

    init(vad: VoiceActivityDetector, chunkWriter: ChunkWriter) {
        self.vad = vad
        self.chunkWriter = chunkWriter
        observeNotifications()
    }

    /// The session setup for listening. Voice enrollment uses it too, so a
    /// voice is learned through the same microphone route and processing
    /// (mode `.default`, with its gain control) it will later be matched on.
    static func configureSession() throws {
        try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP, .allowBluetoothA2DP, .mixWithOthers])
    }

    func start() async throws {
        do {
            try Self.configureSession()
            try await activateSession()
            try installTapAndStart()
            isRunning = true
            lastBufferAt.withLock { $0 = .now }
            lastSignalAt.withLock { $0 = .now }
            startWatchdog()
            CaptureDiagnostics.recordStart("ok")
        } catch {
            CaptureDiagnostics.recordStart("failed: \(error.localizedDescription) [\((error as NSError).domain) \((error as NSError).code)]")
            throw error
        }
    }

    func stop() {
        isRunning = false
        watchdog?.invalidate()
        watchdog = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        chunkWriter.closeCurrentChunk()
        AVAudioSession.sharedInstance().deactivate { _, _ in }
    }

    /// Activates the session asynchronously; calling the synchronous
    /// `setActive` from the main thread can trigger a watchdog hang.
    private func activateSession() async throws {
        let resumed = OSAllocatedUnfairLock(initialState: false)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            // Exactly one of the completion handler or the timeout resumes.
            func finish(_ result: Result<Void, Error>) {
                let first = resumed.withLock { done -> Bool in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(with: result) }
            }
            AVAudioSession.sharedInstance().activate(options: []) { success, error in
                if let error {
                    finish(.failure(error))
                } else {
                    finish(success ? .success(()) : .failure(CaptureError.activationFailed))
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                finish(.failure(CaptureError.activationTimedOut))
            }
        }
    }

    private func installTapAndStart() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            // No valid input route (e.g. Simulator without a configured mic
            // input, or hardware still settling). Surface a clear error
            // instead of letting AVAudioEngine crash on an invalid format.
            throw CaptureError.noInputAvailable
        }
        input.removeTap(onBus: 0)
        CaptureDiagnostics.recordFormat(format)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.lastBufferAt.withLock { $0 = .now }
            if EnergyVAD.rms(of: buffer) > 0 {
                self.lastSignalAt.withLock { $0 = .now }
            }
            let isSpeech = self.vad.isSpeech(buffer)
            self.chunkWriter.process(buffer: buffer, isSpeech: isSpeech)
            self.reportLevel(of: buffer)
            CaptureDiagnostics.recordBuffer(level: EnergyVAD.rms(of: buffer), isSpeech: isSpeech)
        }
        engine.prepare()
        try engine.start()
    }

    private func reportLevel(of buffer: AVAudioPCMBuffer) {
        let now = Date.now
        guard now.timeIntervalSince(lastLevelReport) >= 0.1, let onAudioLevel else { return }
        lastLevelReport = now
        // Map roughly -50 dBFS…-10 dBFS onto 0…1.
        let rms = max(EnergyVAD.rms(of: buffer), 0.000_01)
        let decibels = 20 * log10(Double(rms))
        onAudioLevel(min(max((decibels + 50) / 40, 0), 1))
    }

    /// No audio for 10 seconds while we should be listening means the engine
    /// stopped behind our back (route or configuration change, a call, Siri).
    private func startWatchdog() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.watchdog?.invalidate()
            self.watchdog = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
                guard let self, self.isRunning else { return }
                self.checkForSilentInput()
                let silentFor = Date.now.timeIntervalSince(self.lastBufferAt.withLock { $0 })
                guard silentFor > 10 else { return }
                CaptureDiagnostics.recordEvent("no audio for \(Int(silentFor))s, restarting")
                self.lastBufferAt.withLock { $0 = .now }
                Task { await self.attemptResume() }
            }
        }
    }

    /// A real microphone never delivers exact zeros, even in a silent room.
    /// Ten seconds of them means iOS is withholding the mic, usually because
    /// another app is recording.
    private func checkForSilentInput() {
        let zeroFor = Date.now.timeIntervalSince(lastSignalAt.withLock { $0 })
        let silent = zeroFor > 10
        guard silent != reportedSilent else { return }
        reportedSilent = silent
        let muted = AVAudioApplication.shared.isInputMuted
        let otherAudio = AVAudioSession.sharedInstance().isOtherAudioPlaying
        CaptureDiagnostics.recordEvent(silent
            ? "input is all zeros (muted: \(muted), other audio: \(otherAudio))"
            : "input has signal again")
        onSilentInputChanged?(silent)
    }

    private func observeNotifications() {
        // iOS 27 lifecycle: the session went inactive, then the system says
        // whether to resume.
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.didBecomeInactiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isRunning else { return }
            CaptureDiagnostics.recordEvent("session became inactive")
            self.chunkWriter.closeCurrentChunk()
        }
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.resumptionRecommendationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self, self.isRunning else { return }
            let context = note.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext
            let shouldResume = context?.recommendation != .shouldNotResume
            CaptureDiagnostics.recordEvent("resumption recommended: \(shouldResume)")
            if shouldResume {
                Task { await self.attemptResume() }
            } else {
                self.onInterruptionNeedsAttention?("Recording paused, tap to resume.")
            }
        }
        // The engine stops itself when the hardware configuration changes.
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isRunning else { return }
            CaptureDiagnostics.recordEvent("engine configuration changed")
            Task { await self.attemptResume() }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.handleInterruption(note)
        }
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.handleRouteChange(note)
        }
    }

    private func handleInterruption(_ note: Notification) {
        guard isRunning,
              let info = note.userInfo,
              let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }

        CaptureDiagnostics.recordEvent("interruption \(type == .began ? "began" : "ended")")
        switch type {
        case .began:
            chunkWriter.closeCurrentChunk()
        case .ended:
            let optionsValue = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            if options.contains(.shouldResume) {
                Task { await self.attemptResume() }
            } else {
                onInterruptionNeedsAttention?("Recording paused, tap to resume.")
            }
        @unknown default:
            break
        }
    }

    private func handleRouteChange(_ note: Notification) {
        guard isRunning,
              let info = note.userInfo,
              let reasonValue = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else { return }

        CaptureDiagnostics.recordEvent("route change \(reason.rawValue)")
        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable, .categoryChange:
            Task { await self.attemptResume() }
        default:
            break
        }
    }

    /// Restarts the engine with a fresh tap, used after an interruption ends
    /// or the input route changes (e.g. AirPods connect/disconnect).
    private func attemptResume() async {
        do {
            if engine.isRunning {
                engine.stop()
            }
            try await activateSession()
            try installTapAndStart()
        } catch {
            CaptureDiagnostics.recordEvent("resume failed: \(error.localizedDescription)")
            onInterruptionNeedsAttention?("Recording paused, tap to resume.")
        }
    }
}
