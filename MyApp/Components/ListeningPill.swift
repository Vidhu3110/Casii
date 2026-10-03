import SwiftUI

/// The app's only recording control: a status pill anchored under the nav
/// bar. Tap toggles listening; long-press offers timed pauses.
struct ListeningPill: View {
    var model: RecorderViewModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        Menu {
            if !model.isListening {
                Button("Resume listening", systemImage: "play", action: model.resume)
            }
            Button("Pause for 1 hour", systemImage: "clock") { model.pause(hours: 1) }
            Button("Pause until tomorrow morning", systemImage: "sunrise", action: model.pauseUntilTomorrowMorning)
            Button("Pause until I resume", systemImage: "pause", action: model.pauseIndefinitely)
        } label: {
            HStack(spacing: Theme.Spacing.m) {
                indicator
                Text(model.compactStatusText)
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(model.isListening ? Theme.textPrimary : Theme.textSecondary)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                Spacer(minLength: 0)
                LiveWaveform(isActive: model.isListening && !model.micIsSilent, level: model.audioLevel)
            }
            .padding(.horizontal, Theme.Spacing.l)
            .frame(height: 44)
            .background(Theme.surfaceRaised, in: .capsule)
            .overlay { Capsule().strokeBorder(Theme.border, lineWidth: 1) }
            .shadow(color: Theme.shadow, radius: 6, y: 2)
            .contentShape(.capsule)
        } primaryAction: {
            withAnimation(.smooth) {
                model.toggleListening()
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .sensoryFeedback(.impact(weight: .light), trigger: model.isListening)
        .accessibilityLabel("Listening")
        .accessibilityValue(model.isListening ? (model.micIsSilent ? "On, but the microphone is silent" : "On") : "Paused")
        .accessibilityHint(model.isListening ? "Double-tap to pause." : "Double-tap to resume.")
        .accessibilityActions {
            Button("Pause for 1 hour") { model.pause(hours: 1) }
            Button("Pause until tomorrow morning", action: model.pauseUntilTomorrowMorning)
        }
    }

    /// Recording-active: a pulsing brand-gradient dot. Silent mic: caution.
    /// Paused: a muted dot.
    @ViewBuilder
    private var indicator: some View {
        let size: CGFloat = 10
        if model.isListening && model.micIsSilent {
            Circle().fill(Theme.caution).frame(width: size, height: size)
        } else if model.isListening {
            Circle()
                .fill(Theme.brandGradient)
                .frame(width: size, height: size)
                .background {
                    Circle()
                        .fill(Theme.brandStart.opacity(0.35))
                        .scaleEffect(pulse ? 2.2 : 1)
                        .opacity(pulse ? 0 : 1)
                }
                .onAppear {
                    guard !reduceMotion else { return }
                    withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { pulse = true }
                }
                .onDisappear { pulse = false }
        } else {
            Circle().fill(Theme.textTertiary).frame(width: size, height: size)
        }
    }
}

/// Holds the pill under the navigation bar. Used as a top safe-area inset,
/// so scroll content is laid out below it and is never covered.
struct StatusPillBar: View {
    var model: RecorderViewModel

    var body: some View {
        ListeningPill(model: model)
            .padding(.horizontal, Theme.Spacing.screen)
            .padding(.top, Theme.Spacing.xs)
            .padding(.bottom, Theme.Spacing.s)
            .background(Theme.background)
    }
}

#Preview("Listening") {
    StatusPillBar(model: RecorderViewModel())
}

#Preview("Paused") {
    let model = RecorderViewModel()
    model.pauseUntilTomorrowMorning()
    return StatusPillBar(model: model)
}
