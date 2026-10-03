import Foundation

/// Deletes raw audio after the user's retention window. Text is always kept.
nonisolated struct RetentionManager: Sendable {
    let database: RecordingDatabase

    @discardableResult
    func deleteAudio(olderThanDays days: Int) -> Int {
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: .now),
              let chunks = try? database.fetchChunksWithAudio(startedBefore: cutoff) else { return 0 }
        var deleted = 0
        for chunk in chunks {
            try? FileManager.default.removeItem(atPath: chunk.filePath)
            try? database.setChunkAudio(id: chunk.id, filePath: "", sealed: false)
            deleted += 1
        }
        return deleted
    }
}
