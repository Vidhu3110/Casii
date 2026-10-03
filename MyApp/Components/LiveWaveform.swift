import SwiftUI

/// A tiny five-bar waveform. Moves with the voice while listening; collapses
/// to flat grey dots when paused. Still (but tinted) under Reduce Motion.
struct LiveWaveform: View {
    var isActive: Bool
    var level: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let shape: [Double] = [0.45, 0.8, 1.0, 0.7, 0.5]

    var body: some View {
        TimelineView(.animation(paused: !isActive || reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(shape.indices, id: \.self) { bar in
                    Capsule()
                        .fill(isActive ? AnyShapeStyle(Theme.brandGradientVertical) : AnyShapeStyle(Theme.textTertiary))
                        .frame(width: 3, height: height(for: bar, at: time))
                }
            }
            .frame(width: 24, height: 18)
        }
        .animation(.smooth(duration: 0.35), value: isActive)
        .accessibilityHidden(true)
    }

    private func height(for bar: Int, at time: TimeInterval) -> CGFloat {
        guard isActive else { return 3 }
        let base = shape[bar]
        if reduceMotion { return 4 + 10 * base }
        let wobble = 0.5 + 0.5 * sin(time * 7 + Double(bar) * 1.3)
        let energy = 0.2 + 0.8 * level
        return 3 + 15 * base * energy * (0.6 + 0.4 * wobble)
    }
}

#Preview {
    VStack(spacing: 24) {
        LiveWaveform(isActive: true, level: 0.8)
        LiveWaveform(isActive: true, level: 0.1)
        LiveWaveform(isActive: false, level: 0)
    }
    .padding()
}
