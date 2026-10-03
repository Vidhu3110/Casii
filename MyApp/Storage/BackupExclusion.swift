import Foundation

/// Keeps recordings, the database and models out of iCloud and Finder
/// backups. The flag is per-item and is lost if a file is replaced, so it's
/// re-applied on every launch.
nonisolated enum BackupExclusion {
    static func exclude(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    static func isExcluded(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) ?? false
    }

    static func applyToAppData() {
        // Drop-in folders for converted models, visible in Finder file sharing.
        for quality in TranscriptionQuality.allCases {
            try? FileManager.default.createDirectory(at: quality.localModelFolder, withIntermediateDirectories: true)
        }
        let database = RecordingDatabase.directory.appendingPathComponent("recorder.sqlite")
        for url in [
            database,
            URL(fileURLWithPath: database.path + "-journal"),
            URL(fileURLWithPath: database.path + "-wal"),
            URL(fileURLWithPath: database.path + "-shm"),
            ChunkWriter.directory,
            RecordingDatabase.directory.appendingPathComponent("Models", isDirectory: true),
            URL.documentsDirectory.appendingPathComponent("LocalModels", isDirectory: true)
        ] {
            exclude(url)
        }
    }
}
