import BackgroundTasks
import Foundation

/// The overnight pass, run as a BGProcessingTask while the phone charges:
/// 1. finish the live queue,
/// 2. re-transcribe finished days with the accurate model,
/// 3. build each finished day's summary from its conversation summaries,
/// 4. seal finished days, then delete audio past the retention window.
///
/// The same pass (minus re-transcription) also runs when the app opens,
/// because iOS doesn't guarantee the background task ever runs.
nonisolated struct NightlyJob: Sendable {
    static let identifier = "com.alldayrecorder.nightly"

    let database: RecordingDatabase
    let pipeline: LivePipeline
    let summarizer: Summarizer
    let vault: Vault
    let registry: SpeakerRegistry

    func run(retranscribe: Bool) async {
        await pipeline.drainNow()
        guard !Task.isCancelled else { return }

        if retranscribe, let accurate = TranscriberProvider.overnight(quality: AppSettings.transcriptionQuality) {
            await retranscribeFinishedDays(with: accurate)
            await pipeline.drainNow()
        }
        guard !Task.isCancelled else { return }

        await summarizeFinishedDays()
        guard !Task.isCancelled else { return }

        SealJob(database: database, vault: vault).sealFinishedDays()
        RetentionManager(database: database).deleteAudio(olderThanDays: AppSettings.audioRetentionDays)
    }

    private func retranscribeFinishedDays(with transcriber: Transcriber) async {
        let startOfToday = Calendar.current.startOfDay(for: .now)
        let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: startOfToday) ?? startOfToday
        guard let chunks = try? database.fetchChunks(between: weekAgo, and: startOfToday) else { return }
        var touchedConversations = Set<UUID>()
        // Chunks come in time order, so each conversation's active speaker
        // evolves the same way it did live.
        var speakerStates: [UUID: SpeakerAttributor.State] = [:]
        let speakers = SpeakerTranscriptBuilder(database: database, registry: registry)

        for chunk in chunks where chunk.status == .extracted && !chunk.isAudioSealed && !chunk.filePath.isEmpty {
            // Re-running the large model on a charging phone is the hottest
            // thing the app does; the rest waits for the next night.
            guard !Task.isCancelled, !PowerGuard.isHot else { break }
            guard let transcript = try? database.fetchTranscript(chunkId: chunk.id),
                  transcript.model != .large,
                  FileManager.default.fileExists(atPath: chunk.filePath),
                  let output = try? await transcriber.transcribe(URL(fileURLWithPath: chunk.filePath)),
                  !output.text.isEmpty else { continue }
            var state = transcript.conversationId.flatMap { speakerStates[$0] } ?? .init()
            try? database.deleteSpeakerSegments(transcriptID: transcript.id)
            let text = speakers.build(output, transcriptID: transcript.id, chunk: chunk, state: &state)
            if let conversation = transcript.conversationId {
                speakerStates[conversation] = state
            }
            try? database.replaceTranscriptText(chunkId: chunk.id, text: text, model: output.model)
            if let stats = output.stats {
                try? database.setChunkSTTStats(id: chunk.id, stats: stats)
            }
            if let conversation = transcript.conversationId {
                touchedConversations.insert(conversation)
            }
        }

        for id in touchedConversations {
            registry.reattribute(conversation: id)
            guard let transcripts = try? database.fetchTranscripts(conversationId: id),
                  let note = try? await summarizer.summarizeConversation(transcripts.map { transcript in
                      var named = transcript
                      named.text = database.renderSpeakers(transcript.text)
                      return named
                  }) else { continue }
            try? database.setConversationSummary(id: id, summary: note.encoded)
        }
    }

    private func summarizeFinishedDays() async {
        let startOfToday = Calendar.current.startOfDay(for: .now)
        let monthAgo = Calendar.current.date(byAdding: .day, value: -30, to: startOfToday) ?? startOfToday
        guard let days = try? database.fetchDaysWithSpeech(since: monthAgo) else { return }

        for day in days where day < startOfToday {
            guard !Task.isCancelled else { return }
            if let existing = try? database.fetchDailySummary(for: day), !existing.summaryText.isEmpty {
                continue
            }
            guard let conversations = try? database.fetchConversations(on: day), !conversations.isEmpty else { continue }
            let summaries = conversations.compactMap { conversation -> String? in
                guard let note = conversation.note else { return nil }
                return note.title.isEmpty ? note.summary : "\(note.title): \(note.summary)"
            }
            // Wait for every conversation summary; the next pass will try again.
            guard summaries.count == conversations.count else { continue }
            do {
                let daily = try await summarizer.summarizeDay(day, conversationSummaries: summaries)
                try database.upsertDailySummary(daily)
            } catch SummarizerError.modelUnavailable {
                let fallback = DailySummary(date: day, summaryText: summaries.joined(separator: " "), highlights: [])
                try? database.upsertDailySummary(fallback)
            } catch {
                return
            }
        }
    }

    /// Must run before the app finishes launching, and before `schedule()`:
    /// iOS throws if a request is submitted for an unregistered identifier.
    @MainActor
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            let work = Task { @MainActor in
                await AppEngine.shared.runNightly()
                task.setTaskCompleted(success: !Task.isCancelled)
            }
            task.expirationHandler = {
                work.cancel()
            }
        }
    }

    /// Asks for the next run tomorrow morning while charging.
    static func schedule() {
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = false
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: .now)) ?? .now
        request.earliestBeginDate = calendar.date(bySettingHour: 2, minute: 0, second: 0, of: tomorrow)
        BGTaskScheduler.shared.submitTaskRequest(request) { _ in }
    }
}
