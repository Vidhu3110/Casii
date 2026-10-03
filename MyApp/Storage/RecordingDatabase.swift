import Foundation
import SQLite3

enum DatabaseError: Error {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
}

/// SQLite store for every stage of the pipeline. Stages talk through this
/// database rather than memory, so a crash loses at most the open chunk.
///
/// Text columns hold plaintext while the pipeline still needs them. Once a
/// day is fully processed, `SealJob` replaces them with Vault-sealed blobs;
/// those read back as plaintext only after the Vault has been unlocked.
nonisolated final class RecordingDatabase: @unchecked Sendable {
    private var db: OpaquePointer?
    /// Recursive: opening a sealed row looks up its batch key mid-query.
    private let lock = NSRecursiveLock()
    private let vault: Vault

    init(vault: Vault = .shared) {
        self.vault = vault
        let url = Self.databaseURL()
        if sqlite3_open(url.path, &db) != SQLITE_OK {
            db = nil
        }
        createTables()
        migrate()
        Self.protect(url)
        vault.sealedBatchKey = { [weak self] id in self?.sealedBatchKey(id) }
    }

    deinit {
        sqlite3_close(db)
    }

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    private static func databaseURL() -> URL {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("recorder.sqlite")
    }

    /// Readable after the first unlock since boot, so the pipeline can keep
    /// writing while the phone is locked in a pocket.
    static func protect(_ url: URL) {
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        for suffix in ["-journal", "-wal", "-shm"] {
            let sidecar = url.path + suffix
            if FileManager.default.fileExists(atPath: sidecar) {
                try? FileManager.default.setAttributes(
                    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                    ofItemAtPath: sidecar
                )
            }
        }
    }

    // MARK: - Schema

    private func createTables() {
        exec("""
        CREATE TABLE IF NOT EXISTS audio_chunk (
            id TEXT PRIMARY KEY,
            started_at REAL NOT NULL,
            ended_at REAL NOT NULL,
            file_path TEXT NOT NULL,
            status TEXT NOT NULL
        );
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS transcript (
            id TEXT PRIMARY KEY,
            chunk_id TEXT NOT NULL,
            text TEXT NOT NULL,
            language TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS commitment (
            id TEXT PRIMARY KEY,
            transcript_id TEXT NOT NULL,
            text TEXT NOT NULL,
            due_at REAL,
            status TEXT NOT NULL
        );
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS daily_summary (
            day_start REAL PRIMARY KEY,
            summary_text TEXT NOT NULL,
            highlights TEXT NOT NULL
        );
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS seal_batch (
            id TEXT PRIMARY KEY,
            sealed_key BLOB NOT NULL,
            created_at REAL NOT NULL
        );
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS speaker_profile (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            is_owner INTEGER NOT NULL DEFAULT 0,
            centroid BLOB NOT NULL,
            sample_count INTEGER NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS speaker_segment (
            id TEXT PRIMARY KEY,
            transcript_id TEXT NOT NULL,
            chunk_id TEXT NOT NULL,
            started_at REAL NOT NULL,
            duration REAL NOT NULL,
            profile_id TEXT,
            best_profile_id TEXT,
            best_similarity REAL,
            embedding BLOB
        );
        """)
        exec("CREATE INDEX IF NOT EXISTS idx_speaker_segment_transcript ON speaker_segment(transcript_id)")
        exec("CREATE INDEX IF NOT EXISTS idx_speaker_segment_started ON speaker_segment(started_at)")
        exec("""
        CREATE TABLE IF NOT EXISTS conversation (
            id TEXT PRIMARY KEY,
            started_at REAL NOT NULL,
            ended_at REAL NOT NULL,
            summary TEXT,
            sealed_summary BLOB,
            summary_attempts INTEGER NOT NULL DEFAULT 0
        );
        """)
    }

    private func migrate() {
        addColumnIfMissing("audio_chunk", "attempts", "INTEGER NOT NULL DEFAULT 0")
        addColumnIfMissing("audio_chunk", "audio_sealed", "INTEGER NOT NULL DEFAULT 0")
        addColumnIfMissing("transcript", "conversation_id", "TEXT")
        addColumnIfMissing("transcript", "model", "TEXT NOT NULL DEFAULT 'apple'")
        addColumnIfMissing("transcript", "sealed_text", "BLOB")
        addColumnIfMissing("commitment", "sealed_text", "BLOB")
        addColumnIfMissing("commitment", "created_at", "REAL")
        addColumnIfMissing("daily_summary", "sealed", "BLOB")
        addColumnIfMissing("audio_chunk", "last_error", "TEXT")
        // Speech-to-text diagnostics per chunk (no transcript text).
        for (column, type) in [
            ("voiced_seconds", "REAL"), ("voiced_ratio", "REAL"), ("chunk_rms", "REAL"), ("gate_reason", "TEXT"),
            ("stt_model", "TEXT"), ("avg_logprob", "REAL"), ("no_speech_prob", "REAL"),
            ("compression_ratio", "REAL"), ("filter_summary", "TEXT")
        ] {
            addColumnIfMissing("audio_chunk", column, type)
        }
        addColumnIfMissing("conversation", "live_summary", "TEXT")
        addColumnIfMissing("seal_batch", "day_start", "REAL")
        addColumnIfMissing("seal_batch", "recovery_key", "BLOB")
        exec("CREATE INDEX IF NOT EXISTS idx_chunk_status ON audio_chunk(status)")
        exec("CREATE INDEX IF NOT EXISTS idx_transcript_created ON transcript(created_at)")
        exec("CREATE INDEX IF NOT EXISTS idx_transcript_conversation ON transcript(conversation_id)")
    }

    private func addColumnIfMissing(_ table: String, _ column: String, _ definition: String) {
        let existing = (try? query("PRAGMA table_info(\(table))") { columnText($0, 1) }) ?? []
        if !existing.contains(column) {
            exec("ALTER TABLE \(table) ADD COLUMN \(column) \(definition)")
        }
    }

    private func exec(_ sql: String) {
        lock.withLock {
            _ = sqlite3_exec(db, sql, nil, nil, nil)
        }
    }

    // MARK: - Sealed text

    private func readable(_ stmt: OpaquePointer?, text: Int32, sealed: Int32) -> String {
        if let blob = columnBlob(stmt, sealed) {
            return (try? vault.openString(blob)) ?? ""
        }
        return columnText(stmt, text)
    }

    // MARK: - AudioChunk

    private static let chunkColumns = "id, started_at, ended_at, file_path, status, attempts, audio_sealed"

    private func mapChunk(_ stmt: OpaquePointer?) -> AudioChunk {
        AudioChunk(
            id: UUID(uuidString: columnText(stmt, 0)) ?? UUID(),
            startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
            endedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
            filePath: Self.currentAudioPath(columnText(stmt, 3)),
            status: AudioChunk.Status(rawValue: columnText(stmt, 4)) ?? .pending,
            attempts: Int(sqlite3_column_int(stmt, 5)),
            isAudioSealed: sqlite3_column_int(stmt, 6) != 0
        )
    }

    /// iOS moves the app's data container whenever the app is reinstalled
    /// or updated, so stored absolute paths go stale. Audio always lives in
    /// `ChunkWriter.directory`; only the file name is trusted.
    static func currentAudioPath(_ stored: String) -> String {
        guard !stored.isEmpty else { return stored }
        let name = URL(fileURLWithPath: stored).lastPathComponent
        return ChunkWriter.directory.appendingPathComponent(name).path
    }

    func insertChunk(_ chunk: AudioChunk) throws {
        try run("INSERT INTO audio_chunk (id, started_at, ended_at, file_path, status) VALUES (?, ?, ?, ?, ?)") { stmt in
            bindText(stmt, 1, chunk.id.uuidString)
            sqlite3_bind_double(stmt, 2, chunk.startedAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 3, chunk.endedAt.timeIntervalSince1970)
            bindText(stmt, 4, chunk.filePath)
            bindText(stmt, 5, chunk.status.rawValue)
        }
    }

    /// Marks a finished chunk ready for the pipeline, or gated (never
    /// transcribed) when `gateReason` is set.
    func closeChunk(id: UUID, endedAt: Date, measurement: ChunkGate.Measurement? = nil, gateReason: String? = nil) throws {
        try run("""
        UPDATE audio_chunk SET ended_at = ?, status = ?, voiced_seconds = ?, voiced_ratio = ?, chunk_rms = ?,
            gate_reason = ?, file_path = CASE WHEN ? IS NULL THEN file_path ELSE '' END
        WHERE id = ? AND status = 'recording'
        """) { stmt in
            sqlite3_bind_double(stmt, 1, endedAt.timeIntervalSince1970)
            bindText(stmt, 2, gateReason == nil ? "pending" : "gated")
            bindOptionalDouble(stmt, 3, measurement?.voicedSeconds)
            bindOptionalDouble(stmt, 4, measurement?.voicedRatio)
            bindOptionalDouble(stmt, 5, measurement.map { Double($0.rms) })
            bindOptionalText(stmt, 6, gateReason)
            bindOptionalText(stmt, 7, gateReason)
            bindText(stmt, 8, id.uuidString)
        }
    }

    /// Whisper's confidence for a chunk and what the hallucination filter did.
    func setChunkSTTStats(id: UUID, stats: STTChunkStats) throws {
        try run("""
        UPDATE audio_chunk SET stt_model = ?, avg_logprob = ?, no_speech_prob = ?, compression_ratio = ?, filter_summary = ?
        WHERE id = ?
        """) { stmt in
            bindText(stmt, 1, stats.modelVariant)
            bindOptionalDouble(stmt, 2, stats.avgLogprob.map(Double.init))
            bindOptionalDouble(stmt, 3, stats.maxNoSpeechProb.map(Double.init))
            bindOptionalDouble(stmt, 4, stats.maxCompressionRatio.map(Double.init))
            bindOptionalText(stmt, 5, stats.filterSummary)
            bindText(stmt, 6, id.uuidString)
        }
    }

    func fetchChunkDiagnostics() throws -> [UUID: ChunkDiagnostics] {
        let rows = try query("""
        SELECT id, voiced_seconds, voiced_ratio, chunk_rms, gate_reason, stt_model, avg_logprob,
            no_speech_prob, compression_ratio, filter_summary
        FROM audio_chunk ORDER BY started_at DESC LIMIT 200
        """) { stmt -> (UUID?, ChunkDiagnostics) in
            func double(_ index: Int32) -> Double? {
                sqlite3_column_type(stmt, index) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, index)
            }
            func text(_ index: Int32) -> String? {
                sqlite3_column_type(stmt, index) == SQLITE_NULL ? nil : columnText(stmt, index)
            }
            return (UUID(uuidString: columnText(stmt, 0)), ChunkDiagnostics(
                voicedSeconds: double(1), voicedRatio: double(2), rms: double(3), gateReason: text(4),
                modelVariant: text(5), avgLogprob: double(6), noSpeechProb: double(7),
                compressionRatio: double(8), filterSummary: text(9)
            ))
        }
        return rows.reduce(into: [:]) { result, row in
            if let id = row.0 { result[id] = row.1 }
        }
    }

    /// After an app kill, the open chunk is left as `recording`. Its file may
    /// be truncated; let the pipeline try it, and retries will fail it cleanly.
    func recoverInterruptedChunks() throws {
        try run("UPDATE audio_chunk SET status = 'pending' WHERE status = 'recording'") { _ in }
        // Chunks whose speech was entirely lost to "nan" decodes (before the
        // CPU decoder and fallback existed) get one more pass. attempts = 1
        // marks the retry so it happens only once.
        try run("""
        UPDATE audio_chunk SET status = 'pending', attempts = 1
        WHERE status = 'extracted' AND attempts = 0 AND filter_summary LIKE '%NaN%'
            AND audio_sealed = 0 AND file_path != ''
            AND id NOT IN (SELECT chunk_id FROM transcript)
        """) { _ in }
        // Failed without a single attempt means the audio file wasn't found,
        // which older builds hit after every reinstall (stale container path).
        try run("""
        UPDATE audio_chunk SET status = 'pending'
        WHERE status = 'failed' AND attempts = 0 AND file_path != '' AND audio_sealed = 0
        """) { _ in }
    }

    func updateChunkStatus(id: UUID, status: AudioChunk.Status) throws {
        try run("UPDATE audio_chunk SET status = ? WHERE id = ?") { stmt in
            bindText(stmt, 1, status.rawValue)
            bindText(stmt, 2, id.uuidString)
        }
    }

    func recordChunkFailure(id: UUID, maxAttempts: Int, error: String? = nil) throws {
        try run("""
        UPDATE audio_chunk
        SET attempts = attempts + 1,
            status = CASE WHEN attempts + 1 >= ? THEN 'failed' ELSE status END,
            last_error = ?
        WHERE id = ?
        """) { stmt in
            sqlite3_bind_int(stmt, 1, Int32(maxAttempts))
            bindOptionalText(stmt, 2, error.map { String($0.prefix(300)) })
            bindText(stmt, 3, id.uuidString)
        }
    }

    /// Why each failed chunk failed, for Diagnostics.
    func fetchChunkErrors() throws -> [UUID: String] {
        let rows = try query("SELECT id, last_error FROM audio_chunk WHERE last_error IS NOT NULL") { stmt in
            (UUID(uuidString: columnText(stmt, 0)), columnText(stmt, 1))
        }
        return rows.reduce(into: [:]) { result, row in
            if let id = row.0 { result[id] = row.1 }
        }
    }

    /// Gives failed chunks whose audio still exists another three tries,
    /// e.g. after a fix to the speech model.
    @discardableResult
    func retryFailedChunks() throws -> Int {
        let before = try chunkStatusCounts()[.failed] ?? 0
        try run("""
        UPDATE audio_chunk SET status = 'pending', attempts = 0, last_error = NULL
        WHERE status = 'failed' AND file_path != '' AND audio_sealed = 0
        """) { _ in }
        return before - (try chunkStatusCounts()[.failed] ?? 0)
    }

    func fetchChunks(status: AudioChunk.Status, limit: Int = 50) throws -> [AudioChunk] {
        try query(
            "SELECT \(Self.chunkColumns) FROM audio_chunk WHERE status = ? ORDER BY started_at ASC LIMIT ?",
            bind: { stmt in
                bindText(stmt, 1, status.rawValue)
                sqlite3_bind_int(stmt, 2, Int32(limit))
            },
            map: mapChunk
        )
    }

    func fetchChunks(between start: Date, and end: Date) throws -> [AudioChunk] {
        try query(
            "SELECT \(Self.chunkColumns) FROM audio_chunk WHERE started_at >= ? AND started_at < ? ORDER BY started_at ASC",
            bind: { stmt in
                sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
            },
            map: mapChunk
        )
    }

    func fetchRecentChunks(limit: Int) throws -> [AudioChunk] {
        try query(
            "SELECT \(Self.chunkColumns) FROM audio_chunk ORDER BY started_at DESC LIMIT ?",
            bind: { sqlite3_bind_int($0, 1, Int32(limit)) },
            map: mapChunk
        )
    }

    func chunkStatusCounts() throws -> [AudioChunk.Status: Int] {
        let rows = try query("SELECT status, COUNT(*) FROM audio_chunk GROUP BY status") { stmt in
            (AudioChunk.Status(rawValue: columnText(stmt, 0)), Int(sqlite3_column_int(stmt, 1)))
        }
        var counts: [AudioChunk.Status: Int] = [:]
        for case let (status?, count) in rows {
            counts[status] = count
        }
        return counts
    }

    func setChunkAudio(id: UUID, filePath: String, sealed: Bool) throws {
        try run("UPDATE audio_chunk SET file_path = ?, audio_sealed = ? WHERE id = ?") { stmt in
            bindText(stmt, 1, filePath)
            sqlite3_bind_int(stmt, 2, sealed ? 1 : 0)
            bindText(stmt, 3, id.uuidString)
        }
    }

    /// Chunks whose audio still exists on disk, started before `date`.
    func fetchChunksWithAudio(startedBefore date: Date) throws -> [AudioChunk] {
        try query(
            "SELECT \(Self.chunkColumns) FROM audio_chunk WHERE file_path != '' AND started_at < ? AND status IN ('extracted', 'failed')",
            bind: { sqlite3_bind_double($0, 1, date.timeIntervalSince1970) },
            map: mapChunk
        )
    }

    // MARK: - Transcript

    private static let transcriptColumns = "id, chunk_id, conversation_id, text, sealed_text, language, model, created_at"

    private func mapTranscript(_ stmt: OpaquePointer?) -> Transcript {
        let conversation = columnText(stmt, 2)
        return Transcript(
            id: UUID(uuidString: columnText(stmt, 0)) ?? UUID(),
            chunkId: UUID(uuidString: columnText(stmt, 1)) ?? UUID(),
            conversationId: conversation.isEmpty ? nil : UUID(uuidString: conversation),
            text: TranscriptCleaner.clean(readable(stmt, text: 3, sealed: 4)),
            language: columnText(stmt, 5),
            model: Transcript.Model(rawValue: columnText(stmt, 6)) ?? .apple,
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7))
        )
    }

    func insertTranscript(_ transcript: Transcript) throws {
        try run("""
        INSERT INTO transcript (id, chunk_id, conversation_id, text, language, model, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        """) { stmt in
            bindText(stmt, 1, transcript.id.uuidString)
            bindText(stmt, 2, transcript.chunkId.uuidString)
            bindOptionalText(stmt, 3, transcript.conversationId?.uuidString)
            bindText(stmt, 4, transcript.text)
            bindText(stmt, 5, transcript.language)
            bindText(stmt, 6, transcript.model.rawValue)
            sqlite3_bind_double(stmt, 7, transcript.createdAt.timeIntervalSince1970)
        }
    }

    func replaceTranscriptText(chunkId: UUID, text: String, model: Transcript.Model) throws {
        try run("UPDATE transcript SET text = ?, model = ? WHERE chunk_id = ? AND sealed_text IS NULL") { stmt in
            bindText(stmt, 1, text)
            bindText(stmt, 2, model.rawValue)
            bindText(stmt, 3, chunkId.uuidString)
        }
    }

    func fetchTranscript(chunkId: UUID) throws -> Transcript? {
        try query(
            "SELECT \(Self.transcriptColumns) FROM transcript WHERE chunk_id = ? LIMIT 1",
            bind: { bindText($0, 1, chunkId.uuidString) },
            map: mapTranscript
        ).first
    }

    func fetchTranscripts(conversationId: UUID) throws -> [Transcript] {
        try query(
            "SELECT \(Self.transcriptColumns) FROM transcript WHERE conversation_id = ? ORDER BY created_at ASC",
            bind: { bindText($0, 1, conversationId.uuidString) },
            map: mapTranscript
        )
    }

    func fetchTranscripts(on day: Date) throws -> [Transcript] {
        let (start, end) = Self.dayBounds(day)
        return try query(
            "SELECT \(Self.transcriptColumns) FROM transcript WHERE created_at >= ? AND created_at < ? ORDER BY created_at ASC",
            bind: { stmt in
                sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
            },
            map: mapTranscript
        )
    }

    func fetchTimelineEntries(from start: Date, to end: Date) throws -> [TimelineEntry] {
        let entries = try query(
            """
            SELECT t.id, c.started_at, c.ended_at, t.text, t.sealed_text, t.conversation_id, c.avg_logprob
            FROM transcript t
            JOIN audio_chunk c ON t.chunk_id = c.id
            WHERE c.started_at >= ? AND c.started_at < ? AND (t.text != '' OR t.sealed_text IS NOT NULL)
            ORDER BY c.started_at DESC
            """,
            bind: { stmt in
                sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
            },
            map: { stmt in
                TimelineEntry(
                    id: UUID(uuidString: columnText(stmt, 0)) ?? UUID(),
                    startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                    endedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
                    text: TranscriptCleaner.clean(readable(stmt, text: 3, sealed: 4)),
                    conversationId: UUID(uuidString: columnText(stmt, 5)),
                    transcriptionConfidence: sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 6)
                )
            }
        ).filter { !$0.text.isEmpty }
        let refs = try fetchSpeakerRefs(segmentIDs: Set(entries.flatMap { SpeakerTurnLine.segmentIDs(in: $0.text) }))
        return entries.map { entry in
            var entry = entry
            entry.speakers = refs.filter { entry.text.contains($0.key.uuidString) }
            return entry
        }
    }

    // MARK: - Conversation

    private func mapConversation(_ stmt: OpaquePointer?) -> Conversation {
        let summary = readable(stmt, text: 3, sealed: 4)
        return Conversation(
            id: UUID(uuidString: columnText(stmt, 0)) ?? UUID(),
            startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
            endedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
            summary: summary.isEmpty ? nil : summary,
            liveSummary: sqlite3_column_type(stmt, 5) == SQLITE_NULL ? nil : columnText(stmt, 5)
        )
    }

    private static let conversationColumns = "id, started_at, ended_at, summary, sealed_summary, live_summary"

    func latestConversation() throws -> Conversation? {
        try query(
            "SELECT \(Self.conversationColumns) FROM conversation ORDER BY ended_at DESC LIMIT 1",
            map: mapConversation
        ).first
    }

    func insertConversation(_ conversation: Conversation) throws {
        try run("INSERT INTO conversation (id, started_at, ended_at) VALUES (?, ?, ?)") { stmt in
            bindText(stmt, 1, conversation.id.uuidString)
            sqlite3_bind_double(stmt, 2, conversation.startedAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 3, conversation.endedAt.timeIntervalSince1970)
        }
    }

    func extendConversation(id: UUID, to endedAt: Date) throws {
        try run("UPDATE conversation SET ended_at = MAX(ended_at, ?) WHERE id = ?") { stmt in
            sqlite3_bind_double(stmt, 1, endedAt.timeIntervalSince1970)
            bindText(stmt, 2, id.uuidString)
        }
    }

    /// Closed conversations (no speech since `endedBefore`) still waiting for a summary.
    func fetchConversationsNeedingSummary(endedBefore date: Date, maxAttempts: Int) throws -> [Conversation] {
        try query(
            """
            SELECT \(Self.conversationColumns) FROM conversation
            WHERE summary IS NULL AND sealed_summary IS NULL AND ended_at < ? AND summary_attempts < ?
            ORDER BY started_at ASC
            """,
            bind: { stmt in
                sqlite3_bind_double(stmt, 1, date.timeIntervalSince1970)
                sqlite3_bind_int(stmt, 2, Int32(maxAttempts))
            },
            map: mapConversation
        )
    }

    /// The rolling note for a conversation that is still going.
    func setConversationLiveSummary(id: UUID, summary: String) throws {
        try run("UPDATE conversation SET live_summary = ? WHERE id = ? AND summary IS NULL AND sealed_summary IS NULL") { stmt in
            bindText(stmt, 1, summary)
            bindText(stmt, 2, id.uuidString)
        }
    }

    func setConversationSummary(id: UUID, summary: String) throws {
        try run("UPDATE conversation SET summary = ?, live_summary = NULL WHERE id = ?") { stmt in
            bindText(stmt, 1, summary)
            bindText(stmt, 2, id.uuidString)
        }
    }

    func recordConversationSummaryFailure(id: UUID) throws {
        try run("UPDATE conversation SET summary_attempts = summary_attempts + 1 WHERE id = ?") { stmt in
            bindText(stmt, 1, id.uuidString)
        }
    }

    func fetchConversations(on day: Date) throws -> [Conversation] {
        let (start, end) = Self.dayBounds(day)
        return try query(
            "SELECT \(Self.conversationColumns) FROM conversation WHERE started_at >= ? AND started_at < ? ORDER BY started_at ASC",
            bind: { stmt in
                sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
            },
            map: mapConversation
        )
    }

    // MARK: - Speakers

    private static let profileColumns = "id, name, is_owner, sample_count, created_at, updated_at, centroid"

    private func mapProfile(_ stmt: OpaquePointer?) -> (SpeakerProfile, Data?) {
        (SpeakerProfile(
            id: UUID(uuidString: columnText(stmt, 0)) ?? UUID(),
            name: columnText(stmt, 1),
            isOwner: sqlite3_column_int(stmt, 2) != 0,
            sampleCount: Int(sqlite3_column_int(stmt, 3)),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
        ), columnBlob(stmt, 6))
    }

    /// Profiles with their sealed centroids, owner first.
    func fetchSpeakerProfiles() throws -> [(profile: SpeakerProfile, sealedCentroid: Data?)] {
        try query("SELECT \(Self.profileColumns) FROM speaker_profile ORDER BY is_owner DESC, created_at ASC", map: mapProfile)
            .map { (profile: $0.0, sealedCentroid: $0.1) }
    }

    func insertSpeakerProfile(_ profile: SpeakerProfile, sealedCentroid: Data) throws {
        try run("""
        INSERT INTO speaker_profile (id, name, is_owner, centroid, sample_count, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        """) { stmt in
            bindText(stmt, 1, profile.id.uuidString)
            bindText(stmt, 2, profile.name)
            sqlite3_bind_int(stmt, 3, profile.isOwner ? 1 : 0)
            bindBlob(stmt, 4, sealedCentroid)
            sqlite3_bind_int(stmt, 5, Int32(profile.sampleCount))
            sqlite3_bind_double(stmt, 6, profile.createdAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 7, profile.updatedAt.timeIntervalSince1970)
        }
    }

    func updateSpeakerCentroid(id: UUID, sealedCentroid: Data, sampleCount: Int) throws {
        try run("UPDATE speaker_profile SET centroid = ?, sample_count = ?, updated_at = ? WHERE id = ?") { stmt in
            bindBlob(stmt, 1, sealedCentroid)
            sqlite3_bind_int(stmt, 2, Int32(sampleCount))
            sqlite3_bind_double(stmt, 3, Date.now.timeIntervalSince1970)
            bindText(stmt, 4, id.uuidString)
        }
    }

    func renameSpeaker(id: UUID, to name: String) throws {
        try run("UPDATE speaker_profile SET name = ?, updated_at = ? WHERE id = ?") { stmt in
            bindText(stmt, 1, name)
            sqlite3_bind_double(stmt, 2, Date.now.timeIntervalSince1970)
            bindText(stmt, 3, id.uuidString)
        }
    }

    /// Deleting a voice turns its segments back into Unknown.
    func deleteSpeaker(id: UUID) throws {
        try run("UPDATE speaker_segment SET profile_id = NULL WHERE profile_id = ?") { bindText($0, 1, id.uuidString) }
        try run("UPDATE speaker_segment SET best_profile_id = NULL, best_similarity = NULL WHERE best_profile_id = ?") { bindText($0, 1, id.uuidString) }
        try run("DELETE FROM speaker_profile WHERE id = ?") { bindText($0, 1, id.uuidString) }
    }

    func insertSpeakerSegments(_ segments: [StoredSpeakerSegment]) throws {
        for segment in segments {
            try run("""
            INSERT OR REPLACE INTO speaker_segment
                (id, transcript_id, chunk_id, started_at, duration, profile_id, best_profile_id, best_similarity, embedding)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """) { stmt in
                bindText(stmt, 1, segment.id.uuidString)
                bindText(stmt, 2, segment.transcriptID.uuidString)
                bindText(stmt, 3, segment.chunkID.uuidString)
                sqlite3_bind_double(stmt, 4, segment.startedAt.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 5, segment.duration)
                bindOptionalText(stmt, 6, segment.profileID?.uuidString)
                bindOptionalText(stmt, 7, segment.bestProfileID?.uuidString)
                bindOptionalDouble(stmt, 8, segment.bestSimilarity.map(Double.init))
                if let embedding = segment.sealedEmbedding {
                    bindBlob(stmt, 9, embedding)
                } else {
                    sqlite3_bind_null(stmt, 9)
                }
            }
        }
    }

    func deleteSpeakerSegments(transcriptID: UUID) throws {
        try run("DELETE FROM speaker_segment WHERE transcript_id = ?") { bindText($0, 1, transcriptID.uuidString) }
    }

    /// Records a user-confirmed label as the segment's best match, so it
    /// isn't flagged as low confidence.
    func confirmSpeaker(_ profileID: UUID, forSegment id: UUID, similarity: Float) throws {
        try run("UPDATE speaker_segment SET profile_id = ?, best_profile_id = ?, best_similarity = ? WHERE id = ?") { stmt in
            bindText(stmt, 1, profileID.uuidString)
            bindText(stmt, 2, profileID.uuidString)
            sqlite3_bind_double(stmt, 3, Double(similarity))
            bindText(stmt, 4, id.uuidString)
        }
    }

    func setSpeaker(_ profileID: UUID?, forSegments ids: [UUID]) throws {
        for id in ids {
            try run("UPDATE speaker_segment SET profile_id = ? WHERE id = ?") { stmt in
                bindOptionalText(stmt, 1, profileID?.uuidString)
                bindText(stmt, 2, id.uuidString)
            }
        }
    }

    private static let segmentColumns = "id, transcript_id, chunk_id, started_at, duration, profile_id, best_profile_id, best_similarity, embedding"

    private func mapSegment(_ stmt: OpaquePointer?) -> StoredSpeakerSegment {
        StoredSpeakerSegment(
            id: UUID(uuidString: columnText(stmt, 0)) ?? UUID(),
            transcriptID: UUID(uuidString: columnText(stmt, 1)) ?? UUID(),
            chunkID: UUID(uuidString: columnText(stmt, 2)) ?? UUID(),
            startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3)),
            duration: sqlite3_column_double(stmt, 4),
            profileID: UUID(uuidString: columnText(stmt, 5)),
            bestProfileID: UUID(uuidString: columnText(stmt, 6)),
            bestSimilarity: sqlite3_column_type(stmt, 7) == SQLITE_NULL ? nil : Float(sqlite3_column_double(stmt, 7)),
            sealedEmbedding: columnBlob(stmt, 8)
        )
    }

    func fetchSpeakerSegment(id: UUID) throws -> StoredSpeakerSegment? {
        try query("SELECT \(Self.segmentColumns) FROM speaker_segment WHERE id = ?", bind: { bindText($0, 1, id.uuidString) }, map: mapSegment).first
    }

    /// Unknown segments of one day that still carry an embedding.
    func fetchUnknownSpeakerSegments(on day: Date) throws -> [StoredSpeakerSegment] {
        let (start, end) = Self.dayBounds(day)
        return try query(
            "SELECT \(Self.segmentColumns) FROM speaker_segment WHERE profile_id IS NULL AND embedding IS NOT NULL AND started_at >= ? AND started_at < ?",
            bind: { stmt in
                sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
            },
            map: mapSegment
        )
    }

    /// A conversation's segments in time order, with their embeddings.
    func fetchSpeakerSegments(conversationID: UUID) throws -> [StoredSpeakerSegment] {
        let columns = Self.segmentColumns.split(separator: ",").map { "s." + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")
        return try query(
            """
            SELECT \(columns) FROM speaker_segment s JOIN transcript t ON s.transcript_id = t.id
            WHERE t.conversation_id = ? ORDER BY s.started_at ASC
            """,
            bind: { bindText($0, 1, conversationID.uuidString) },
            map: mapSegment
        )
    }

    /// One day's segments without their embeddings, for Diagnostics.
    func fetchSpeakerSegments(on day: Date) throws -> [StoredSpeakerSegment] {
        let (start, end) = Self.dayBounds(day)
        return try query(
            "SELECT id, transcript_id, chunk_id, started_at, duration, profile_id, best_profile_id, best_similarity, NULL FROM speaker_segment WHERE started_at >= ? AND started_at < ?",
            bind: { stmt in
                sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
            },
            map: mapSegment
        )
    }

    /// Who each referenced segment belongs to, for rendering names.
    func fetchSpeakerRefs(segmentIDs: Set<UUID>) throws -> [UUID: SpeakerRef] {
        guard !segmentIDs.isEmpty else { return [:] }
        let profiles = Dictionary(uniqueKeysWithValues: try fetchSpeakerProfiles().map { ($0.profile.id, $0.profile) })
        var refs: [UUID: SpeakerRef] = [:]
        let ids = Array(segmentIDs)
        for start in stride(from: 0, to: ids.count, by: 400) {
            let batch = Array(ids[start..<min(start + 400, ids.count)])
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            let rows = try query(
                "SELECT id, profile_id, best_profile_id, best_similarity FROM speaker_segment WHERE id IN (\(placeholders))",
                bind: { stmt in
                    for (index, id) in batch.enumerated() { bindText(stmt, Int32(index + 1), id.uuidString) }
                },
                map: { stmt in
                    (UUID(uuidString: columnText(stmt, 0)), UUID(uuidString: columnText(stmt, 1)), UUID(uuidString: columnText(stmt, 2)),
                     sqlite3_column_type(stmt, 3) == SQLITE_NULL ? nil : Float(sqlite3_column_double(stmt, 3)))
                }
            )
            for case let (id?, profileID, bestProfileID, similarity) in rows {
                if let profileID, let profile = profiles[profileID] {
                    // A label that isn't the closest match came from smoothing.
                    let confidence: Float? = bestProfileID == profileID ? similarity : 0
                    refs[id] = SpeakerRef(profileID: profileID, name: profile.displayName, isOwner: profile.isOwner, confidence: confidence)
                } else {
                    refs[id] = .unknown
                }
            }
        }
        return refs
    }

    /// Voice embeddings are only needed for same-day relabelling; once a
    /// day is sealed they're deleted (assignments stay).
    func dropSpeakerEmbeddings(on day: Date) throws {
        let (start, end) = Self.dayBounds(day)
        try run("UPDATE speaker_segment SET embedding = NULL WHERE started_at >= ? AND started_at < ?") { stmt in
            sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
        }
    }

    /// Transcript text with segment references replaced by speaker names
    /// ("You: …", "Papa: …"), for the summarizer and commitment extraction.
    func renderSpeakers(_ text: String) -> String {
        let refs = (try? fetchSpeakerRefs(segmentIDs: SpeakerTurnLine.segmentIDs(in: text))) ?? [:]
        return SpeakerTurnLine.parse(text, speakers: refs)
            .map { line in line.speakerName.map { "\($0): \(line.text)" } ?? line.text }
            .joined(separator: "\n")
    }

    // MARK: - Commitment

    private static let commitmentColumns = "id, transcript_id, text, sealed_text, due_at, status"

    private func mapCommitment(_ stmt: OpaquePointer?) -> Commitment {
        Commitment(
            id: UUID(uuidString: columnText(stmt, 0)) ?? UUID(),
            transcriptId: UUID(uuidString: columnText(stmt, 1)) ?? UUID(),
            text: readable(stmt, text: 2, sealed: 3),
            dueAt: sqlite3_column_type(stmt, 4) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
            status: Commitment.Status(rawValue: columnText(stmt, 5)) ?? .suggested
        )
    }

    func insertCommitments(_ commitments: [Commitment]) throws {
        for commitment in commitments {
            try run("INSERT INTO commitment (id, transcript_id, text, due_at, status, created_at) VALUES (?, ?, ?, ?, ?, ?)") { stmt in
                bindText(stmt, 1, commitment.id.uuidString)
                bindText(stmt, 2, commitment.transcriptId.uuidString)
                bindText(stmt, 3, commitment.text)
                bindOptionalDate(stmt, 4, commitment.dueAt)
                bindText(stmt, 5, commitment.status.rawValue)
                sqlite3_bind_double(stmt, 6, Date.now.timeIntervalSince1970)
            }
        }
    }

    func updateCommitmentStatus(id: UUID, status: Commitment.Status) throws {
        try run("UPDATE commitment SET status = ? WHERE id = ?") { stmt in
            bindText(stmt, 1, status.rawValue)
            bindText(stmt, 2, id.uuidString)
        }
    }

    func updateCommitmentDueDate(id: UUID, dueAt: Date?) throws {
        try run("UPDATE commitment SET due_at = ? WHERE id = ?") { stmt in
            bindOptionalDate(stmt, 1, dueAt)
            bindText(stmt, 2, id.uuidString)
        }
    }

    func deleteCommitment(id: UUID) throws {
        try run("DELETE FROM commitment WHERE id = ?") { bindText($0, 1, id.uuidString) }
    }

    func fetchCommitment(id: UUID) throws -> Commitment? {
        try query(
            "SELECT \(Self.commitmentColumns) FROM commitment WHERE id = ?",
            bind: { bindText($0, 1, id.uuidString) },
            map: mapCommitment
        ).first
    }

    func fetchAllCommitments() throws -> [Commitment] {
        try query(
            "SELECT \(Self.commitmentColumns) FROM commitment WHERE status != 'dismissed' ORDER BY due_at IS NULL, due_at ASC",
            map: mapCommitment
        )
    }

    // MARK: - DailySummary

    func upsertDailySummary(_ summary: DailySummary) throws {
        let dayStart = Calendar.current.startOfDay(for: summary.date)
        let highlightsData = (try? JSONEncoder().encode(summary.highlights)) ?? Data()
        let highlightsJSON = String(data: highlightsData, encoding: .utf8) ?? "[]"
        try run("INSERT OR REPLACE INTO daily_summary (day_start, summary_text, highlights) VALUES (?, ?, ?)") { stmt in
            sqlite3_bind_double(stmt, 1, dayStart.timeIntervalSince1970)
            bindText(stmt, 2, summary.summaryText)
            bindText(stmt, 3, highlightsJSON)
        }
    }

    private func mapDailySummary(_ stmt: OpaquePointer?) -> DailySummary {
        let highlightsJSON = columnText(stmt, 2)
        let highlights = (try? JSONDecoder().decode([String].self, from: Data(highlightsJSON.utf8))) ?? []
        return DailySummary(
            date: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0)),
            summaryText: readable(stmt, text: 1, sealed: 3),
            highlights: highlights
        )
    }

    func fetchDailySummary(for day: Date) throws -> DailySummary? {
        let dayStart = Calendar.current.startOfDay(for: day)
        return try query(
            "SELECT day_start, summary_text, highlights, sealed FROM daily_summary WHERE day_start = ?",
            bind: { sqlite3_bind_double($0, 1, dayStart.timeIntervalSince1970) },
            map: mapDailySummary
        ).first
    }

    func fetchDailySummaries(since date: Date) throws -> [DailySummary] {
        try query(
            "SELECT day_start, summary_text, highlights, sealed FROM daily_summary WHERE day_start >= ? ORDER BY day_start DESC",
            bind: { sqlite3_bind_double($0, 1, date.timeIntervalSince1970) },
            map: mapDailySummary
        )
    }

    /// Start-of-day dates that have any transcript, newest first.
    func fetchDaysWithSpeech(since date: Date) throws -> [Date] {
        let stamps = try query(
            "SELECT created_at FROM transcript WHERE created_at >= ? ORDER BY created_at DESC",
            bind: { sqlite3_bind_double($0, 1, date.timeIntervalSince1970) },
            map: { Date(timeIntervalSince1970: sqlite3_column_double($0, 0)) }
        )
        var days: [Date] = []
        for stamp in stamps {
            let day = Calendar.current.startOfDay(for: stamp)
            if days.last != day {
                days.append(day)
            }
        }
        return days
    }

    // MARK: - Sealing

    /// Days before `today` that still hold plaintext and that the pipeline
    /// has finished with, oldest first.
    ///
    /// A day is finished when no chunk is still waiting for transcription or
    /// extraction, every conversation is summarized (or gave up), and the day
    /// summary exists. After `graceDays` a day is sealed regardless, so a
    /// stuck LLM can't keep text in plaintext forever.
    func daysReadyToSeal(before today: Date, graceDays: Int = 3, maxSummaryAttempts: Int) throws -> [Date] {
        let cutoff = today.timeIntervalSince1970
        let stamps = try query(
            """
            SELECT started_at FROM audio_chunk
                WHERE started_at < ?1 AND status IN ('extracted', 'failed') AND audio_sealed = 0 AND file_path != ''
            UNION ALL
            SELECT c.started_at FROM transcript t JOIN audio_chunk c ON c.id = t.chunk_id
                WHERE c.started_at < ?1 AND t.sealed_text IS NULL AND t.text != ''
            UNION ALL
            SELECT c.started_at FROM commitment m
                JOIN transcript t ON t.id = m.transcript_id JOIN audio_chunk c ON c.id = t.chunk_id
                WHERE c.started_at < ?1 AND m.sealed_text IS NULL AND m.text != ''
            UNION ALL
            SELECT started_at FROM conversation WHERE started_at < ?1 AND summary IS NOT NULL AND sealed_summary IS NULL
            UNION ALL
            SELECT started_at FROM conversation WHERE started_at < ?1 AND live_summary IS NOT NULL
            UNION ALL
            SELECT day_start FROM daily_summary WHERE day_start < ?1 AND sealed IS NULL AND summary_text != ''
            """,
            bind: { sqlite3_bind_double($0, 1, cutoff) },
            map: { sqlite3_column_double($0, 0) }
        )
        let calendar = Calendar.current
        let days = Set(stamps.map { calendar.startOfDay(for: Date(timeIntervalSince1970: $0)) })
        let graceStart = calendar.date(byAdding: .day, value: -graceDays, to: today) ?? today

        return try days.sorted().filter { day in
            if day < graceStart { return true }
            return try isDayFinished(day, maxSummaryAttempts: maxSummaryAttempts)
        }
    }

    private func isDayFinished(_ day: Date, maxSummaryAttempts: Int) throws -> Bool {
        let (start, end) = Self.dayBounds(day)
        let busy = try query(
            """
            SELECT
                (SELECT COUNT(*) FROM audio_chunk
                    WHERE started_at >= ?1 AND started_at < ?2 AND status IN ('recording', 'pending', 'transcribed')) +
                (SELECT COUNT(*) FROM conversation
                    WHERE started_at >= ?1 AND started_at < ?2
                    AND summary IS NULL AND sealed_summary IS NULL AND summary_attempts < ?3),
                (SELECT COUNT(*) FROM conversation WHERE started_at >= ?1 AND started_at < ?2),
                (SELECT COUNT(*) FROM daily_summary
                    WHERE day_start = ?1 AND (summary_text != '' OR sealed IS NOT NULL))
            """,
            bind: { stmt in
                sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
                sqlite3_bind_int(stmt, 3, Int32(maxSummaryAttempts))
            },
            map: { stmt in
                (Int(sqlite3_column_int(stmt, 0)), Int(sqlite3_column_int(stmt, 1)), Int(sqlite3_column_int(stmt, 2)))
            }
        ).first
        guard let (pending, conversations, summaries) = busy else { return false }
        return pending == 0 && (conversations == 0 || summaries > 0)
    }

    /// Moves one day's plaintext rows into boxes under that day's key.
    func sealRecords(on day: Date, in batch: Vault.Batch) throws -> Int {
        let (start, end) = Self.dayBounds(day)
        let bindDay: (OpaquePointer?) -> Void = { stmt in
            sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
        }
        var sealedCount = 0

        let transcripts = try query(
            """
            SELECT t.id, t.text FROM transcript t JOIN audio_chunk c ON c.id = t.chunk_id
            WHERE c.started_at >= ?1 AND c.started_at < ?2 AND t.sealed_text IS NULL AND t.text != ''
            """,
            bind: bindDay,
            map: { (columnText($0, 0), columnText($0, 1)) }
        )
        for (id, text) in transcripts {
            let box = try vault.seal(text, in: batch)
            try run("UPDATE transcript SET sealed_text = ?, text = '' WHERE id = ?") { stmt in
                bindBlob(stmt, 1, box)
                bindText(stmt, 2, id)
            }
            sealedCount += 1
        }

        let commitments = try query(
            """
            SELECT m.id, m.text FROM commitment m
            JOIN transcript t ON t.id = m.transcript_id JOIN audio_chunk c ON c.id = t.chunk_id
            WHERE c.started_at >= ?1 AND c.started_at < ?2 AND m.sealed_text IS NULL AND m.text != ''
            """,
            bind: bindDay,
            map: { (columnText($0, 0), columnText($0, 1)) }
        )
        for (id, text) in commitments {
            let box = try vault.seal(text, in: batch)
            try run("UPDATE commitment SET sealed_text = ?, text = '' WHERE id = ?") { stmt in
                bindBlob(stmt, 1, box)
                bindText(stmt, 2, id)
            }
            sealedCount += 1
        }

        let conversations = try query(
            """
            SELECT id, summary FROM conversation
            WHERE started_at >= ?1 AND started_at < ?2 AND summary IS NOT NULL AND sealed_summary IS NULL
            """,
            bind: bindDay,
            map: { (columnText($0, 0), columnText($0, 1)) }
        )
        for (id, summary) in conversations {
            let box = try vault.seal(summary, in: batch)
            try run("UPDATE conversation SET sealed_summary = ?, summary = NULL, live_summary = NULL WHERE id = ?") { stmt in
                bindBlob(stmt, 1, box)
                bindText(stmt, 2, id)
            }
            sealedCount += 1
        }

        let summaries = try query(
            "SELECT summary_text FROM daily_summary WHERE day_start = ?1 AND sealed IS NULL AND summary_text != ''",
            bind: bindDay,
            map: { columnText($0, 0) }
        )
        for text in summaries {
            let box = try vault.seal(text, in: batch)
            try run("UPDATE daily_summary SET sealed = ?, summary_text = '' WHERE day_start = ?") { stmt in
                bindBlob(stmt, 1, box)
                sqlite3_bind_double(stmt, 2, start.timeIntervalSince1970)
            }
            sealedCount += 1
        }
        return sealedCount
    }

    /// Live notes are plaintext working copies; none survive their day's sealing.
    func clearLiveSummaries(on day: Date) throws {
        let (start, end) = Self.dayBounds(day)
        try run("UPDATE conversation SET live_summary = NULL WHERE started_at >= ? AND started_at < ?") { stmt in
            sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
        }
    }

    /// Finished chunks of one day whose audio file is still plaintext.
    func fetchUnsealedAudio(on day: Date) throws -> [AudioChunk] {
        let (start, end) = Self.dayBounds(day)
        return try query(
            """
            SELECT \(Self.chunkColumns) FROM audio_chunk
            WHERE started_at >= ? AND started_at < ? AND status IN ('extracted', 'failed')
            AND audio_sealed = 0 AND file_path != ''
            """,
            bind: { stmt in
                sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
                sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
            },
            map: mapChunk
        )
    }

    /// Creates a day key and stores both of its wrapped copies.
    func makeStoredBatch(for day: Date) throws -> Vault.Batch {
        let batch = try vault.makeBatch()
        try run("INSERT INTO seal_batch (id, sealed_key, recovery_key, day_start, created_at) VALUES (?, ?, ?, ?, ?)") { stmt in
            bindText(stmt, 1, batch.id.uuidString)
            bindBlob(stmt, 2, batch.sealedKey)
            if let recovery = batch.recoveryKey {
                bindBlob(stmt, 3, recovery)
            } else {
                sqlite3_bind_null(stmt, 3)
            }
            sqlite3_bind_double(stmt, 4, Calendar.current.startOfDay(for: day).timeIntervalSince1970)
            sqlite3_bind_double(stmt, 5, Date.now.timeIntervalSince1970)
        }
        return batch
    }

    fileprivate func sealedBatchKey(_ id: UUID) -> Data? {
        (try? query(
            "SELECT sealed_key FROM seal_batch WHERE id = ?",
            bind: { bindText($0, 1, id.uuidString) },
            map: { columnBlob($0, 0) }
        ))?.first ?? nil
    }

    func fetchBatchIds() throws -> [UUID] {
        try query("SELECT id FROM seal_batch") { UUID(uuidString: columnText($0, 0)) }.compactMap { $0 }
    }

    /// Day keys wrapped to the recovery key, for recovery after the device key is lost.
    func fetchRecoveryWrappedBatches() throws -> [(id: UUID, recoveryKey: Data)] {
        try query("SELECT id, recovery_key FROM seal_batch WHERE recovery_key IS NOT NULL") { stmt in
            (UUID(uuidString: columnText(stmt, 0)), columnBlob(stmt, 1))
        }.compactMap { id, key in
            guard let id, let key else { return nil }
            return (id, key)
        }
    }

    func countBatchesWithoutRecovery() throws -> Int {
        try query("SELECT COUNT(*) FROM seal_batch WHERE recovery_key IS NULL") { Int(sqlite3_column_int($0, 0)) }.first ?? 0
    }

    func setBatchRecoveryKey(id: UUID, recoveryKey: Data) throws {
        try run("UPDATE seal_batch SET recovery_key = ? WHERE id = ?") { stmt in
            bindBlob(stmt, 1, recoveryKey)
            bindText(stmt, 2, id.uuidString)
        }
    }

    func setBatchSealedKey(id: UUID, sealedKey: Data) throws {
        try run("UPDATE seal_batch SET sealed_key = ? WHERE id = ?") { stmt in
            bindBlob(stmt, 1, sealedKey)
            bindText(stmt, 2, id.uuidString)
        }
    }

    func plaintextRecordCount() throws -> Int {
        try query("""
        SELECT
            (SELECT COUNT(*) FROM transcript WHERE sealed_text IS NULL AND text != '') +
            (SELECT COUNT(*) FROM commitment WHERE sealed_text IS NULL AND text != '')
        """) { Int(sqlite3_column_int($0, 0)) }.first ?? 0
    }

    // MARK: - Helpers

    static func dayBounds(_ day: Date) -> (Date, Date) {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
        return (start, end)
    }

    private func run(_ sql: String, bind: (OpaquePointer?) -> Void) throws {
        try lock.withLock {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }
            bind(stmt)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
        }
    }

    private func query<T>(_ sql: String, map: (OpaquePointer?) -> T) throws -> [T] {
        try query(sql, bind: { _ in }, map: map)
    }

    private func query<T>(_ sql: String, bind: (OpaquePointer?) -> Void, map: (OpaquePointer?) -> T) throws -> [T] {
        try lock.withLock {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw DatabaseError.prepareFailed(lastErrorMessage())
            }
            defer { sqlite3_finalize(stmt) }
            bind(stmt)
            var results: [T] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                results.append(map(stmt))
            }
            return results
        }
    }

    private func lastErrorMessage() -> String {
        guard let cString = sqlite3_errmsg(db) else { return "unknown error" }
        return String(cString: cString)
    }
}

nonisolated private func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String) {
    sqlite3_bind_text(stmt, index, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
}

nonisolated private func bindOptionalText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String?) {
    if let value {
        bindText(stmt, index, value)
    } else {
        sqlite3_bind_null(stmt, index)
    }
}

nonisolated private func bindOptionalDouble(_ stmt: OpaquePointer?, _ index: Int32, _ value: Double?) {
    if let value {
        sqlite3_bind_double(stmt, index, value)
    } else {
        sqlite3_bind_null(stmt, index)
    }
}

nonisolated private func bindOptionalDate(_ stmt: OpaquePointer?, _ index: Int32, _ value: Date?) {
    if let value {
        sqlite3_bind_double(stmt, index, value.timeIntervalSince1970)
    } else {
        sqlite3_bind_null(stmt, index)
    }
}

nonisolated private func bindBlob(_ stmt: OpaquePointer?, _ index: Int32, _ data: Data) {
    _ = data.withUnsafeBytes { buffer in
        sqlite3_bind_blob(stmt, index, buffer.baseAddress, Int32(buffer.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
}

nonisolated private func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String {
    guard let cString = sqlite3_column_text(stmt, index) else { return "" }
    return String(cString: cString)
}

nonisolated private func columnBlob(_ stmt: OpaquePointer?, _ index: Int32) -> Data? {
    guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
          let bytes = sqlite3_column_blob(stmt, index) else { return nil }
    return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, index)))
}
