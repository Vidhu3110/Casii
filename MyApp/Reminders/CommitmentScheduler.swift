import Foundation
import UserNotifications

/// Local notifications for commitments and listening state.
///
/// A new commitment arrives as an actionable notification (Confirm / Dismiss)
/// about two minutes after it was said. Confirmed ones get a reminder with a
/// Done action at the due time.
nonisolated struct CommitmentScheduler: Sendable {
    enum Category {
        static let suggestion = "COMMITMENT_SUGGESTION"
        static let reminder = "COMMITMENT_REMINDER"
        static let listening = "LISTENING_PAUSED"
    }

    enum Action {
        static let confirm = "CONFIRM"
        static let dismiss = "DISMISS"
        static let done = "DONE"
    }

    static let commitmentIDKey = "commitmentID"

    /// Unanswered suggestions are removed after this; the commitment stays
    /// in the app for review.
    static let suggestionLifetime: TimeInterval = 2 * 60 * 60

    private var center: UNUserNotificationCenter { .current() }

    static func registerCategories() {
        let confirm = UNNotificationAction(identifier: Action.confirm, title: String(localized: "Confirm"), options: [])
        let dismiss = UNNotificationAction(identifier: Action.dismiss, title: String(localized: "Dismiss"), options: [.destructive])
        let done = UNNotificationAction(identifier: Action.done, title: String(localized: "Done"), options: [])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: Category.suggestion, actions: [confirm, dismiss], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.reminder, actions: [done], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.listening, actions: [], intentIdentifiers: [])
        ])
    }

    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func isAuthorized() async -> Bool {
        let status = await center.notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional
    }

    // MARK: - Commitments

    func suggest(_ commitment: Commitment) async {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Did you promise this?")
        if AppSettings.privateNotifications {
            content.body = String(localized: "1 commitment to confirm")
        } else {
            content.body = commitment.text
            if let due = commitment.dueAt {
                content.subtitle = String(localized: "Due \(due.relativeDayDescription)")
            }
        }
        content.categoryIdentifier = Category.suggestion
        content.userInfo = [Self.commitmentIDKey: commitment.id.uuidString]
        content.threadIdentifier = "commitments"
        let request = UNNotificationRequest(identifier: Self.suggestionID(commitment.id), content: content, trigger: nil)
        try? await center.add(request)
        await removeExpiredSuggestions()
    }

    /// iOS has no expiry for delivered notifications, so this runs whenever
    /// the app gets time: on open, after each pipeline pass, and overnight.
    func removeExpiredSuggestions() async {
        let cutoff = Date.now.addingTimeInterval(-Self.suggestionLifetime)
        let expired = await center.deliveredNotifications()
            .filter { $0.request.content.categoryIdentifier == Category.suggestion && $0.date < cutoff }
            .map(\.request.identifier)
        if !expired.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: expired)
        }
    }

    func scheduleReminder(for commitment: Commitment) async {
        guard let due = commitment.dueAt, due > .now else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Reminder")
        content.body = commitment.text.isEmpty || AppSettings.privateNotifications
            ? String(localized: "A commitment is due.")
            : commitment.text
        content.sound = .default
        content.categoryIdentifier = Category.reminder
        content.userInfo = [Self.commitmentIDKey: commitment.id.uuidString]
        content.threadIdentifier = "commitments"
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(identifier: Self.reminderID(commitment.id), content: content, trigger: trigger)
        try? await center.add(request)
    }

    func cancelAll(for commitmentID: UUID) {
        let ids = [Self.suggestionID(commitmentID), Self.reminderID(commitmentID)]
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    func cancelSuggestion(for commitmentID: UUID) {
        center.removeDeliveredNotifications(withIdentifiers: [Self.suggestionID(commitmentID)])
    }

    // MARK: - Listening

    /// iOS won't start the microphone from the background, so a paused or
    /// interrupted session can only be resumed by opening the app.
    func notifyListeningStopped(_ message: String) async {
        let content = UNMutableNotificationContent()
        content.title = message
        content.body = String(localized: "Open the app to keep listening.")
        content.categoryIdentifier = Category.listening
        let request = UNNotificationRequest(identifier: "listening-stopped", content: content, trigger: nil)
        try? await center.add(request)
    }

    func scheduleResumeReminder(at date: Date) async {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Pause is over")
        content.body = String(localized: "Tap to resume listening.")
        content.categoryIdentifier = Category.listening
        let interval = max(date.timeIntervalSinceNow, 1)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        let request = UNNotificationRequest(identifier: "resume-listening", content: content, trigger: trigger)
        try? await center.add(request)
    }

    func cancelResumeReminder() {
        center.removePendingNotificationRequests(withIdentifiers: ["resume-listening"])
    }

    private static func suggestionID(_ id: UUID) -> String { "suggest-\(id.uuidString)" }
    private static func reminderID(_ id: UUID) -> String { "remind-\(id.uuidString)" }
}
