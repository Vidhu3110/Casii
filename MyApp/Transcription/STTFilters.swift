import Foundation

/// Decides whether a closed chunk is worth sending to Whisper at all.
/// Whisper hallucinates on silence and noise, so near-empty chunks are
/// discarded before decoding.
nonisolated struct ChunkGate {
    struct Measurement: Sendable {
        var voicedSeconds: TimeInterval
        var totalSeconds: TimeInterval
        var rms: Float

        var voicedRatio: Double {
            totalSeconds > 0 ? voicedSeconds / totalSeconds : 0
        }
    }

    /// nil when the chunk passes, otherwise why it was discarded.
    static func rejection(for m: Measurement, config: STTConfig) -> String? {
        var reasons: [String] = []
        if m.voicedSeconds < config.minVoicedSeconds {
            reasons.append(String(format: "voiced %.2fs < %.2fs", m.voicedSeconds, config.minVoicedSeconds))
        }
        if m.voicedRatio < config.minVoicedRatio {
            reasons.append(String(format: "voiced ratio %.0f%% < %.0f%%", m.voicedRatio * 100, config.minVoicedRatio * 100))
        }
        if m.rms < config.minChunkRMS {
            reasons.append(String(format: "RMS %.4f < %.4f", m.rms, config.minChunkRMS))
        }
        return reasons.isEmpty ? nil : reasons.joined(separator: "; ")
    }
}

/// Drops decoded segments that are probably not what was said. Anything
/// dropped here never reaches the transcript, so never the summarizer.
nonisolated struct HallucinationFilter {
    struct Segment {
        let text: String
        let avgLogprob: Float
        let noSpeechProb: Float
        let compressionRatio: Float
    }

    let config: STTConfig
    /// The glossary prompt; a segment that just repeats it is an echo.
    var promptText: String?

    /// nil keeps the segment; otherwise the reason it was dropped.
    func dropReason(_ segment: Segment) -> String? {
        // NaN fails every < / > test, so it must be caught explicitly. Prime
        // emits the literal text "nan" on silence.
        if segment.avgLogprob.isNaN || segment.noSpeechProb.isNaN || segment.compressionRatio.isNaN
            || segment.text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased() == "nan" {
            return "decoder returned NaN"
        }
        if segment.avgLogprob < config.minSegmentAvgLogprob {
            return String(format: "avgLogprob %.2f", segment.avgLogprob)
        }
        if segment.noSpeechProb > config.maxSegmentNoSpeechProb {
            return String(format: "noSpeechProb %.2f", segment.noSpeechProb)
        }
        if segment.compressionRatio > config.maxSegmentCompressionRatio {
            return String(format: "compressionRatio %.2f", segment.compressionRatio)
        }
        let lowered = segment.text.lowercased()
        if let hit = config.hallucinationBlocklist.first(where: { lowered.contains($0.lowercased()) }) {
            return "blocklist \"\(hit)\""
        }
        if Self.hasRepeatedNgram(segment.text, size: config.repeatedNgramSize, maxRepeats: config.maxNgramRepeats) {
            return "repeated \(config.repeatedNgramSize)-gram"
        }
        if let promptText, Self.isEcho(segment.text, of: promptText) {
            return "glossary prompt echo"
        }
        return nil
    }

    static func words(_ text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
            .map(String.init)
    }

    /// True when any n-gram occurs `maxRepeats` or more times.
    static func hasRepeatedNgram(_ text: String, size: Int, maxRepeats: Int) -> Bool {
        let tokens = words(text)
        guard size > 0, tokens.count >= size * maxRepeats else { return false }
        var counts: [ArraySlice<String>: Int] = [:]
        for start in 0...(tokens.count - size) {
            let gram = tokens[start..<(start + size)]
            counts[gram, default: 0] += 1
            if counts[gram, default: 0] >= maxRepeats { return true }
        }
        return false
    }

    /// The segment is made of nothing but glossary words.
    static func isEcho(_ text: String, of prompt: String) -> Bool {
        let spoken = words(text)
        let promptWords = Set(words(prompt))
        return !spoken.isEmpty && spoken.allSatisfy { promptWords.contains($0) } && spoken.count >= 2
    }
}

/// Fixes near-miss spellings of glossary terms ("Mumbay" → "Mumbai").
nonisolated struct GlossaryCorrector {
    let terms: [String]
    let maxDistance: Int
    let minTermLength: Int

    init(terms: [String], config: STTConfig) {
        self.terms = terms.filter { $0.count >= config.glossaryMinTermLength }
        maxDistance = config.glossaryMaxEditDistance
        minTermLength = config.glossaryMinTermLength
    }

    /// Words that would be replaced, so the caller can check them against a
    /// dictionary first.
    func candidates(in text: String) -> Set<String> {
        Set(HallucinationFilter.words(text).filter { word in
            guard let term = replacement(for: word) else { return false }
            return term.lowercased() != word
        })
    }

    /// Replaces word by word, keeping punctuation and "S1:" speaker labels.
    /// `keeping` holds lowercased words that are real dictionary words
    /// ("roman" is one edit from "Rohan" but must stay).
    func correct(_ text: String, keeping: Set<String> = []) -> String {
        guard !terms.isEmpty else { return text }
        var result = ""
        var word = ""
        func flush() {
            if !word.isEmpty {
                let keep = keeping.contains(word.lowercased())
                result += keep ? word : (replacement(for: word) ?? word)
                word = ""
            }
        }
        for character in text {
            if character.isLetter || character == "'" {
                word.append(character)
            } else {
                flush()
                result.append(character)
            }
        }
        flush()
        return result
    }

    private func replacement(for word: String) -> String? {
        let lowered = word.lowercased()
        var best: (term: String, distance: Int)?
        for term in terms {
            let target = term.lowercased()
            if lowered == target { return term }
            // A cheap length check before the full edit distance.
            guard abs(target.count - lowered.count) <= maxDistance else { continue }
            let distance = Self.levenshtein(lowered, target)
            if distance <= maxDistance, distance < (best?.distance ?? .max) {
                best = (term, distance)
            }
        }
        return best?.term
    }

    static func levenshtein(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }
}
