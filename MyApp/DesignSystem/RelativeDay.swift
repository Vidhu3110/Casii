import Foundation

nonisolated extension Date {
    /// "Today", "Tomorrow", "Yesterday", a weekday within the coming week,
    /// otherwise a short date like "21 Oct".
    var relativeDayDescription: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(self) { return String(localized: "Today") }
        if calendar.isDateInTomorrow(self) { return String(localized: "Tomorrow") }
        if calendar.isDateInYesterday(self) { return String(localized: "Yesterday") }
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: .now),
            to: calendar.startOfDay(for: self)
        ).day ?? 0
        if (2..<7).contains(days) {
            return formatted(.dateTime.weekday(.wide))
        }
        return formatted(.dateTime.day().month(.abbreviated))
    }
}
