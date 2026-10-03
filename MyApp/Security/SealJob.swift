import Foundation

/// Seals every finished day under its own data key: text rows in the
/// database and the raw audio files. Runs without Face ID, because wrapping
/// the day key only needs public keys; reading it back needs Face ID or the
/// recovery key.
nonisolated struct SealJob: Sendable {
    let database: RecordingDatabase
    let vault: Vault

    @discardableResult
    func sealFinishedDays() -> (records: Int, audioFiles: Int) {
        let startOfToday = Calendar.current.startOfDay(for: .now)
        let days = (try? database.daysReadyToSeal(
            before: startOfToday,
            maxSummaryAttempts: LivePipeline.maxAttempts
        )) ?? []

        var records = 0
        var audioFiles = 0
        for day in days {
            guard let batch = try? database.makeStoredBatch(for: day) else { continue }
            records += (try? database.sealRecords(on: day, in: batch)) ?? 0
            try? database.clearLiveSummaries(on: day)
            // Voice embeddings only serve same-day relabelling.
            try? database.dropSpeakerEmbeddings(on: day)
            audioFiles += sealAudio(on: day, in: batch)
        }
        return (records, audioFiles)
    }

    private func sealAudio(on day: Date, in batch: Vault.Batch) -> Int {
        var sealed = 0
        for chunk in (try? database.fetchUnsealedAudio(on: day)) ?? [] {
            let original = URL(fileURLWithPath: chunk.filePath)
            guard let plaintext = try? Data(contentsOf: original),
                  let box = try? vault.seal(plaintext, in: batch) else { continue }
            let sealedURL = original.appendingPathExtension("sealed")
            do {
                try box.write(to: sealedURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                BackupExclusion.exclude(sealedURL)
                try database.setChunkAudio(id: chunk.id, filePath: sealedURL.path, sealed: true)
                try FileManager.default.removeItem(at: original)
                sealed += 1
            } catch {
                try? FileManager.default.removeItem(at: sealedURL)
            }
        }
        return sealed
    }
}
