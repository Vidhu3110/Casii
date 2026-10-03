import Foundation

/// Keys and defaults for the Settings sheet. Views bind through @AppStorage;
/// the engine reads the same values here.
nonisolated enum AppSettings {
    enum Key {
        static let transcriptionQuality = "transcriptionQuality"
        static let audioRetentionDays = "audioRetentionDays"
        static let wantsListening = "wantsListening"
        static let pauseUntil = "pauseUntil"
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let privateNotifications = "privateNotifications"
    }

    /// Notifications say "1 commitment to confirm" instead of what was said.
    static var privateNotifications: Bool {
        UserDefaults.standard.bool(forKey: Key.privateNotifications)
    }

    static let retentionChoices = [1, 7, 30]

    static var transcriptionQuality: TranscriptionQuality {
        UserDefaults.standard.string(forKey: Key.transcriptionQuality).flatMap(TranscriptionQuality.init(rawValue:)) ?? .accurate
    }

    static var audioRetentionDays: Int {
        let stored = UserDefaults.standard.integer(forKey: Key.audioRetentionDays)
        return retentionChoices.contains(stored) ? stored : 7
    }
}
