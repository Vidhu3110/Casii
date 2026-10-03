import Foundation

/// Two-stage commitment detection.
///
/// Stage 1 is a cheap keyword filter over every transcript, in Hinglish and
/// English. Only lines that match, plus one sentence either side for context,
/// go to stage 2: the on-device LLM, which is slow and rate-limited.
nonisolated struct CommitmentDetector {
    /// Patterns are matched against `HinglishNormalizer` output, so they are
    /// lowercase with repeated letters collapsed: "I'll" is "i'l",
    /// "tomorrow" is "tomorow", "will" is "wil".
    static let patterns: [String] = [
        // English
        #"\bi'?l\b"#, #"\bi wil\b"#, #"\bi'?m going to\b"#, #"\bi'?m gona\b"#,
        #"\bi promise\b"#, #"\blet me\b"#, #"\bremind me\b"#, #"\bi ned to\b"#,
        #"\bi have to\b"#, #"\bi should\b"#, #"\bi must\b"#, #"\bwil do\b"#,
        #"\bby (monday|tuesday|wednesday|thursday|friday|saturday|sunday|tomorow|tonight|today|eod|end of (the )?day|next wek|morning|evening)\b"#,
        #"\bbefore (monday|tuesday|wednesday|thursday|friday|saturday|sunday|tomorow|tonight)\b"#,
        // Hinglish (romanized), first-person future: kar dunga, bhej dungi, bata denge …
        #"\b\w+ (dunga|dungi|denge|lunga|lungi|lenge)\b"#,
        #"\b(karunga|karungi|karenge|bhejunga|bhejungi|bataunga|bataungi|dekhunga|dekhungi|milunga|milungi|aunga|aungi|launga|laungi)\b"#,
        #"\bkal tak\b"#, #"\baj tak\b"#, #"\baj rat\b"#, #"\bparso\b"#, #"\bsham tak\b"#,
        #"\bsubah tak\b"#, #"\byad dila\w*\b"#, #"\bpaka\b"#, #"\bpromise\b"#
    ]

    private static let expressions: [NSRegularExpression] = patterns.compactMap {
        try? NSRegularExpression(pattern: $0)
    }

    /// The sentences worth sending to the LLM, with neighbours for context,
    /// or nil when nothing looks like a commitment.
    static func candidateWindow(in text: String) -> String? {
        let sentences = splitSentences(text)
        guard !sentences.isEmpty else { return nil }

        var keep = IndexSet()
        for (index, sentence) in sentences.enumerated() where matches(sentence) {
            keep.insert(integersIn: max(0, index - 1)...min(sentences.count - 1, index + 1))
        }
        guard !keep.isEmpty else { return nil }
        return keep.map { sentences[$0] }.joined(separator: " ")
    }

    static func matches(_ sentence: String) -> Bool {
        let normalized = HinglishNormalizer.normalize(sentence)
        let range = NSRange(normalized.startIndex..., in: normalized)
        return expressions.contains { $0.firstMatch(in: normalized, range: range) != nil }
    }

    static func splitSentences(_ text: String) -> [String] {
        var sentences: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { substring, _, _, _ in
            if let sentence = substring?.trimmingCharacters(in: .whitespacesAndNewlines), !sentence.isEmpty {
                sentences.append(sentence)
            }
        }
        // Speech engines often omit punctuation; fall back to the whole text.
        return sentences.isEmpty && !text.isEmpty ? [text] : sentences
    }
}
