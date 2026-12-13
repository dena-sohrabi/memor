import Foundation

/// Keep the full store searchable. Send a small selection of personal
/// notes with every talk, ordered by relevance and then recency.
enum PalMemorySearch {
    static func isGreeting(_ text: String) -> Bool {
        let plain = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return ["hi", "hello", "hey", "thanks", "thank you", "good morning", "سلام", "مرسی", "ممنون"].contains(plain)
    }

    static func terms(_ text: String) -> Set<String> {
        let ignored: Set<String> = ["the", "and", "what", "was", "that", "this", "with", "you", "for", "آیا", "که", "را", "از", "به"]
        return Set(text.lowercased().replacingOccurrences(of: "ي", with: "ی").replacingOccurrences(of: "ك", with: "ک")
            .split { !$0.isLetter && !$0.isNumber }.lazy.filter { $0.count >= 2 }.prefix(80).map(String.init))
            .subtracting(ignored)
    }

    static func score(_ text: String, words: Set<String>) -> Int {
        guard !words.isEmpty else { return 0 }
        let tokens = terms(text)
        return words.reduce(0) { score, word in
            if tokens.contains(word) { return score + 3 }
            // Short scientific terms like pH need a whole-word match.
            return score + (word.count >= 4 && tokens.contains(where: { $0.hasPrefix(word) }) ? 1 : 0)
        }
    }

    static func select(_ notes: [PalMemory.Note], query: String) -> [PalMemory.Note] {
        let words = terms(query)
        let ranked = notes.map { (note: $0, rank: score($0.text, words: words)) }
            .sorted { ($0.rank, $0.note.date) > ($1.rank, $1.note.date) }
        var room = 1_600
        var selected: [PalMemory.Note] = []
        for entry in ranked where selected.count < 12 && entry.note.text.count <= room {
            selected.append(entry.note)
            room -= entry.note.text.count
        }
        return selected
    }
}
