import SwiftUI

/// One speech moment: a time column, a node on a thin rail, and a snippet
/// that expands inline on tap. The node is brand-colored when the moment holds a
/// commitment — nothing louder than that.
struct MomentRow: View {
    let moment: TimelineEntry
    let hasCommitment: Bool
    var isLast = false

    @State private var isExpanded = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .footnote) private var timeColumnWidth: CGFloat = 62

    var body: some View {
        Button {
            withAnimation(.snappy) {
                isExpanded.toggle()
            }
        } label: {
            HStack(alignment: .top, spacing: 14) {
                if !dynamicTypeSize.isAccessibilitySize {
                    timeLabel
                        .frame(width: timeColumnWidth, alignment: .trailing)
                        .padding(.top, 2)
                }

                HStack(alignment: .top, spacing: 14) {
                    node
                        .padding(.top, 8)

                    VStack(alignment: .leading, spacing: 4) {
                        if dynamicTypeSize.isAccessibilitySize {
                            timeLabel
                        }
                        Text(moment.displayText)
                            .font(Theme.Typography.body)
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(isExpanded ? nil : 2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .themedCard(padding: Theme.Spacing.m)
                    }
                    .padding(.bottom, Theme.Spacing.m)
                }
                .background(alignment: .topLeading) {
                    rail
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(moment.startedAt.formatted(date: .omitted, time: .shortened)). \(moment.displayText)")
        .accessibilityValue(hasCommitment ? "Contains a commitment" : "")
        .accessibilityHint(isExpanded ? "Double-tap to collapse." : "Double-tap to show all of it.")
    }

    private var timeLabel: some View {
        Text(moment.startedAt, format: .dateTime.hour().minute())
            .font(Theme.Typography.timestamp)
            .foregroundStyle(Theme.textSecondary)
    }

    private var node: some View {
        Circle()
            .fill(hasCommitment ? AnyShapeStyle(Theme.brandGradient) : AnyShapeStyle(Theme.textTertiary))
            .frame(width: 8, height: 8)
    }

    @ViewBuilder
    private var rail: some View {
        if !isLast {
            Rectangle()
                .fill(Theme.brandGradientVertical)
                .frame(width: 2)
                .padding(.top, 20)
                .padding(.leading, 3)
        }
    }
}

#Preview {
    VStack(spacing: 0) {
        MomentRow(moment: RecorderViewModel.mockMoments[1], hasCommitment: true)
        MomentRow(moment: RecorderViewModel.mockMoments[2], hasCommitment: false)
        MomentRow(moment: RecorderViewModel.mockMoments[4], hasCommitment: false, isLast: true)
    }
    .padding()
}
