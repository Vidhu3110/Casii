import Foundation

nonisolated struct AudioChunk: Identifiable, Equatable {
    /// recording → pending → transcribed → extracted, or failed after retries.
    /// `gated` chunks never reach Whisper: too little voiced audio (see
    /// `ChunkGate`); their audio is deleted.
    /// The pipeline is a state machine over this column, so it resumes after any restart.
    enum Status: String, CaseIterable {
        case recording
        case pending
        case transcribed
        case extracted
        case failed
        case gated
    }

    let id: UUID
    let startedAt: Date
    var endedAt: Date
    var filePath: String
    var status: Status
    var attempts: Int = 0
    var isAudioSealed = false
}
