import SwiftUI

/// One conversation as a page of notes: a title, a short summary and the
/// details worth remembering, then who said what. While the conversation
/// is still going the card is live: the newest lines appear as each chunk
/// is transcribed, and the note is rewritten every couple of minutes.
struct ConversationCard: View {
    let conversation: Conversation
    let moments: [TimelineEntry]
    let commitments: [Commitment]
    let isLive: Bool
    /// "Who was this?" on an Unknown line; nil hides the action.
    var onIdentifySpeaker: ((UUID) -> Void)? = nil

    @State private var showsTranscript = false

    private var note: ConversationNote? {
        isLive ? (conversation.liveNote ?? conversation.note) : (conversation.note ?? conversation.liveNote)
    }

    /// Every line, with whether its chunk was transcribed with low confidence.
    private var lines: [TranscriptLine] {
        moments.flatMap { moment in
            moment.turns.map { TranscriptLine(turn: $0, lowTranscription: moment.isLowTranscriptionConfidence) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            header

            Text(title)
                .font(Theme.Typography.cardTitle)
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            if let summary = note?.summary, !summary.isEmpty {
                Text(summary)
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let bullets = note?.bullets, !bullets.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs + 2) {
                    ForEach(bullets, id: \.self) { bullet in
                        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                            Circle()
                                .fill(Theme.brandGradient)
                                .frame(width: 5, height: 5)
                                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                            Text(bullet)
                                .font(Theme.Typography.body)
                                .foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            if !commitments.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs + 2) {
                    ForEach(commitments) { commitment in
                        Label(commitment.text, systemImage: commitment.status == .done ? "checkmark.circle.fill" : "circle")
                            .font(Theme.Typography.body)
                            .foregroundStyle(Theme.brandSolid)
                    }
                }
            }

            // While live, the newest lines show up immediately, before any note exists.
            if isLive && !showsTranscript {
                transcriptLines(Array(lines.suffix(3)))
            }

            if showsTranscript {
                transcriptLines(lines)
            }

            if !lines.isEmpty {
                Button(showsTranscript ? "Hide transcript" : "Show transcript") {
                    withAnimation(.snappy) { showsTranscript.toggle() }
                }
                .font(Theme.Typography.caption.weight(.semibold))
                .foregroundStyle(Theme.brandSolid)
            }
        }
        .themedCard()
        .overlay {
            if isLive {
                RoundedRectangle(cornerRadius: Theme.Radius.card)
                    .strokeBorder(Theme.brandGradient.opacity(0.6), lineWidth: 1)
            }
        }
        .animation(.smooth, value: note)
        .animation(.smooth, value: moments.count)
    }

    private var title: String {
        if let title = note?.title, !title.isEmpty { return title }
        return isLive ? String(localized: "Listening…") : String(localized: "Conversation")
    }

    private var header: some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(timeRange)
                .font(Theme.Typography.timestamp)
                .foregroundStyle(Theme.textSecondary)
            Spacer()
            if isLive {
                LiveBadge()
            }
        }
    }

    private var timeRange: String {
        let start = conversation.startedAt.formatted(date: .omitted, time: .shortened)
        if isLive { return String(localized: "\(start) – now") }
        return "\(start) – \(conversation.endedAt.formatted(date: .omitted, time: .shortened))"
    }

    private func transcriptLines(_ lines: [TranscriptLine]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                // The chip is repeated only when the speaker changes.
                let showsChip = line.turn.speaker != nil
                    && (index == 0 || lines[index - 1].turn.speaker != line.turn.speaker)
                TranscriptLineView(line: line, showsChip: showsChip, onIdentify: onIdentifySpeaker)
            }
        }
        .padding(Theme.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: .rect(cornerRadius: Theme.Radius.control))
    }
}

private struct TranscriptLine {
    let turn: SpeakerTurnLine
    let lowTranscription: Bool

    var isLowConfidence: Bool {
        lowTranscription || (turn.speaker?.isLowConfidence ?? false)
    }
}

/// One transcript line with its speaker chip. The owner's words are set
/// apart (gradient-tinted chip, primary text) because commitments come only
/// from them. Low confidence gets a small caution dot, never hidden.
private struct TranscriptLineView: View {
    let line: TranscriptLine
    let showsChip: Bool
    let onIdentify: ((UUID) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            if showsChip || line.isLowConfidence {
                HStack(spacing: Theme.Spacing.s) {
                    if showsChip, let speaker = line.turn.speaker {
                        SpeakerChip(speaker: speaker)
                    }
                    if line.isLowConfidence {
                        Circle()
                            .fill(Theme.caution)
                            .frame(width: 6, height: 6)
                            .accessibilityLabel("Low confidence")
                    }
                    if showsChip, line.turn.canAssignSpeaker, let segmentID = line.turn.segmentID, let onIdentify {
                        Button("Who was this?") { onIdentify(segmentID) }
                            .font(Theme.Typography.caption.weight(.semibold))
                            .foregroundStyle(Theme.brandSolid)
                    }
                }
            }
            Text(line.turn.text)
                .font(Theme.Typography.body)
                .foregroundStyle(line.turn.isOwner ? Theme.textPrimary : Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A speaker's name, never an index. The owner's chip carries the brand tint.
struct SpeakerChip: View {
    let speaker: SpeakerRef

    var body: some View {
        Text(speaker.name)
            .font(Theme.Typography.caption.weight(.semibold))
            .foregroundStyle(speaker.isOwner ? Theme.brandSolid : (speaker.isUnknown ? Theme.textTertiary : Theme.textPrimary))
            .padding(.horizontal, Theme.Spacing.s)
            .padding(.vertical, 2)
            .background {
                if speaker.isOwner {
                    Capsule().fill(Theme.brandGradient.opacity(0.16))
                } else {
                    Capsule().fill(Theme.surfaceRaised)
                }
            }
            .overlay {
                if !speaker.isOwner {
                    Capsule().strokeBorder(Theme.border, lineWidth: 1)
                }
            }
    }
}

/// A small pulsing "Live" marker in the brand gradient.
private struct LiveBadge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDim = false

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(Theme.brandGradient)
                .frame(width: 7, height: 7)
                .opacity(isDim ? 0.35 : 1)
            Text("Live")
                .font(Theme.Typography.caption.weight(.semibold))
                .foregroundStyle(Theme.brandSolid)
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                isDim = true
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Live, still listening")
    }
}

#Preview {
    let model = RecorderViewModel(simulatesAudio: false)
    ScrollView {
        VStack(spacing: Theme.Spacing.l) {
            ForEach(model.conversations) { conversation in
                ConversationCard(
                    conversation: conversation,
                    moments: model.moments(in: conversation),
                    commitments: model.commitments(in: conversation),
                    isLive: model.isLive(conversation)
                )
            }
        }
        .padding(Theme.Spacing.screen)
    }
    .background(Theme.background)
}
