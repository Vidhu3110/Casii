import SwiftUI
import UserNotifications

@main struct MyApp: App {
    init() {
        // All of these must happen before launch finishes: notification actions
        // tapped on the lock screen and the overnight task are delivered early.
        UNUserNotificationCenter.current().delegate = NotificationHandler.shared
        CommitmentScheduler.registerCategories()
        NightlyJob.register()
        AppEngine.shared.launch()
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
        }
    }
}
