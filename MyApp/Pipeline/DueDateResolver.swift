import Foundation

/// Turns the day and time a reminder was spoken with ("tomorrow", "11",
/// "shaam 6 baje") into a date. The on-device model only copies those
/// words out; date arithmetic and the am/pm guess happen here, where they
/// can't be hallucinated.
nonisolated enum DueDateResolver {
    /// Used when a day was said but no time.
    static let defaultHour = 9
    /// "tonight" without a time.
    static let defaultEveningHour = 20

    private enum Meridiem { case am, pm }

    /// `context` is the reminder's text, which hints at am/pm for a bare
    /// hour ("Go to sleep by 11" is 23:00).
    static func resolve(day: String?, time: String?, context: String = "", saidAt: Date, calendar: Calendar = .current) -> Date? {
        let dayText = normalized(day)
        let timeText = normalized(time)
        guard !dayText.isEmpty || !timeText.isEmpty else { return nil }

        let offset = dayOffset(dayText, saidAt: saidAt, calendar: calendar)
        // A day nobody can place ("someday") and no time: no due date.
        if offset == nil, timeText.isEmpty { return isoDate(dayText, calendar: calendar).map { at(defaultHour, 0, on: $0, calendar: calendar) } }
        let base = offset.flatMap { calendar.date(byAdding: .day, value: $0, to: calendar.startOfDay(for: saidAt)) }
            ?? isoDate(dayText, calendar: calendar)

        let hint = meridiem(in: [dayText, timeText, normalized(context)].joined(separator: " "))
        guard let clock = parseClock(timeText) else {
            // A day without a time.
            let hour = dayText.contains("tonight") || dayText.contains("night") ? defaultEveningHour : defaultHour
            return base.map { at(hour, 0, on: $0, calendar: calendar) }
        }

        let explicit = clock.meridiem ?? hint
        let candidates: [Int]
        if let explicit {
            candidates = [hour24(clock.hour, explicit)]
        } else if clock.hour > 12 || clock.hour == 0 {
            candidates = [clock.hour]
        } else {
            // Bare "11": morning or night, whichever comes first.
            candidates = [hour24(clock.hour, .am), hour24(clock.hour, .pm)]
        }

        if let base {
            let options = candidates.map { at($0, clock.minute, on: base, calendar: calendar) }
            // Today: the first one still ahead. Later days: daytime hours
            // read the usual way (9 → 9 am, 3 → 3 pm).
            if calendar.isDate(base, inSameDayAs: saidAt) {
                return options.first { $0 > saidAt } ?? options.last
            }
            if candidates.count == 2 {
                let hour = clock.hour == 12 ? 12 : (clock.hour >= 7 ? clock.hour : clock.hour + 12)
                return at(hour, clock.minute, on: base, calendar: calendar)
            }
            return options.first
        }

        // Only a time: its next occurrence.
        let today = calendar.startOfDay(for: saidAt)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
        let upcoming = ([today, tomorrow].flatMap { day in candidates.map { at($0, clock.minute, on: day, calendar: calendar) } })
            .filter { $0 > saidAt }
            .sorted()
        return upcoming.first
    }

    // MARK: - Parsing

    private static func normalized(_ text: String?) -> String {
        (text ?? "").lowercased()
            .replacingOccurrences(of: "a.m.", with: "am")
            .replacingOccurrences(of: "p.m.", with: "pm")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    /// Days from the day it was said, or nil when the text names no day.
    private static func dayOffset(_ text: String, saidAt: Date, calendar: Calendar) -> Int? {
        guard !text.isEmpty else { return nil }
        if text.contains("day after tomorrow") || text.contains("parso") { return 2 }
        if text.contains("tomorrow") || text == "kal" || text.hasPrefix("kal ") { return 1 }
        if text.contains("today") || text.contains("tonight") || text.contains("aaj") || text == "aj" || text.contains("this evening") || text.contains("this morning") { return 0 }
        if text.contains("next week") { return 7 }
        if let index = weekdays.firstIndex(where: { text.contains($0) }) {
            let current = calendar.component(.weekday, from: saidAt) - 1
            var ahead = (index - current + 7) % 7
            if ahead == 0 { ahead = 7 }
            if text.contains("next "), ahead < 7 { ahead += 7 }
            return ahead
        }
        return nil
    }

    private static func isoDate(_ text: String, calendar: Calendar) -> Date? {
        guard let match = text.firstMatch(of: /(\d{4})-(\d{1,2})-(\d{1,2})/),
              let year = Int(match.1), let month = Int(match.2), let day = Int(match.3) else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    private static func parseClock(_ text: String) -> (hour: Int, minute: Int, meridiem: Meridiem?)? {
        if text.contains("noon") || text.contains("dopahar 12") { return (12, 0, .pm) }
        if text.contains("midnight") { return (0, 0, nil) }
        guard let match = text.firstMatch(of: /(\d{1,2})(?:[:.](\d{2}))?\s*(am|pm)?/),
              let hour = Int(match.1), (0...23).contains(hour) else { return nil }
        let minute = match.2.flatMap { Int($0) }.flatMap { (0..<60).contains($0) ? $0 : nil } ?? 0
        let meridiem: Meridiem? = match.3.map { $0 == "am" ? .am : .pm }
        return (hour, minute, hour > 12 ? nil : meridiem)
    }

    private static let eveningWords = ["tonight", "night", "evening", "afternoon", "pm", "sleep", "bed", "dinner", "raat", "rat ", "shaam", "sham", "dopahar"]
    private static let morningWords = ["morning", "breakfast", "wake", "subah", "am"]

    private static func meridiem(in text: String) -> Meridiem? {
        let words = Set(text.split { !$0.isLetter }.map(String.init))
        let evening = eveningWords.contains { words.contains($0.trimmingCharacters(in: .whitespaces)) }
        let morning = morningWords.contains { words.contains($0) }
        if evening != morning { return evening ? .pm : .am }
        return nil
    }

    private static func hour24(_ hour: Int, _ meridiem: Meridiem) -> Int {
        switch meridiem {
        case .am: hour == 12 ? 0 : hour
        case .pm: hour == 12 ? 12 : hour + 12
        }
    }

    private static func at(_ hour: Int, _ minute: Int, on day: Date, calendar: Calendar) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }
}
