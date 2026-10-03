import Foundation

/// Processes each chunk as soon as it closes:
/// pending → transcribe → transcribed → keyword filter → LLM extract → extracted.
/// Closed conversations then get a short summary.
///
/// All state lives in the database, so after a crash or app kill the next
/// `kick()` picks up exactly where things stopped. Commitments run before
/// summaries because Foundation Models is rate-limited in the background.
actor LivePipeline {
    static let conversationGap: TimeInterval = 4 * 60
    static let maxAttempts = 3
    /// How often the open conversation's live note is rewritten while new
    /// speech keeps arriving. Foundation Models is rate-limited, so not on
    /// every chunk.
    static let liveNoteInterval: TimeInterval = 2 * 60

    private let database: RecordingDatabase
    private let summarizer: Summarizer
    private let scheduler: CommitmentScheduler
    private let powerGuard: PowerGuard
    private let transcriber: Transcriber
    private let registry: SpeakerRegistry
    private let speakers: SpeakerTranscriptBuilder

    private var isDraining = false
    private var needsAnotherPass = false
    private var llmBlockedUntil: Date?
    private var wakeTask: Task<Void, Never>?
    private var onChange: (@Sendable () -> Void)?
    /// The active speaker and any pending switch, per open conversation.
    private var speakerStates: [UUID: SpeakerAttributor.State] = [:]
    /// When each open conversation's live note was last written, and from
    /// how many transcripts.
    private var liveNotes: [UUID: (writtenAt: Date, transcriptCount: Int)] = [:]

    init(
        database: RecordingDatabase,
        summarizer: Summarizer,
        scheduler: CommitmentScheduler,
        powerGuard: PowerGuard,
        transcriber: Transcriber,
        registry: SpeakerRegistry
    ) {
        self.database = database
        self.summarizer = summarizer
        self.scheduler = scheduler
        self.powerGuard = powerGuard
        self.transcriber = transcriber
        self.registry = registry
        self.speakers = SpeakerTranscriptBuilder(database: database, registry: registry)
    }

    func setOnChange(_ handler: @escaping @Sendable () -> Void) {
        onChange = handler
    }

    /// Diagnostics: when the LLM is next allowed to run, if it's backing off.
    var rateLimitedUntil: Date? {
        guard let until = llmBlockedUntil, until > .now else { return nil }
        return until
    }

    var isBusy: Bool { isDraining }

    /// Starts a pass, or queues one if a pass is already running.
    func kick() {
        if isDraining {
            needsAnotherPass = true
            return
        }
        isDraining = true
        Task { await self.drain() }
    }

    /// Runs a full pass and waits for it, for the overnight job.
    func drainNow() async {
        while isDraining {
            try? await Task.sleep(for: .milliseconds(200))
        }
        isDraining = true
        await drain()
    }

    // MARK: - Pass

    private func drain() async {
        repeat {
            needsAnotherPass = false
            guard powerGuard.allowsLiveProcessing else { break }
            await transcribePending()
            await extractCommitments()
            await refreshLiveNote()
            await summarizeClosedConversations()
        } while needsAnotherPass
        await scheduler.removeExpiredSuggestions()
        isDraining = false
        scheduleWake()
    }

    private func transcribePending() async {
        guard let chunks = try? database.fetchChunks(status: .pending) else { return }
        for chunk in chunks {
            guard powerGuard.allowsLiveProcessing else { return }
            guard !chunk.filePath.isEmpty, FileManager.default.fileExists(atPath: chunk.filePath) else {
                try? database.recordChunkFailure(id: chunk.id, maxAttempts: 1, error: "Audio file not found at \(chunk.filePath)")
                continue
            }
            do {
                let output = try await transcriber.transcribe(URL(fileURLWithPath: chunk.filePath))
                if let stats = output.stats {
                    try? database.setChunkSTTStats(id: chunk.id, stats: stats)
                }
                guard !output.text.isEmpty else {
                    // Speech-like noise with no words: nothing to keep.
                    try database.updateChunkStatus(id: chunk.id, status: .extracted)
                    continue
                }
                let conversationID = try assignConversation(for: chunk)
                let transcriptID = UUID()
                var speakerState = speakerStates[conversationID] ?? .init()
                let text = speakers.build(output, transcriptID: transcriptID, chunk: chunk, state: &speakerState)
                speakerStates[conversationID] = speakerState
                try database.insertTranscript(Transcript(
                    id: transcriptID,
                    chunkId: chunk.id,
                    conversationId: conversationID,
                    text: text,
                    language: output.language,
                    model: output.model,
                    createdAt: chunk.startedAt
                ))
                try database.updateChunkStatus(id: chunk.id, status: .transcribed)
                onChange?()
            } catch {
                try? database.recordChunkFailure(id: chunk.id, maxAttempts: Self.maxAttempts, error: String(describing: error))
            }
        }
    }

    /// Transcript text with speaker names ("You: …") for the LLM, which
    /// needs to know whose words a promise was.
    private func named(_ transcript: Transcript) -> Transcript {
        var named = transcript
        named.text = database.renderSpeakers(transcript.text)
        return named
    }

    /// Joins the latest conversation if this chunk started within the gap,
    /// otherwise opens a new one.
    private func assignConversation(for chunk: AudioChunk) throws -> UUID {
        if let latest = try database.latestConversation(),
           chunk.startedAt.timeIntervalSince(latest.endedAt) <= Self.conversationGap,
           latest.summary == nil {
            try database.extendConversation(id: latest.id, to: chunk.endedAt)
            return latest.id
        }
        let conversation = Conversation(id: UUID(), startedAt: chunk.startedAt, endedAt: chunk.endedAt, summary: nil)
        try database.insertConversation(conversation)
        return conversation.id
    }

    private func extractCommitments() async {
        guard !isLLMBlocked, let chunks = try? database.fetchChunks(status: .transcribed) else { return }
        for chunk in chunks {
            guard powerGuard.allowsLiveProcessing, !isLLMBlocked else { return }
            guard let transcript = try? database.fetchTranscript(chunkId: chunk.id) else {
                try? database.updateChunkStatus(id: chunk.id, status: .extracted)
                continue
            }
            // Stage 1: cheap keyword filter on every transcript.
            guard let window = CommitmentDetector.candidateWindow(in: named(transcript).text) else {
                try? database.updateChunkStatus(id: chunk.id, status: .extracted)
                continue
            }
            // Stage 2: the LLM sees only the matched lines plus their neighbours.
            var candidate = transcript
            candidate.text = window
            do {
                let found = try await summarizer.extractCommitments(candidate, saidAt: chunk.startedAt)
                try await store(found)
                try database.updateChunkStatus(id: chunk.id, status: .extracted)
            } catch SummarizerError.rateLimited(let retryAfter) {
                llmBlockedUntil = retryAfter ?? Date.now.addingTimeInterval(5 * 60)
                return
            } catch SummarizerError.modelUnavailable {
                // No Apple Intelligence: still surface what the keyword filter found.
                let fallback = CommitmentDetector.splitSentences(window)
                    .filter(CommitmentDetector.matches)
                    .map { Commitment(id: UUID(), transcriptId: transcript.id, text: $0, dueAt: nil, status: .suggested) }
                try? await store(fallback)
                try? database.updateChunkStatus(id: chunk.id, status: .extracted)
            } catch {
                try? database.recordChunkFailure(id: chunk.id, maxAttempts: Self.maxAttempts)
            }
        }
    }

    private func store(_ commitments: [Commitment]) async throws {
        guard !commitments.isEmpty else { return }
        try database.insertCommitments(commitments)
        for commitment in commitments {
            await scheduler.suggest(commitment)
        }
        onChange?()
    }

    /// Rewrites the note for the conversation that's still going, so the
    /// Today screen fills in while you talk.
    private func refreshLiveNote() async {
        guard !isLLMBlocked, powerGuard.allowsOptionalWork,
              let open = try? database.latestConversation(), open.isOpen,
              Date.now.timeIntervalSince(open.endedAt) <= Self.conversationGap,
              let transcripts = try? database.fetchTranscripts(conversationId: open.id),
              !transcripts.isEmpty else { return }

        if let last = liveNotes[open.id] {
            guard transcripts.count > last.transcriptCount,
                  Date.now.timeIntervalSince(last.writtenAt) >= Self.liveNoteInterval else { return }
        }
        do {
            let note = try await summarizer.summarizeConversation(transcripts.map(named))
            try database.setConversationLiveSummary(id: open.id, summary: note.encoded)
            liveNotes[open.id] = (.now, transcripts.count)
            onChange?()
        } catch SummarizerError.rateLimited(let retryAfter) {
            llmBlockedUntil = retryAfter ?? Date.now.addingTimeInterval(5 * 60)
        } catch SummarizerError.modelUnavailable {
            let excerpt = SpeakerTurnLine.plainText(transcripts.last?.text ?? "")
            try? database.setConversationLiveSummary(
                id: open.id,
                summary: ConversationNote(title: "", summary: String(excerpt.prefix(200)), bullets: []).encoded
            )
            liveNotes[open.id] = (.now, transcripts.count)
            onChange?()
        } catch {
            // Try again with the next chunk.
            liveNotes[open.id] = (.now, transcripts.count)
        }
    }

    private func summarizeClosedConversations() async {
        guard !isLLMBlocked else { return }
        let closedBefore = Date.now.addingTimeInterval(-Self.conversationGap)
        guard let conversations = try? database.fetchConversationsNeedingSummary(
            endedBefore: closedBefore,
            maxAttempts: Self.maxAttempts
        ) else { return }

        for conversation in conversations {
            guard powerGuard.allowsLiveProcessing, !isLLMBlocked else { return }
            // Settle who said what before the summary is written. Only
            // Unknown lines change, so running it again on a retry is harmless.
            if registry.reattribute(conversation: conversation.id) > 0 {
                onChange?()
            }
            guard let transcripts = try? database.fetchTranscripts(conversationId: conversation.id),
                  !transcripts.isEmpty else {
                try? database.recordConversationSummaryFailure(id: conversation.id)
                continue
            }
            do {
                let note = try await summarizer.summarizeConversation(transcripts.map(named))
                try database.setConversationSummary(id: conversation.id, summary: note.encoded)
                forget(conversation.id)
                onChange?()
            } catch SummarizerError.rateLimited(let retryAfter) {
                llmBlockedUntil = retryAfter ?? Date.now.addingTimeInterval(5 * 60)
                return
            } catch SummarizerError.modelUnavailable {
                let excerpt = transcripts.map { SpeakerTurnLine.plainText($0.text) }.joined(separator: " ")
                let note = ConversationNote(title: "", summary: String(excerpt.prefix(240)), bullets: [])
                try? database.setConversationSummary(id: conversation.id, summary: note.encoded)
                forget(conversation.id)
                onChange?()
            } catch {
                try? database.recordConversationSummaryFailure(id: conversation.id)
            }
        }
    }

    /// Drops a closed conversation's voices and live-note bookkeeping.
    private func forget(_ conversation: UUID) {
        speakerStates[conversation] = nil
        liveNotes[conversation] = nil
    }

    private var isLLMBlocked: Bool {
        guard let until = llmBlockedUntil else { return false }
        if until <= .now {
            llmBlockedUntil = nil
            return false
        }
        return true
    }

    /// Wakes up again when a rate limit expires or the open conversation closes.
    private func scheduleWake() {
        wakeTask?.cancel()
        var next: Date?
        if let until = llmBlockedUntil {
            next = until
        }
        if let latest = try? database.latestConversation(), latest.summary == nil {
            let closes = latest.endedAt.addingTimeInterval(Self.conversationGap + 5)
            if closes > .now {
                next = min(next ?? closes, closes)
            }
            // New speech arrived since the live note was written: refresh it
            // when the interval is up, even if no further chunk comes.
            if let last = liveNotes[latest.id],
               let count = try? database.fetchTranscripts(conversationId: latest.id).count,
               count > last.transcriptCount {
                let due = max(last.writtenAt.addingTimeInterval(Self.liveNoteInterval), .now)
                next = min(next ?? due, due)
            }
        }
        guard let next else { return }
        wakeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(next.timeIntervalSinceNow, 1)))
            guard !Task.isCancelled else { return }
            await self?.kick()
        }
    }
}
