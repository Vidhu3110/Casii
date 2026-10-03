import SwiftUI

struct RootTabView: View {
    @State private var model = RecorderViewModel(engine: .shared)
    @AppStorage(AppSettings.Key.hasCompletedOnboarding) private var hasCompletedOnboarding = false
    /// The journal is empty right after onboarding, so it opens without
    /// asking for Face ID straight away; the next open is locked.
    @State private var justOnboarded = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if hasCompletedOnboarding {
                LockView(
                    startsUnlocked: justOnboarded,
                    onUnlock: {
                        AppEngine.shared.didUnlock()
                        model.appBecameActive()
                    },
                    onLock: { model.lockDown() },
                    onRecover: { text, replacesDeviceKey in
                        try await AppEngine.shared.unlock(withRecoveryKey: text, replaceDeviceKey: replacesDeviceKey)
                    },
                    onKeyUnavailable: { AppEngine.shared.resetDeviceKeyIfNothingSealed() }
                ) {
                    AppShell(model: model)
                }
            } else {
                // Nothing to protect yet, so onboarding isn't behind the lock.
                OnboardingView(model: model) {
                    justOnboarded = true
                    withAnimation(.smooth) {
                        hasCompletedOnboarding = true
                    }
                }
                .onAppear { model.appBecameActive() }
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard phase == .active else { return }
            Task { await AppEngine.shared.sealPastDays() }
        }
    }
}

#Preview {
    AppShell(model: RecorderViewModel())
}
