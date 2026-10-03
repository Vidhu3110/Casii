import SwiftUI

/// Shown on every app open, including returning from the background.
/// Face ID unlocks both the screen and the Vault's device key. There is no
/// passcode fallback; when Face ID can't get in, the recovery key can.
struct LockView<Content: View>: View {
    private let content: Content
    private let usesRealAuthentication: Bool
    private let onUnlock: () -> Void
    private let onLock: () -> Void
    private let onRecover: (String, Bool) async throws -> Void
    private let onKeyUnavailable: () -> Bool

    @State private var isUnlocked: Bool
    @State private var isAuthenticating = false
    @State private var message: LocalizedStringKey?
    @State private var failedAttempts = 0
    @State private var offersRecovery = false
    @State private var recoveryReplacesDeviceKey = false
    @State private var isEnteringRecoveryKey = false
    /// Face ID is asked for once automatically each time the app opens;
    /// after a cancel or failure the user taps the button to retry.
    @State private var hasAutoPrompted = false
    @State private var failureDetail: String?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// Face ID failures before the recovery key is offered.
    private static var attemptsBeforeRecovery: Int { 2 }

    init(
        usesRealAuthentication: Bool = true,
        startsUnlocked: Bool = false,
        onUnlock: @escaping () -> Void = {},
        onLock: @escaping () -> Void = {},
        onRecover: @escaping (String, Bool) async throws -> Void = { _, _ in },
        onKeyUnavailable: @escaping () -> Bool = { false },
        @ViewBuilder content: () -> Content
    ) {
        self.usesRealAuthentication = usesRealAuthentication
        self.onUnlock = onUnlock
        self.onLock = onLock
        self.onRecover = onRecover
        self.onKeyUnavailable = onKeyUnavailable
        self.content = content()
        _isUnlocked = State(initialValue: startsUnlocked)
    }

    var body: some View {
        content
            .blur(radius: isCovered ? 30 : 0, opaque: true)
            .allowsHitTesting(!isCovered)
            .accessibilityHidden(isCovered)
            .overlay {
                if !isUnlocked {
                    lockOverlay
                        .transition(.opacity)
                } else if scenePhase != .active {
                    // Hides content from the app-switcher snapshot.
                    privacyCover
                }
            }
            .animation(.smooth(duration: 0.35), value: isUnlocked)
            .animation(.smooth, value: offersRecovery)
            .sensoryFeedback(.success, trigger: isUnlocked) { _, unlocked in unlocked }
            .sensoryFeedback(.error, trigger: failedAttempts)
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .background {
                    hasAutoPrompted = false
                    if isUnlocked {
                        isUnlocked = false
                        message = nil
                        failureDetail = nil
                        failedAttempts = 0
                        offersRecovery = false
                        Vault.shared.lockNow()
                        onLock()
                    }
                } else if phase == .active, !isUnlocked, !hasAutoPrompted, !isAuthenticating, !isEnteringRecoveryKey {
                    hasAutoPrompted = true
                    // Let the lock screen draw first; asking for Face ID while
                    // the scene is still coming up can leave a black screen.
                    Task {
                        try? await Task.sleep(for: .milliseconds(600))
                        guard scenePhase == .active, !isUnlocked, !isAuthenticating else { return }
                        authenticate()
                    }
                }
            }
            .sheet(isPresented: $isEnteringRecoveryKey) {
                RecoveryKeyEntryView(replacesDeviceKey: recoveryReplacesDeviceKey) { text in
                    try await onRecover(text, recoveryReplacesDeviceKey)
                    unlock()
                }
            }
    }

    private var isCovered: Bool {
        !isUnlocked || scenePhase != .active
    }

    private var privacyCover: some View {
        Theme.background
            .opacity(reduceTransparency ? 1 : 0.4)
            .ignoresSafeArea()
    }

    private var lockOverlay: some View {
        ZStack {
            if reduceTransparency {
                Theme.background
            } else {
                Theme.background.opacity(0.25)
            }

            VStack(spacing: 14) {
                Button(action: authenticate) {
                    Label(buttonTitle, systemImage: "faceid")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.brand)
                .disabled(isAuthenticating)

                Text(message ?? "Everything stays on this iPhone.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)

                if let failureDetail {
                    Text(failureDetail)
                        .font(.caption2.monospaced())
                        .foregroundStyle(Theme.textTertiary)
                        .textSelection(.enabled)
                }

                Button("Use Recovery Key") {
                    isEnteringRecoveryKey = true
                }
                .font(.footnote.weight(.medium))
                .tint(Theme.brandSolid)
                .opacity(offersRecovery ? 1 : 0)
                .disabled(!offersRecovery)
                .accessibilityHidden(!offersRecovery)
            }
        }
        .ignoresSafeArea()
    }

    private var buttonTitle: LocalizedStringKey {
        isAuthenticating ? "Unlocking…" : "Unlock with Face ID"
    }

    private func unlock() {
        message = nil
        failureDetail = nil
        failedAttempts = 0
        offersRecovery = false
        recoveryReplacesDeviceKey = false
        isUnlocked = true
        onUnlock()
    }

    private func authenticate() {
        isAuthenticating = true
        Task {
            defer { isAuthenticating = false }
            guard usesRealAuthentication else {
                try? await Task.sleep(for: .milliseconds(400))
                unlock()
                return
            }
            let outcome = await AppLock.authenticate()
            failureDetail = outcome == .unlocked || outcome == .cancelled ? nil : AppLock.lastFailure
            switch outcome {
            case .unlocked:
                unlock()
            case .cancelled:
                message = "Face ID is needed to open your journal."
            case .failed:
                failedAttempts += 1
                message = "Face ID didn't recognise you."
                offersRecovery = failedAttempts >= Self.attemptsBeforeRecovery
            case .lockedOut:
                message = "Face ID is locked after too many tries. Lock and unlock your iPhone to reset it, or use your recovery key."
                offersRecovery = true
            case .biometryUnavailable:
                message = "Set up Face ID in iOS Settings to open your journal, or use your recovery key."
                offersRecovery = true
            case .keyUnavailable where onKeyUnavailable():
                // Nothing was sealed with the old key; a fresh one is ready.
                message = "Face ID was set up again. Tap to unlock."
            case .keyUnavailable:
                message = "Face ID changed on this iPhone. Enter your recovery key to open your journal."
                offersRecovery = true
                recoveryReplacesDeviceKey = true
                isEnteringRecoveryKey = true
            }
        }
    }
}

#Preview {
    LockView(usesRealAuthentication: false) {
        TodayView(model: RecorderViewModel())
    }
}
