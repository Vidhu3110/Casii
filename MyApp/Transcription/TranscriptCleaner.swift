import Foundation

/// Turns raw Whisper output into the romanized text the rest of the app
/// expects: no special or timestamp tokens, no stock hallucinations on
/// near-silence, and Devanagari (which standard Whisper writes for Hindi)
/// transliterated to Latin so search and commitment detection still work.
nonisolated enum TranscriptCleaner {
    /// Speaker-attributed transcripts keep one "[[seg:<id>]] …" line per
    /// segment (older ones "S<n>: …"); each line is cleaned on its own and
    /// dropped if nothing is left.
    static func clean(_ raw: String) -> String {
        guard raw.contains("\n") || raw.hasPrefix("S") || raw.hasPrefix("[[") else { return cleanLine(raw) }
        let lines = raw.split(separator: "\n").compactMap { line -> String? in
            let line = String(line)
            if let match = line.firstMatch(of: /^(\[\[seg:[0-9A-Fa-f-]{36}\]\]|S\d+:)\s*(.*)$/) {
                let text = cleanLine(String(match.2))
                return text.isEmpty ? nil : "\(match.1) \(text)"
            }
            let text = cleanLine(line)
            return text.isEmpty ? nil : text
        }
        return lines.joined(separator: "\n")
    }

    private static func cleanLine(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: #"<\|[^|>]*\|>"#, with: " ", options: .regularExpression)
        text = romanize(text)
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return isHallucination(text) ? "" : text
    }

    // MARK: - Hallucinations

    /// What Whisper says when it hears noise but no speech.
    private static let hallucinations: Set<String> = [
        "thank you", "thanks for watching", "thank you for watching", "thank you so much for watching",
        "please subscribe", "subscribe", "like and subscribe", "bye", "you", "music", "applause",
        "silence", "so", "okay", "dhanyavad", "shukriya"
    ]

    private static func isHallucination(_ text: String) -> Bool {
        let bare = text.lowercased()
            .replacingOccurrences(of: #"[\[\]\(\)\*♪.,!?'"-]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if bare.isEmpty || hallucinations.contains(bare) { return true }
        // "[Music]", "(upbeat music)" and the like.
        if text.range(of: #"^[\[\(♪*][^\]\)]*[\]\)♪*]$"#, options: .regularExpression) != nil { return true }
        return false
    }

    // MARK: - Devanagari to Hinglish

    private static let devanagari = 0x0900...0x097F
    private static let consonants: Set<UInt32> = Set(Array(0x0915...0x0939) + Array(0x0958...0x095F)).reduce(into: []) { $0.insert(UInt32($1)) }
    private static let toLatin = StringTransform("Devanagari-Latin")

    /// Transliterates word by word, dropping the inherent final "a" that
    /// formal transliteration keeps ("kala" → "kal", "bheja" → "bhej") and
    /// writing anusvara as "n" ("maiṁ" → "main"), the way Hinglish is typed.
    static func romanize(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { devanagari.contains(Int($0.value)) }) else { return text }
        return text.split(separator: " ", omittingEmptySubsequences: false).map { word -> String in
            let word = String(word)
            guard word.unicodeScalars.contains(where: { devanagari.contains(Int($0.value)) }) else { return word }
            let stripped = word.trimmingCharacters(in: CharacterSet(charactersIn: "।॥"))
            let endsInBareConsonant = stripped.unicodeScalars.last.map { consonants.contains($0.value) } ?? false
            var latin = stripped.applyingTransform(toLatin, reverse: false) ?? stripped
            latin = latin.replacingOccurrences(of: "ṁ", with: "n").replacingOccurrences(of: "ṃ", with: "n")
                .replacingOccurrences(of: "ś", with: "sh").replacingOccurrences(of: "ṣ", with: "sh")
                .replacingOccurrences(of: #"c(?!h)"#, with: "ch", options: .regularExpression)
            latin = latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
            if endsInBareConsonant, latin.count > 2, latin.hasSuffix("a") {
                latin.removeLast()
            }
            return word.hasSuffix("।") ? latin + "." : latin
        }.joined(separator: " ")
    }
}
