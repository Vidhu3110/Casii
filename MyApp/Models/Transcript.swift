import Foundation

nonisolated struct Transcript: Identifiable, Equatable {
    /// Which engine produced the text: the live pass uses the small model,
    /// the overnight pass replaces it with the large one.
    enum Model: String {
        case apple
        /// Stock Whisper tiny, or a local drop-in model.
        case tiny
        /// Oriserve Hindi2Hinglish-Swift (bundled).
        case hinglishSwift = "hinglish-swift"
        /// Oriserve Hindi2Hinglish-Prime.
        case large
    }

    let id: UUID
    let chunkId: UUID
    var conversationId: UUID?
    var text: String
    var language: String
    var model: Model
    let createdAt: Date
}
