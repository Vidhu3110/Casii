import SwiftUI

struct SearchView: View {
    var model: RecorderViewModel

    @State private var query = ""
    @State private var recentSearches = ["proposal", "landlord", "dentist"]

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var resultDays: [ResultDay] {
        guard !trimmedQuery.isEmpty else { return [] }
        let calendar = Calendar.current
        let matches = (model.moments + model.archivedMoments)
            .filter {
                $0.plainText.range(of: trimmedQuery, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                    || HinglishNormalizer.contains($0.plainText, trimmedQuery)
            }
            .sorted { $0.startedAt > $1.startedAt }
        var days: [ResultDay] = []
        for moment in matches {
            let day = calendar.startOfDay(for: moment.startedAt)
            if days.last?.day == day {
                days[days.count - 1].moments.append(moment)
            } else {
                days.append(ResultDay(day: day, moments: [moment]))
            }
        }
        return days
    }

    var body: some View {
        NavigationStack {
            List {
                if trimmedQuery.isEmpty {
                    if !recentSearches.isEmpty {
                        recentSection
                    }
                } else {
                    ForEach(resultDays) { resultDay in
                        Section(resultDay.title) {
                            ForEach(resultDay.moments) { moment in
                                SearchResultRow(moment: moment, query: trimmedQuery)
                            }
                        }
                    }
                }
            }
            .overlay {
                if !trimmedQuery.isEmpty && resultDays.isEmpty {
                    ContentUnavailableView.search(text: trimmedQuery)
                } else if trimmedQuery.isEmpty && recentSearches.isEmpty {
                    Text("Find anything you've said.")
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .themedList()
            .navigationTitle("Search")
            .rootScreenChrome()
            .searchable(text: $query, prompt: "Search what you said")
            .onSubmit(of: .search) {
                remember(trimmedQuery)
            }
        }
    }

    private var recentSection: some View {
        Section {
            ForEach(recentSearches, id: \.self) { term in
                Button {
                    query = term
                } label: {
                    Label(term, systemImage: "clock.arrow.circlepath")
                        .foregroundStyle(Theme.textPrimary)
                }
            }
            .onDelete { recentSearches.remove(atOffsets: $0) }
        } header: {
            HStack {
                Text("Recent")
                Spacer()
                Button("Clear") { recentSearches.removeAll() }
                    .font(.subheadline)
            }
        }
    }

    private func remember(_ term: String) {
        guard !term.isEmpty else { return }
        recentSearches.removeAll { $0.caseInsensitiveCompare(term) == .orderedSame }
        recentSearches.insert(term, at: 0)
        recentSearches = Array(recentSearches.prefix(8))
    }
}

private struct ResultDay: Identifiable {
    var day: Date
    var moments: [TimelineEntry]
    var id: Date { day }

    var title: String {
        if Calendar.current.isDateInToday(day) { return String(localized: "Today") }
        if Calendar.current.isDateInYesterday(day) { return String(localized: "Yesterday") }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}

private struct SearchResultRow: View {
    let moment: TimelineEntry
    let query: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(moment.startedAt, format: .dateTime.hour().minute())
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
            Text(highlighted)
                .lineLimit(3)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var highlighted: AttributedString {
        var attributed = AttributedString(moment.displayText)
        var searchRange = attributed.startIndex..<attributed.endIndex
        while let range = attributed[searchRange].range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
            attributed[range].inlinePresentationIntent = .stronglyEmphasized
            searchRange = range.upperBound..<attributed.endIndex
        }
        return attributed
    }
}

#Preview {
    SearchView(model: RecorderViewModel())
}
