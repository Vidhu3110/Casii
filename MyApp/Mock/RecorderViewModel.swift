import AVFoundation
import Foundation
import Observation
import UIKit

enum PauseReason: Equatable {
    case none
    case untilTime(Date)
    case indefinite
}

/// The single source of state for every screen.
///
/// `init(engine:)` reads and writes the real engine; `init(simulatesAudio:)`
/// fills it with mock data so every screen still works in #Preview.
@MainActor
@Observable
final class RecorderViewModel {
    var isListening: Bool
    var listenedDuration: TimeInterval
    var audioLevel: Double
    var pauseReason: PauseReason = .none
    /// Why listening isn't running when the user expects it to be.
    var problem: String?
    /// Listening is on, but iOS is giving the app silence.
    var micIsSilent = false

    var moments: [TimelineEntry]
    /// Today's conversations, newest first; the first may still be going.
    var conversations: [Conversation]
    var archivedMoments: [TimelineEntry]
    var suggestedCommitments: [Commitment]
    var confirmedCommitments: [Commitment]
    var pastDays: [DailySummary]
    /// Enrolled voices, owner first.
    var profiles: [SpeakerProfile]

    @ObservationIgnored let engine: AppEngine?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var isSpeaking = false
    @ObservationIgnored private var sessionStart: Date?
    @ObservationIgnored private var archiveLoadedFor: Date?

    /// Mock data for previews.
    init(simulatesAudio: Bool = true) {
        engine = nil
        isListening = true
        listenedDuration = 3 * 3600 + 12 * 60
        audioLevel = 0.5
        moments = Self.mockMoments
        conversations = Self.mockConversations
        archivedMoments = Self.mockArchive.flatMap { $0 }
        suggestedCommitments = Self.mockSuggested
        confirmedCommitments = Self.mockConfirmed
        pastDays = Self.mockDays
        profiles = Self.mockProfiles
        guard simulatesAudio else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                guard self?.advanceMockAudio() == true else { return }
                try? await Task.sleep(for: .milliseconds(90))
            }
        }
    }

    /// Live data from the engine.
    init(engine: AppEngine) {
        self.engine = engine
        isListening = false
        listenedDuration = ListeningLog.total(on: .now)
        audioLevel = 0
        moments = []
        conversations = []
        archivedMoments = []
        suggestedCommitments = []
        confirmedCommitments = []
        pastDays = []
        profiles = []
        if let until = UserDefaults.standard.object(forKey: AppSettings.Key.pauseUntil) as? Date, until > .now {
            pauseReason = .untilTime(until)
        } else if !UserDefaults.standard.bool(forKey: AppSettings.Key.wantsListening) {
            pauseReason = .indefinite
        }

        engine.onDataChanged = { [weak self] in self?.reload() }
        engine.onAudioLevel = { [weak self] level in
            guard let self, self.isListening else { return }
            self.audioLevel += (level - self.audioLevel) * 0.5
        }
        engine.onSilentInputChanged = { [weak self] silent in
            self?.micIsSilent = silent
        }
        engine.onCaptureStopped = { [weak self] message in
            self?.captureEnded()
            self?.problem = message
        }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                self?.tick()
            }
        }
    }

    deinit {
        tickTask?.cancel()
    }

    var isPreview: Bool { engine == nil }

    // MARK: - App lifecycle

    /// After unlock and whenever the app returns to the foreground.
    func appBecameActive() {
        guard let engine else { return }
        engine.launch()
        if case .untilTime(let until) = pauseReason, until <= .now {
            pauseReason = .none
            UserDefaults.standard.removeObject(forKey: AppSettings.Key.pauseUntil)
        }
        // iOS won't start the mic from the background, so a session that
        // stopped while backgrounded resumes the next time the app opens.
        if pauseReason == .none,
           UserDefaults.standard.bool(forKey: AppSettings.Key.wantsListening),
           !engine.isCapturing {
            resume()
        }
        reload(includeArchive: true)
        Task {
            await engine.runForegroundCatchUp()
            reload(includeArchive: true)
        }
    }

    /// Creates the recovery key and returns it for one-time display.
    func makeRecoveryKey() async -> String {
        guard let engine else { return RecoveryKey.generate().displayString }
        return await engine.installNewRecoveryKey().displayString
    }

    var hasRecoveryKey: Bool {
        engine?.hasRecoveryKey ?? true
    }

    /// Drops decrypted text from memory when the app locks.
    func lockDown() {
        guard engine != nil else { return }
        moments = []
        conversations = []
        archivedMoments = []
        suggestedCommitments = []
        confirmedCommitments = []
        pastDays = []
        archiveLoadedFor = nil
    }

    func reload(includeArchive: Bool = false) {
        guard let engine else { return }
        let database = engine.database
        let (startOfToday, endOfToday) = RecordingDatabase.dayBounds(.now)
        let archiveStart = Calendar.current.date(byAdding: .day, value: -60, to: startOfToday) ?? startOfToday

        moments = (try? database.fetchTimelineEntries(from: startOfToday, to: endOfToday)) ?? []
        conversations = ((try? database.fetchConversations(on: .now)) ?? []).reversed()
        // Past days only change overnight; re-reading them on every chunk would
        // mean decrypting the whole archive each time.
        if includeArchive || archiveLoadedFor != startOfToday {
            archivedMoments = (try? database.fetchTimelineEntries(from: archiveStart, to: startOfToday)) ?? []
            archiveLoadedFor = startOfToday
        }

        profiles = engine.speakerProfiles()

        let commitments = (try? database.fetchAllCommitments()) ?? []
        suggestedCommitments = commitments.filter { $0.status == .suggested }
        confirmedCommitments = commitments.filter { $0.status == .confirmed || $0.status == .done }

        var summaries: [Date: DailySummary] = [:]
        for summary in (try? database.fetchDailySummaries(since: archiveStart)) ?? [] {
            summaries[Calendar.current.startOfDay(for: summary.date)] = summary
        }
        let days = ((try? database.fetchDaysWithSpeech(since: archiveStart)) ?? []).filter { $0 < startOfToday }
        pastDays = days.map { day in
            if let summary = summaries[day], !summary.summaryText.isEmpty {
                return summary
            }
            return DailySummary(date: day, summaryText: String(localized: "This day's summary arrives overnight."), highlights: [])
        }
        listenedDuration = currentListenedDuration
    }

    private func tick() {
        guard engine != nil else { return }
        listenedDuration = currentListenedDuration
        if case .untilTime(let until) = pauseReason, until <= .now {
            // Can only restart from the foreground; the reminder asks the user to open the app.
            if UIApplication.shared.applicationState == .active {
                resume()
            }
        }
    }

    private var currentListenedDuration: TimeInterval {
        let stored = ListeningLog.total(on: .now)
        guard let sessionStart else { return stored }
        let todayStart = Calendar.current.startOfDay(for: .now)
        return stored + Date.now.timeIntervalSince(max(sessionStart, todayStart))
    }

    // MARK: - Listening state

    var statusText: String {
        if isListening && micIsSilent {
            return String(localized: "Mic is silent · another app may be using it")
        }
        if isListening {
            return "Listening · \(Self.formattedDuration(listenedDuration)) today"
        }
        if let problem {
            return problem
        }
        if case .untilTime(let date) = pauseReason {
            return "Paused until \(date.formatted(date: .omitted, time: .shortened))"
        }
        return "Paused · tap to resume"
    }

    var compactStatusText: String {
        if isListening && micIsSilent {
            return String(localized: "Mic silent · another app using it?")
        }
        if isListening {
            return "Listening · \(Self.formattedDuration(listenedDuration))"
        }
        if let problem {
            return problem
        }
        if case .untilTime(let date) = pauseReason {
            return "Paused until \(date.formatted(date: .omitted, time: .shortened))"
        }
        return "Paused"
    }

    func toggleListening() {
        if isListening {
            pauseIndefinitely()
        } else {
            resume()
        }
    }

    func resume() {
        pauseReason = .none
        guard let engine else {
            isListening = true
            return
        }
        UserDefaults.standard.set(true, forKey: AppSettings.Key.wantsListening)
        UserDefaults.standard.removeObject(forKey: AppSettings.Key.pauseUntil)
        engine.scheduler.cancelResumeReminder()
        Task {
            do {
                try await engine.startCapture()
                isListening = true
                problem = nil
                sessionStart = .now
            } catch CaptureError.permissionDenied {
                isListening = false
                problem = String(localized: "Microphone is off in Settings")
            } catch {
                isListening = false
                problem = String(localized: "Couldn't start listening: \(error.localizedDescription)")
            }
        }
    }

    func pause(hours: Int) {
        pause(until: Date.now.addingTimeInterval(TimeInterval(hours * 3600)))
    }

    func pauseUntilTomorrowMorning() {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: .now)) ?? .now
        pause(until: calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow)
    }

    func pauseIndefinitely() {
        stopCapture()
        pauseReason = .indefinite
        UserDefaults.standard.set(false, forKey: AppSettings.Key.wantsListening)
        UserDefaults.standard.removeObject(forKey: AppSettings.Key.pauseUntil)
        engine?.scheduler.cancelResumeReminder()
    }

    private func pause(until date: Date) {
        stopCapture()
        pauseReason = .untilTime(date)
        guard let engine else { return }
        UserDefaults.standard.set(true, forKey: AppSettings.Key.wantsListening)
        UserDefaults.standard.set(date, forKey: AppSettings.Key.pauseUntil)
        Task { await engine.scheduler.scheduleResumeReminder(at: date) }
    }

    private func stopCapture() {
        problem = nil
        isListening = false
        audioLevel = 0
        guard let engine else { return }
        engine.stopCapture()
        captureEnded()
    }

    private func captureEnded() {
        isListening = false
        micIsSilent = false
        audioLevel = 0
        if let sessionStart {
            ListeningLog.add(from: sessionStart, to: .now)
        }
        sessionStart = nil
        listenedDuration = currentListenedDuration
    }

    /// Speech-like fake signal for previews.
    private func advanceMockAudio() -> Bool {
        if case .untilTime(let date) = pauseReason, Date.now >= date {
            resume()
        }
        if Double.random(in: 0...1) < 0.07 {
            isSpeaking.toggle()
        }
        let target: Double
        if isListening {
            target = isSpeaking ? Double.random(in: 0.35...1) : Double.random(in: 0...0.06)
            listenedDuration += 0.09
        } else {
            target = 0
        }
        audioLevel += (target - audioLevel) * 0.3
        return true
    }

    static func formattedDuration(_ duration: TimeInterval) -> String {
        let hours = Int(duration) / 3600
        let minutes = (Int(duration) % 3600) / 60
        return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
    }

    // MARK: - Permissions

    var microphoneAllowed: Bool {
        engine == nil || AVAudioApplication.shared.recordPermission == .granted
    }

    func requestMicrophone() async -> Bool {
        guard engine != nil else { return true }
        return await AVAudioApplication.requestRecordPermission()
    }

    func notificationsAllowed() async -> Bool {
        guard let engine else { return false }
        return await engine.scheduler.isAuthorized()
    }

    func requestNotifications() async -> Bool {
        guard let engine else { return true }
        return await engine.scheduler.requestAuthorization()
    }

    // MARK: - Moments and days

    /// The transcript chunks of one conversation, oldest first.
    func moments(in conversation: Conversation) -> [TimelineEntry] {
        moments.filter { $0.conversationId == conversation.id }.sorted { $0.startedAt < $1.startedAt }
    }

    /// Commitments that were said during a conversation.
    func commitments(in conversation: Conversation) -> [Commitment] {
        let ids = Set(moments(in: conversation).map(\.id))
        return (suggestedCommitments + confirmedCommitments).filter { ids.contains($0.transcriptId) }
    }

    /// Whether the conversation is still going: no final note yet and the
    /// last speech was recent.
    func isLive(_ conversation: Conversation) -> Bool {
        conversation.isOpen && Date.now.timeIntervalSince(conversation.endedAt) <= LivePipeline.conversationGap
    }

    func hasCommitment(near moment: TimelineEntry) -> Bool {
        (suggestedCommitments + confirmedCommitments).contains { $0.transcriptId == moment.id }
    }

    func moment(for commitment: Commitment) -> TimelineEntry? {
        (moments + archivedMoments).first { $0.id == commitment.transcriptId }
    }

    func moments(on day: Date) -> [TimelineEntry] {
        archivedMoments.filter { Calendar.current.isDate($0.startedAt, inSameDayAs: day) }
    }

    func commitments(on day: Date) -> [Commitment] {
        let ids = Set(moments(on: day).map(\.id))
        return confirmedCommitments.filter { ids.contains($0.transcriptId) }
    }

    // MARK: - Voices

    var hasOwnerVoice: Bool { profiles.contains(where: \.isOwner) }

    @ObservationIgnored private var listeningBeforeEnrollment = false

    /// Enrollment needs the microphone to itself.
    func suspendListeningForEnrollment() {
        listeningBeforeEnrollment = isListening
        if isListening { stopCapture() }
    }

    func resumeListeningAfterEnrollment() {
        if listeningBeforeEnrollment { resume() }
        listeningBeforeEnrollment = false
    }

    /// Returns how many of today's Unknown lines now carry the new voice.
    @discardableResult
    func enrollVoice(name: String, isOwner: Bool, samples: [Float]) async throws -> Int {
        guard let engine else {
            profiles.append(SpeakerProfile(id: UUID(), name: name, isOwner: isOwner, sampleCount: 10, createdAt: .now, updatedAt: .now))
            return 0
        }
        let relabelled = try await engine.enrollVoice(name: name, isOwner: isOwner, samples: samples)
        profiles = engine.speakerProfiles()
        return relabelled
    }

    /// Scores a fresh recording against every enrolled voice.
    func checkVoice(samples: [Float]) async throws -> SpeakerRegistry.VoiceCheck {
        guard let engine else {
            let scores = profiles.enumerated().map { index, profile in
                SpeakerRegistry.VoiceCheck.Score(id: profile.id, name: profile.displayName, isOwner: profile.isOwner,
                                                 similarity: index == 0 ? 0.78 : 0.21, windowsMatched: index == 0 ? 3 : 0)
            }
            return SpeakerRegistry.VoiceCheck(windows: 3, scores: scores, threshold: STTConfig.current.speakerSimilarityThreshold)
        }
        return try await engine.checkVoice(samples: samples)
    }

    func renameSpeaker(_ profile: SpeakerProfile, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[index].name = trimmed
        engine?.renameSpeaker(profile.id, to: trimmed)
    }

    func deleteSpeaker(_ profile: SpeakerProfile) {
        profiles.removeAll { $0.id == profile.id }
        engine?.deleteSpeaker(profile.id)
    }

    /// "Who was this?": labels the segment and relabels matching Unknowns.
    @discardableResult
    func assignSpeaker(segment: UUID, to target: SpeakerRegistry.AssignmentTarget) async throws -> Int {
        guard let engine else { return 0 }
        let relabelled = try await engine.assignSpeaker(segment: segment, to: target)
        reload()
        return relabelled
    }

    // MARK: - Commitments

    func confirm(_ commitment: Commitment) {
        guard let index = suggestedCommitments.firstIndex(where: { $0.id == commitment.id }) else { return }
        var updated = suggestedCommitments.remove(at: index)
        updated.status = .confirmed
        confirmedCommitments.insert(updated, at: 0)
        guard let engine else { return }
        Task {
            if await !engine.scheduler.isAuthorized() {
                _ = await engine.scheduler.requestAuthorization()
            }
            await engine.confirmCommitment(commitment.id)
        }
    }

    func dismiss(_ commitment: Commitment) {
        suggestedCommitments.removeAll { $0.id == commitment.id }
        engine?.dismissCommitment(commitment.id)
    }

    func toggleDone(_ commitment: Commitment) {
        guard let index = confirmedCommitments.firstIndex(where: { $0.id == commitment.id }) else { return }
        let done = confirmedCommitments[index].status != .done
        confirmedCommitments[index].status = done ? .done : .confirmed
        guard let engine else { return }
        Task { await engine.setCommitmentDone(commitment.id, done: done) }
    }

    func delete(_ commitment: Commitment) {
        confirmedCommitments.removeAll { $0.id == commitment.id }
        suggestedCommitments.removeAll { $0.id == commitment.id }
        engine?.deleteCommitment(commitment.id)
    }

    func updateDueDate(_ commitment: Commitment, to date: Date?) {
        if let index = suggestedCommitments.firstIndex(where: { $0.id == commitment.id }) {
            suggestedCommitments[index].dueAt = date
        } else if let index = confirmedCommitments.firstIndex(where: { $0.id == commitment.id }) {
            confirmedCommitments[index].dueAt = date
        }
        guard let engine else { return }
        Task { await engine.updateDueDate(commitment.id, to: date) }
    }
}

// MARK: - Mock data

extension RecorderViewModel {
    private static func time(daysAgo: Int, _ hour: Int, _ minute: Int) -> Date {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: .now)) ?? .now
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    private static func entry(_ daysAgo: Int, _ hour: Int, _ minute: Int, _ text: String, in conversation: UUID? = nil) -> TimelineEntry {
        let start = time(daysAgo: daysAgo, hour, minute)
        return TimelineEntry(id: UUID(), startedAt: start, endedAt: start.addingTimeInterval(240), text: text, conversationId: conversation)
    }

    private static let mockConversationIDs = (0..<3).map { _ in UUID() }

    private static func daysFromNow(_ days: Int, hour: Int = 17) -> Date {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: .now)) ?? .now
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
    }

    static let mockMoments: [TimelineEntry] = [
        entry(0, 9, 0, "@You: Okay so dashboard pe yeh naya filter hai, region wise.\n@Papa: Achha, aur export bhi ho jayega?", in: mockConversationIDs[0]),
        entry(0, 9, 2, "@You: Haan. I'll send the proposal to Aarav by Friday, pakka.\n@Unknown: Theek hai.", in: mockConversationIDs[0]),
        entry(0, 13, 45, "I'll call the landlord tomorrow morning about the leak in the bathroom ceiling.", in: mockConversationIDs[1]),
        entry(0, 19, 5, "@You: Dinner bahut achha tha.\n@Papa: Saturday ko Thai place try karte hain?", in: mockConversationIDs[2]),
        entry(0, 19, 8, "@You: Haan done, main table book kar dungi.", in: mockConversationIDs[2])
    ]

    static let mockProfiles: [SpeakerProfile] = [
        SpeakerProfile(id: UUID(), name: "You", isOwner: true, sampleCount: 10, createdAt: .now, updatedAt: .now),
        SpeakerProfile(id: UUID(), name: "Papa", isOwner: false, sampleCount: 14, createdAt: .now, updatedAt: .now)
    ]

    static var mockConversations: [Conversation] {
        func note(_ title: String, _ summary: String, _ bullets: [String]) -> String {
            ConversationNote(title: title, summary: summary, bullets: bullets).encoded
        }
        return [
            Conversation(
                id: mockConversationIDs[2],
                startedAt: time(daysAgo: 0, 19, 5),
                endedAt: Date.now.addingTimeInterval(-40),
                summary: nil,
                liveSummary: note(
                    "Weekend dinner plans",
                    "Dinner went well, and the Thai place came up for Saturday.",
                    ["One speaker will book a table"]
                )
            ),
            Conversation(
                id: mockConversationIDs[1],
                startedAt: time(daysAgo: 0, 13, 45),
                endedAt: time(daysAgo: 0, 13, 49),
                summary: note("Bathroom leak", "A note to call the landlord about the leak in the bathroom ceiling.", [])
            ),
            Conversation(
                id: mockConversationIDs[0],
                startedAt: time(daysAgo: 0, 9, 0),
                endedAt: time(daysAgo: 0, 9, 6),
                summary: note(
                    "Dashboard walkthrough",
                    "A walkthrough of the new region filter on the dashboard, and whether reports can be exported.",
                    ["Region-wise filter added", "Export is supported", "Proposal to Aarav promised by Friday"]
                )
            )
        ]
    }

    static let mockArchive: [[TimelineEntry]] = [
        [
            entry(1, 8, 40, "Mom, I'll call you back after dinner, promise."),
            entry(1, 11, 5, "The client wants the revised deck by Monday morning."),
            entry(1, 17, 30, "I'll send Priya the deck tonight so she can review it before the call.")
        ],
        [
            entry(2, 9, 10, "Can we push the dentist to next week? Thursday works better."),
            entry(2, 9, 12, "I'll book the dentist for next Thursday at ten."),
            entry(2, 19, 45, "A walk by the river, then dinner at home.")
        ],
        [
            entry(3, 10, 0, "Let's label the boxes by room so unpacking is easier."),
            entry(3, 15, 20, "I'll return the van keys before six."),
            entry(3, 16, 5, "The landlord said the deposit comes back in two weeks.")
        ],
        [
            entry(4, 9, 30, "Planning for the quarter: three priorities, nothing more."),
            entry(4, 11, 0, "Heads down on the proposal until lunch."),
            entry(4, 18, 10, "I need to renew the gym membership before it runs out this month.")
        ],
        [
            entry(5, 12, 15, "Groceries: oats, lemons, coffee, and something for the weekend."),
            entry(5, 20, 0, "Let's do the trip on the fourteenth if the weather holds."),
            entry(5, 20, 5, "I'll check train times in the morning.")
        ],
        [
            entry(6, 19, 40, "Finished the first draft of the proposal."),
            entry(6, 19, 55, "Long session, but it's in good shape."),
            entry(6, 20, 10, "Tomorrow I'll start with the budget section.")
        ]
    ]

    static let mockSuggested: [Commitment] = [
        Commitment(
            id: UUID(),
            transcriptId: mockMoments[1].id,
            text: "Send the proposal to Aarav",
            dueAt: Calendar.current.nextDate(after: .now, matching: DateComponents(hour: 17, weekday: 6), matchingPolicy: .nextTime),
            status: .suggested
        ),
        Commitment(
            id: UUID(),
            transcriptId: mockMoments[2].id,
            text: "Call the landlord about the leak",
            dueAt: daysFromNow(1, hour: 9),
            status: .suggested
        )
    ]

    static let mockConfirmed: [Commitment] = [
        Commitment(id: UUID(), transcriptId: mockArchive[0][2].id, text: "Send Priya the revised deck", dueAt: daysFromNow(0, hour: 21), status: .confirmed),
        Commitment(id: UUID(), transcriptId: mockArchive[1][1].id, text: "Book the dentist appointment", dueAt: daysFromNow(2, hour: 10), status: .confirmed),
        Commitment(id: UUID(), transcriptId: mockArchive[3][2].id, text: "Renew the gym membership", dueAt: daysFromNow(20), status: .confirmed),
        Commitment(id: UUID(), transcriptId: mockArchive[4][2].id, text: "Check train times for the trip", dueAt: daysFromNow(9, hour: 9), status: .confirmed),
        Commitment(id: UUID(), transcriptId: mockArchive[0][0].id, text: "Call Mom back after dinner", dueAt: daysFromNow(-1, hour: 20), status: .done),
        Commitment(id: UUID(), transcriptId: mockArchive[2][1].id, text: "Return the van keys", dueAt: daysFromNow(-3, hour: 18), status: .done)
    ]

    private static let mockSummaries = [
        "Work calls most of the day. You promised Priya the revised deck tonight and called Mom back after dinner.",
        "Moved the dentist to next Thursday. An evening walk by the river.",
        "Moving day: boxes labelled by room, the van returned, deposit back in two weeks.",
        "Quarter planning, three priorities. Heads-down on the proposal until lunch.",
        "Groceries and weekend plans. The trip is on the fourteenth if the weather holds.",
        "Finished the first draft of the proposal. The budget section is next."
    ]

    static let mockDays: [DailySummary] = (1...6).map { daysAgo in
        DailySummary(date: time(daysAgo: daysAgo, 12, 0), summaryText: mockSummaries[daysAgo - 1], highlights: [])
    }
}
