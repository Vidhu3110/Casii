import Foundation
import UserNotifications

/// Handles Confirm / Dismiss / Done straight from a notification, so a
/// commitment can be confirmed from the lock screen without opening the app.
final class NotificationHandler: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationHandler()

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let action = response.actionIdentifier
        let raw = response.notification.request.content.userInfo[CommitmentScheduler.commitmentIDKey] as? String
        guard let raw, let id = UUID(uuidString: raw) else { return }

        switch action {
        case CommitmentScheduler.Action.confirm:
            await AppEngine.shared.confirmCommitment(id)
        case CommitmentScheduler.Action.dismiss:
            await AppEngine.shared.dismissCommitment(id)
        case CommitmentScheduler.Action.done:
            await AppEngine.shared.setCommitmentDone(id, done: true)
        default:
            break
        }
    }
}
