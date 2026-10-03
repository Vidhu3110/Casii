import AVFoundation

/// Energy-based voice activity detection with an adaptive noise floor.
/// A frame counts as speech when it is clearly louder than the room's recent
/// background level. Stand-in until the Silero Core ML model is added.
nonisolated final class EnergyVAD: VoiceActivityDetector, @unchecked Sendable {
    private let lock = NSLock()
    private var noiseFloor: Float = 0.005
    private let minimumThreshold = STTConfig.current.vadMinimumRMS
    private let floorMultiplier = STTConfig.current.vadFloorMultiplier

    func isSpeech(_ frame: AVAudioPCMBuffer) -> Bool {
        let level = Self.rms(of: frame)
        return lock.withLock {
            let threshold = max(minimumThreshold, noiseFloor * floorMultiplier)
            let speech = level > threshold
            if !speech {
                // Track the background slowly so a sustained hum doesn't count as speech.
                noiseFloor = noiseFloor * 0.98 + level * 0.02
            }
            return speech
        }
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
