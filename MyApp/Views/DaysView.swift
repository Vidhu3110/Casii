import SwiftUI

struct DaysView: View {
    var model: RecorderViewModel

    var body: some View {
        NavigationStack {
            List {
                ForEach(weeks) { week in
                    Section(week.title) {
                        ForEach(week.days, id: \.date) { day in
                            NavigationLink {
                                DayDetailView(day: day, model: model)
                            } label: {
                                DayRow(day: day)
                            }
                        }
                    }
                }
            }
            .overlay {
                if model.pastDays.isEmpty {
                    Text("Past days will collect here.")
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .themedList()
            .navigationTitle("Days")
            .rootScreenChrome()
        }
    }

    private var weeks: [WeekGroup] {
        let calendar = Calendar.current
        let lastWeek = calendar.date(byAdding: .weekOfYear, value: -1, to: .now) ?? .now
        var groups: [WeekGroup] = []
        for day in model.pastDays.sorted(by: { $0.date > $1.date }) {
            let title: String
            if calendar.isDate(day.date, equalTo: .now, toGranularity: .weekOfYear) {
                title = String(localized: "This Week")
            } else if calendar.isDate(day.date, equalTo: lastWeek, toGranularity: .weekOfYear) {
                title = String(localized: "Last Week")
            } else {
                title = String(localized: "Earlier")
            }
            if groups.last?.title == title {
                groups[groups.count - 1].days.append(day)
            } else {
                groups.append(WeekGroup(title: title, days: [day]))
            }
        }
        return groups
    }
}

private struct WeekGroup: Identifiable {
    var title: String
    var days: [DailySummary]
    var id: String { title }
}

private struct DayRow: View {
    let day: DailySummary

    private var title: String {
        Calendar.current.isDateInYesterday(day.date)
            ? String(localized: "Yesterday")
            : day.date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.body)
            Text(day.summaryText)
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

#Preview {
    DaysView(model: RecorderViewModel())
}

#Preview("Empty") {
    let model = RecorderViewModel()
    model.pastDays = []
    return DaysView(model: model)
}
