import Foundation

/// Time spent listening per calendar day, for "Listening · 3h 12m today".
nonisolated enum ListeningLog {
    private static func key(for day: Date) -> String {
        "listened-\(day.formatted(.iso8601.year().month().day()))"
    }

    static func total(on day: Date) -> TimeInterval {
        UserDefaults.standard.double(forKey: key(for: day))
    }

    /// Splits a session that crosses midnight between the two days.
    static func add(from start: Date, to end: Date) {
        let calendar = Calendar.current
        var cursor = start
        while cursor < end {
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: cursor)) else { return }
            let segmentEnd = min(end, nextDay)
            UserDefaults.standard.set(total(on: cursor) + segmentEnd.timeIntervalSince(cursor), forKey: key(for: cursor))
            cursor = segmentEnd
        }
    }
}
