import Foundation

nonisolated struct DailySummary: Equatable {
    let date: Date
    let summaryText: String
    let highlights: [String]
}
