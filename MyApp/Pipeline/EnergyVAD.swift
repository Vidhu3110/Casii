import AVFoundation

/// Energy-based voice activity detection with an adaptive noise floor.
/// A frame counts as speech when it is clearly louder than the room's recent
/// background level. Stand-in until the Silero Core ML model is added.
///
/// The floor is the quietest level of the last few seconds (minimum
/// statistics), not an average of "non-speech" frames. Averaging fed the
/// soft parts of speech into the floor, which raised the threshold, which
/// made more speech "non-speech": on a long monologue in testing the detector
/// heard speech for 24 s and then almost nothing, and every later chunk was
/// gated and deleted. Speech always has pauses within a few seconds, so the
/// minimum stays at the room's level while a sustained hum still lifts it.
nonisolated final class EnergyVAD: VoiceActivityDetector, @unchecked Sendable {
    /// How far back the quietest level is taken from.
    static let floorWindow: TimeInterval = 5
    /// Frames this soon after speech still count as speech: the dips
    /// between syllables and words.
    static let hangover: TimeInterval = 0.3
    /// The floor never rises past this, so the threshold stays reachable by
    /// speech near the phone even in a loud room.
    static let maxNoiseFloor: Float = 0.02

    private let lock = NSLock()
    private var noiseFloor: Float = 0.005
    private var recentLevels: [(level: Float, duration: TimeInterval)] = []
    private var recentDuration: TimeInterval = 0
    private var sinceSpeech: TimeInterval = .infinity
    private let minimumThreshold = STTConfig.current.vadMinimumRMS
    private let floorMultiplier = STTConfig.current.vadFloorMultiplier

    func isSpeech(_ frame: AVAudioPCMBuffer) -> Bool {
        let level = Self.rms(of: frame)
        let duration = frame.format.sampleRate > 0 ? Double(frame.frameLength) / frame.format.sampleRate : 0
        return lock.withLock { classify(level: level, duration: duration) }
    }

    /// The decision for one frame's RMS level; separate from the buffer
    /// handling so it can be tested on plain numbers.
    func classify(level: Float, duration: TimeInterval) -> Bool {
        recentLevels.append((level, duration))
        recentDuration += duration
        while recentDuration > Self.floorWindow, recentLevels.count > 1 {
            recentDuration -= recentLevels.removeFirst().duration
        }
        let quietest = recentLevels.map(\.level).min() ?? level
        // Falls quickly to a quieter room, rises slowly to a louder one.
        let rate: Float = quietest < noiseFloor ? 0.3 : 0.05
        noiseFloor = min(Self.maxNoiseFloor, noiseFloor + (quietest - noiseFloor) * rate)

        let threshold = max(minimumThreshold, noiseFloor * floorMultiplier)
        if level > threshold {
            sinceSpeech = 0
            return true
        }
        sinceSpeech += duration
        return sinceSpeech <= Self.hangover
    }

    static func rms(of frame: AVAudioPCMBuffer) -> Float {
        guard let data = frame.floatChannelData, frame.frameLength > 0 else { return 0 }
        let channelCount = Int(frame.format.channelCount)
        let frameLength = Int(frame.frameLength)
        var sumSquares: Float = 0
        for channel in 0..<channelCount {
            let samples = data[channel]
            for i in 0..<frameLength {
                sumSquares += samples[i] * samples[i]
            }
        }
        return sqrt(sumSquares / Float(frameLength * channelCount))
    }
}
