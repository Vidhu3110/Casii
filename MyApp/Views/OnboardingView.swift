import SwiftUI

struct OnboardingView: View {
    var model: RecorderViewModel
    var onFinished: () -> Void

    @State private var page: Int
    @State private var microphoneAllowed = false
    @State private var notificationsAllowed = false
    @State private var hasStartedListening: Bool
    @State private var recoveryKey: String?
    @State private var hasSavedRecoveryKey = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let pageCount = 5
    private let recoveryPageIndex = 2
    private let voicePageIndex = 3
    private let finalPageIndex = 4

    init(
        model: RecorderViewModel,
        startPage: Int = 0,
        startsListening: Bool = false,
        onFinished: @escaping () -> Void
    ) {
        self.model = model
        self.onFinished = onFinished
        _page = State(initialValue: startPage)
        _hasStartedListening = State(initialValue: startsListening)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer()
            Spacer()

            Group {
                switch page {
                case 0:
                    sentence("Talk through your day. I'll remember what matters.")
                case 1:
                    sentence("Everything stays on this iPhone. Nothing is uploaded.")
                case 2:
                    recoveryPage
                case 3:
                    voicePage
                default:
                    finalPage
                }
            }
            .id(page)
            .transition(pageTransition)

            Spacer()

            PageIndicator(count: pageCount, current: page)
                .padding(.bottom, 24)

            Button(action: advance) {
                Text(buttonTitle)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.brand)
            .disabled(isContinueDisabled)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 12)
        .sensoryFeedback(.selection, trigger: page)
        .sensoryFeedback(.success, trigger: hasStartedListening)
    }

    private func sentence(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.largeTitle.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var finalPage: some View {
        if hasStartedListening {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 10) {
                    sentence("I'm listening.")
                    Text("Tap the bar at the top any time to pause. Hold it for more options.")
                        .font(.body)
                        .foregroundStyle(Theme.textSecondary)
                }
                ListeningPill(model: model)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            }
        } else {
            VStack(alignment: .leading, spacing: 32) {
                sentence("Two permissions, and we're ready.")
                VStack(alignment: .leading, spacing: 18) {
                    PermissionRow(
                        title: "Microphone",
                        reason: "To hear your day. Only speech is kept.",
                        isAllowed: microphoneAllowed
                    ) {
                        Task {
                            let granted = await model.requestMicrophone()
                            withAnimation(.snappy) { microphoneAllowed = granted }
                        }
                    }
                    Divider()
                    PermissionRow(
                        title: "Notifications",
                        reason: "To remind you of what you promised.",
                        isAllowed: notificationsAllowed
                    ) {
                        Task {
                            let granted = await model.requestNotifications()
                            withAnimation(.snappy) { notificationsAllowed = granted }
                        }
                    }
                }
                Text("Recording other people may need their consent where you live. Pause any time from the bar at the bottom, for example in meetings.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
            .task {
                microphoneAllowed = model.microphoneAllowed && !model.isPreview
                notificationsAllowed = await model.notificationsAllowed()
            }
        }
    }

    /// Enrolls the owner's voice so their words can be told apart from
    /// everyone else's. Skippable; Settings → Voices can do it later.
    private var voicePage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                sentence("Teach it your voice.")
                Text("So your words show as \"You\" and only your promises become commitments.")
                    .font(.body)
                    .foregroundStyle(Theme.textSecondary)
                VoiceEnrollmentView(model: model, isOwner: true) {
                    withAnimation(.smooth(duration: 0.45)) { page = finalPageIndex }
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private var recoveryPage: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                sentence("Your recovery key.")
                Text("Only Face ID opens your journal. If Face ID ever can't, this key can. Write it down and keep it away from your phone. You'll only see it once.")
                    .font(.body)
                    .foregroundStyle(Theme.textSecondary)
            }
            RecoveryKeyCard(key: recoveryKey ?? "····-····-····-····-····-····-····-····-····-····-····-····-····-····")
                .redacted(reason: recoveryKey == nil ? .placeholder : [])
            Toggle("I've written it down", isOn: $hasSavedRecoveryKey)
                .tint(Theme.brandSolid)
        }
        .task {
            guard recoveryKey == nil else { return }
            recoveryKey = await model.makeRecoveryKey()
        }
    }

    private var isContinueDisabled: Bool {
        let onRecoveryPage = page == recoveryPageIndex
        let onFinalPage = page == finalPageIndex
        let recoveryPending = !hasSavedRecoveryKey || recoveryKey == nil
        let permissionPending = !hasStartedListening && !microphoneAllowed
        return (onRecoveryPage && recoveryPending) || (onFinalPage && permissionPending)
    }

    private var buttonTitle: LocalizedStringKey {
        if page == voicePageIndex { return model.hasOwnerVoice ? "Continue" : "Skip for now" }
        if page < finalPageIndex { return "Continue" }
        return hasStartedListening ? "Done" : "Start Listening"
    }

    private var pageTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .move(edge: .trailing).combined(with: .opacity),
                removal: .move(edge: .leading).combined(with: .opacity)
            )
    }

    private func advance() {
        if page < finalPageIndex {
            withAnimation(.smooth(duration: 0.45)) { page += 1 }
        } else if !hasStartedListening {
            model.listenedDuration = 0
            model.resume()
            withAnimation(.smooth(duration: 0.6)) { hasStartedListening = true }
        } else {
            onFinished()
        }
    }
}

private struct PermissionRow: View {
    let title: LocalizedStringKey
    let reason: LocalizedStringKey
    let isAllowed: Bool
    let onAllow: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(reason)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 12)
            if isAllowed {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Theme.brandSolid)
                    .transition(.scale.combined(with: .opacity))
                    .accessibilityLabel("Allowed")
            } else {
                Button("Allow", action: onAllow)
                    .buttonStyle(.bordered)
                    .tint(Theme.brandSolid)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PageIndicator: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index == current ? Theme.brandSolid : Theme.textSecondary.opacity(0.3))
                    .frame(width: index == current ? 20 : 6, height: 6)
            }
        }
        .animation(.snappy, value: current)
        .accessibilityElement()
        .accessibilityLabel("Page \(current + 1) of \(count)")
    }
}

#Preview("Welcome") {
    OnboardingView(model: RecorderViewModel(), onFinished: {})
}

#Preview("Recovery key") {
    OnboardingView(model: RecorderViewModel(), startPage: 2, onFinished: {})
}

#Preview("Voice") {
    OnboardingView(model: RecorderViewModel(), startPage: 3, onFinished: {})
}

#Preview("Permissions") {
    OnboardingView(model: RecorderViewModel(), startPage: 4, onFinished: {})
}

#Preview("Listening begins") {
    OnboardingView(model: RecorderViewModel(), startPage: 4, startsListening: true, onFinished: {})
}
