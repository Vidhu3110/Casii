import SwiftUI

/// Today: the date, a summary card, then the day's conversations on a
/// timeline grouped into Evening, Afternoon and Morning (newest first).
struct TodayView: View {
    var model: RecorderViewModel
    @State private var identifying: IdentifiedSegment?

    private struct IdentifiedSegment: Identifiable {
        let id: UUID
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                    Text(Date.now, format: .dateTime.weekday(.wide).day().month(.wide))
                        .font(Theme.Typography.screenTitle)
                        .foregroundStyle(Theme.textPrimary)
                        .accessibilityAddTraits(.isHeader)

                    TodaySummaryCard(model: model)

                    ForEach(groups, id: \.period) { group in
                        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                            SectionHeader(group.period.title)
                                .padding(.leading, TimelineMetrics.gutterWidth + Theme.Spacing.m * 2 + TimelineMetrics.railWidth)
                            VStack(spacing: 0) {
                                ForEach(Array(group.conversations.enumerated()), id: \.element.id) { index, conversation in
                                    TimelineEntryView(
                                        time: conversation.startedAt,
                                        isLive: model.isLive(conversation),
                                        isFirst: index == 0,
                                        isLast: index == group.conversations.count - 1
                                    ) {
                                        ConversationCard(
                                            conversation: conversation,
                                            moments: model.moments(in: conversation),
                                            commitments: model.commitments(in: conversation),
                                            isLive: model.isLive(conversation),
                                            onIdentifySpeaker: { identifying = IdentifiedSegment(id: $0) }
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, Theme.Spacing.screen)
                .padding(.top, Theme.Spacing.s)
                .padding(.bottom, Theme.Spacing.xxl)
            }
            .themedScreen()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .rootScreenChrome()
            .sheet(item: $identifying) { segment in
                SpeakerAssignSheet(model: model, segmentID: segment.id)
            }
        }
    }

    // MARK: Grouping

    private enum Period: Int, CaseIterable {
        case evening, afternoon, morning

        var title: LocalizedStringKey {
            switch self {
            case .evening: "Evening"
            case .afternoon: "Afternoon"
            case .morning: "Morning"
            }
        }

        init(_ date: Date) {
            let hour = Calendar.current.component(.hour, from: date)
            self = hour < 12 ? .morning : (hour < 17 ? .afternoon : .evening)
        }
    }

    private var groups: [(period: Period, conversations: [Conversation])] {
        let byPeriod = Dictionary(grouping: model.conversations) { Period($0.startedAt) }
        return Period.allCases.compactMap { period in
            guard let items = byPeriod[period], !items.isEmpty else { return nil }
            return (period, items.sorted { $0.startedAt > $1.startedAt })
        }
    }
}

/// The day so far, with the brand gradient as a thin bar across the top.
private struct TodaySummaryCard: View {
    var model: RecorderViewModel

    private var commitmentsToday: Int {
        model.conversations.reduce(0) { $0 + model.commitments(in: $1).count }
    }

    /// The titles of today's conversations, newest first.
    private var topics: [String] {
        model.conversations.compactMap { conversation in
            let note = conversation.note ?? conversation.liveNote
            guard let title = note?.title, !title.isEmpty else { return nil }
            return title
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            SectionHeader("Today so far")

            if model.conversations.isEmpty {
                Text("Your day will appear here as you talk.")
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.textSecondary)
            } else if !topics.isEmpty {
                Text(topics.prefix(4).joined(separator: " · "))
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: Theme.Spacing.xl) {
                stat(RecorderViewModel.formattedDuration(model.listenedDuration), "listened")
                stat("\(model.conversations.count)", model.conversations.count == 1 ? "conversation" : "conversations")
                stat("\(commitmentsToday)", commitmentsToday == 1 ? "commitment" : "commitments")
            }
        }
        .padding(.top, 3)
        .themedCard()
        .overlay {
            // Clipped to the card's shape so the bar follows its corners.
            VStack(spacing: 0) {
                Theme.brandGradient.frame(height: 3)
                Spacer(minLength: 0)
            }
            .clipShape(.rect(cornerRadius: Theme.Radius.card))
            .allowsHitTesting(false)
        }
        .accessibilityElement(children: .combine)
    }

    private func stat(_ value: String, _ label: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
            Text(label)
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.textSecondary)
        }
    }
}

/// One timeline row: the time in the leading gutter, a dot on the 2 pt
/// gradient rail, and the content card.
enum TimelineMetrics {
    static let gutterWidth: CGFloat = 52
    static let railWidth: CGFloat = 12
}

struct TimelineEntryView<Content: View>: View {
    let time: Date
    let isLive: Bool
    let isFirst: Bool
    let isLast: Bool
    @ViewBuilder let content: Content

    @ScaledMetric(relativeTo: .footnote) private var scaledGutter: CGFloat = 52

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            Text(time, format: .dateTime.hour().minute())
                .font(Theme.Typography.timestamp)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: scaledGutter, alignment: .trailing)
                .padding(.top, Theme.Spacing.l)

            // The rail joins the dots: it starts at the first and ends at the last.
            VStack(spacing: 0) {
                Rectangle()
                    .fill(Theme.brandGradientVertical)
                    .frame(width: 2, height: Theme.Spacing.l + 4)
                    .opacity(isFirst ? 0 : 1)
                Circle()
                    .fill(Theme.brandGradient)
                    .frame(width: 10, height: 10)
                Rectangle()
                    .fill(Theme.brandGradientVertical)
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
                    .opacity(isLast ? 0 : 1)
            }
            .frame(width: TimelineMetrics.railWidth)

            content
                .padding(.bottom, Theme.Spacing.l)
        }
        .accessibilityElement(children: .contain)
    }
}

#Preview("Today") {
    AppShell(model: RecorderViewModel())
}

#Preview("Today · Dark") {
    AppShell(model: RecorderViewModel())
        .preferredColorScheme(.dark)
}

#Preview("Empty") {
    let model = RecorderViewModel()
    model.conversations = []
    return AppShell(model: model)
}
