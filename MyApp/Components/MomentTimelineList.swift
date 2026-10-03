import SwiftUI

/// The vertical timeline of speech moments, grouped by part of day.
/// Shared by Today and a past day's detail view.
struct MomentTimelineList: View {
    let moments: [TimelineEntry]
    var hasCommitment: (TimelineEntry) -> Bool = { _ in false }
    var newestFirst = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(dayParts) { part in
                VStack(alignment: .leading, spacing: 14) {
                    Text(part.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .accessibilityAddTraits(.isHeader)

                    VStack(spacing: 0) {
                        ForEach(part.moments) { moment in
                            MomentRow(
                                moment: moment,
                                hasCommitment: hasCommitment(moment),
                                isLast: moment.id == part.moments.last?.id
                            )
                        }
                    }
                }
            }
        }
    }

    private var dayParts: [DayPart] {
        let sorted = moments.sorted {
            newestFirst ? $0.startedAt > $1.startedAt : $0.startedAt < $1.startedAt
        }
        var parts: [DayPart] = []
        for moment in sorted {
            let title = DayPart.title(for: moment.startedAt)
            if parts.last?.title == title {
                parts[parts.count - 1].moments.append(moment)
            } else {
                parts.append(DayPart(title: title, moments: [moment]))
            }
        }
        return parts
    }
}

private struct DayPart: Identifiable {
    var title: String
    var moments: [TimelineEntry]
    var id: String { title }

    static func title(for date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 0..<12: return String(localized: "Morning")
        case 12..<17: return String(localized: "Afternoon")
        default: return String(localized: "Evening")
        }
    }
}

#Preview {
    ScrollView {
        MomentTimelineList(moments: RecorderViewModel.mockMoments, newestFirst: true)
            .padding()
    }
}
