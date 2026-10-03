import AVFoundation
import Observation

/// Records a short voice sample for enrollment or a recognition test. Audio
/// stays in memory as 16 kHz mono samples and is discarded once used; it is
/// never written to disk.
@MainActor
@Observable
final class EnrollmentRecorder {
    enum Phase: Equatable {
        case idle
        case recording
        case finished
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var elapsed: TimeInterval = 0
    private(set) var level: Double = 0
    let duration: TimeInterval

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let buffer = SampleBuffer()
    @ObservationIgnored private var timer: Task<Void, Never>?

    init(duration: TimeInterval = STTConfig.current.enrollmentDuration) {
        self.duration = duration
    }

    var progress: Double { min(elapsed / duration, 1) }
    var samples: [Float] { buffer.samples }

    func start() async {
        guard phase != .recording else { return }
        var granted = AVAudioApplication.shared.recordPermission == .granted
        if !granted {
            granted = await AVAudioApplication.requestRecordPermission()
        }
        guard granted else {
            phase = .failed(String(localized: "Microphone access is off. Turn it on in Settings."))
            return
        }
        do {
            // Same route and processing as live listening. `.measurement`
            // turns off the gain control and processing that the `.default`
            // audio it's matched against all day goes through.
            try CaptureService.configureSession()
            try await activate(AVAudioSession.sharedInstance())
            try installTap()
            try engine.start()
        } catch {
            phase = .failed(String(localized: "Couldn't start recording: \(error.localizedDescription)"))
            return
        }
        buffer.reset()
        elapsed = 0
        phase = .recording
        let started = Date.now
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self else { return }
                self.elapsed = Date.now.timeIntervalSince(started)
                self.level = self.buffer.recentLevel
                if self.elapsed >= self.duration {
                    self.finish()
                    return
                }
            }
        }
    }

    func finish() {
        guard phase == .recording else { return }
        stopEngine()
        phase = .finished
    }

    func cancel() {
        stopEngine()
        buffer.reset()
        phase = .idle
        elapsed = 0
    }

    private func stopEngine() {
        timer?.cancel()
        timer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        level = 0
        AVAudioSession.sharedInstance().deactivate { _, _ in }
    }

    private func installTap() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeakerEmbedder.sampleRate), channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: target) else {
            throw CaptureError.noInputAvailable
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: format, block: Self.tapBlock(from: format, to: target, converter: converter, into: buffer))
    }

    /// Runs on the audio thread, so it must not inherit main-actor isolation.
    nonisolated private static func tapBlock(
        from format: AVAudioFormat,
        to target: AVAudioFormat,
        converter: AVAudioConverter,
        into buffer: SampleBuffer
    ) -> AVAudioNodeTapBlock {
        { pcm, _ in
            let capacity = AVAudioFrameCount(Double(pcm.frameLength) * target.sampleRate / format.sampleRate) + 16
            guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var supplied = false
            converter.convert(to: converted, error: nil) { _, status in
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return pcm
            }
            guard let channel = converted.floatChannelData?[0], converted.frameLength > 0 else { return }
            buffer.append(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)))
        }
    }

    private func activate(_ session: AVAudioSession) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.activate(options: []) { success, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(with: success ? .success(()) : .failure(CaptureError.activationFailed))
                }
            }
        }
    }
}

/// Thread-safe sample store written from the audio tap.
nonisolated private final class SampleBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Float] = []
    private var lastLevel: Double = 0

    func append(_ samples: UnsafeBufferPointer<Float>) {
        let rms = (samples.reduce(0) { $0 + $1 * $1 } / Float(max(samples.count, 1))).squareRoot()
        lock.withLock {
            storage.append(contentsOf: samples)
            lastLevel = min(max((20 * log10(Double(max(rms, 0.000_01))) + 50) / 40, 0), 1)
        }
    }

    func reset() {
        lock.withLock {
            storage.removeAll(keepingCapacity: true)
            lastLevel = 0
        }
    }

    var samples: [Float] { lock.withLock { storage } }
    var recentLevel: Double { lock.withLock { lastLevel } }
}
