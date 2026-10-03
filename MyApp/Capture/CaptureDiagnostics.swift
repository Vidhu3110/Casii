import AVFoundation
import Foundation

/// What the microphone is actually doing, for the Diagnostics screen:
/// the last start attempt, the input route and format, and whether audio
/// and speech are arriving. Counters are flushed to UserDefaults every few
/// seconds from the audio thread, so they survive a crash and can be read
/// off the device.
nonisolated enum CaptureDiagnostics {
    private static let key = "captureDiagnostics"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var buffers = 0
    nonisolated(unsafe) private static var speechBuffers = 0
    nonisolated(unsafe) private static var peakLevel: Float = 0
    nonisolated(unsafe) private static var lastFlush = Date.distantPast
    nonisolated(unsafe) private static var lastSpeech: Date?

    static func recordStart(_ result: String) {
        let session = AVAudioSession.sharedInstance()
        let inputs = session.currentRoute.inputs.map { "\($0.portName) (\($0.portType.rawValue))" }.joined(separator: ", ")
        update([
            "lastStartAt": Date.now.formatted(date: .omitted, time: .standard),
            "lastStartResult": result,
            "route": inputs.isEmpty ? "no input" : inputs,
            "inputAvailable": session.isInputAvailable ? "yes" : "no"
        ])
        lock.withLock {
            buffers = 0
            speechBuffers = 0
            peakLevel = 0
        }
    }

    static func recordFormat(_ format: AVAudioFormat) {
        update(["format": "\(Int(format.sampleRate)) Hz, \(format.channelCount) ch"])
    }

    static func recordEvent(_ event: String) {
        update(["lastEvent": "\(Date.now.formatted(date: .omitted, time: .standard)) \(event)"])
    }

    /// Called from the audio tap for every buffer.
    static func recordBuffer(level: Float, isSpeech: Bool) {
        let snapshot: [String: String]? = lock.withLock {
            buffers += 1
            if isSpeech {
                speechBuffers += 1
                lastSpeech = .now
            }
            peakLevel = max(peakLevel, level)
            guard Date.now.timeIntervalSince(lastFlush) >= 5 else { return nil }
            lastFlush = .now
            let values = [
                "buffers": "\(buffers)",
                "speechBuffers": "\(speechBuffers)",
                "peakLevel": String(format: "%.4f", peakLevel),
                "lastBufferAt": Date.now.formatted(date: .omitted, time: .standard),
                "lastSpeechAt": lastSpeech?.formatted(date: .omitted, time: .standard) ?? "never"
            ]
            peakLevel = 0
            return values
        }
        if let snapshot { update(snapshot) }
    }

    static func current() -> [(String, String)] {
        let stored = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        let order = ["lastStartAt", "lastStartResult", "route", "inputAvailable", "format", "buffers", "speechBuffers", "peakLevel", "lastBufferAt", "lastSpeechAt", "lastEvent"]
        return order.compactMap { name in stored[name].map { (name, $0) } }
    }

    private static func update(_ values: [String: String]) {
        lock.withLock {
            var stored = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
            stored.merge(values) { _, new in new }
            UserDefaults.standard.set(stored, forKey: key)
        }
    }
}
