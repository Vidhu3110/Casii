import AVFoundation

nonisolated protocol VoiceActivityDetector {
    func isSpeech(_ frame: AVAudioPCMBuffer) -> Bool
}
