import Foundation

/// Romanized Hinglish has no fixed spelling ("kya" / "kyaa", "nahi" / "nahin"),
/// so text and queries are folded to one canonical form before matching.
nonisolated enum HinglishNormalizer {
    private static let wordMap: [String: String] = [
        "nahin": "nahi", "nai": "nahi", "nhi": "nahi",
        "hain": "hai", "hein": "hai", "he": "hai",
        "mein": "me", "main": "me",
        "woh": "vo", "wo": "vo", "voh": "vo",
        "yeh": "ye", "yah": "ye",
        "kyun": "kyu", "kyon": "kyu",
        "accha": "acha", "achha": "acha",
        "theek": "thik", "tik": "thik",
        "kal": "kal",
        "dunga": "dunga", "doonga": "dunga",
        "dungi": "dungi", "doongi": "dungi",
        "karunga": "karunga", "karoonga": "karunga",
        "karungi": "karungi", "karoongi": "karungi"
    ]

    static func normalize(_ text: String) -> String {
        let folded = text
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
        return folded
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" })
            .map { word -> String in
                let collapsed = collapseRepeats(String(word))
                return wordMap[collapsed] ?? wordMap[String(word)] ?? futureTense(collapsed)
            }
            .joined(separator: " ")
    }

    /// First-person future verbs are spelled "-oonga" as often as "-unga"
    /// ("dekhoonga", "bhejoongi"); after collapsing that is "-onga".
    private static func futureTense(_ word: String) -> String {
        guard word.count > 5 else { return word }
        for (spoken, canonical) in [("onga", "unga"), ("ongi", "ungi"), ("onge", "unge")] where word.hasSuffix(spoken) {
            return String(word.dropLast(spoken.count)) + canonical
        }
        return word
    }

    /// "kyaa" → "kya", "bhejjunga" → "bhejunga". Applied to both sides, so
    /// matching stays consistent even where it changes a real spelling.
    private static func collapseRepeats(_ word: String) -> String {
        var result = ""
        var previous: Character?
        for character in word where character != previous {
            result.append(character)
            previous = character
        }
        return result
    }

    static func contains(_ text: String, _ query: String) -> Bool {
        let needle = normalize(query)
        guard !needle.isEmpty else { return false }
        return normalize(text).contains(needle)
    }
}
