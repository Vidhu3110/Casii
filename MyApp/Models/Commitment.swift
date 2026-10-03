import Foundation

nonisolated struct Commitment: Identifiable, Equatable {
    enum Status: String {
        case suggested
        case confirmed
        case done
        case dismissed
    }

    let id: UUID
    let transcriptId: UUID
    let text: String
    var dueAt: Date?
    var status: Status
}
