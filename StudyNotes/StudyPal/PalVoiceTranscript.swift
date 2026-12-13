import Foundation

/// Live can delegate before the last words arrive. Only the newest pending
/// delegation owns the buffer. A completed handoff cannot drain it again.
struct PalLiveTranscript {
    private struct Fragment {
        let text: String
        let end: Int?
        let arrived: ContinuousClock.Instant
    }

    private var fragments: [Fragment] = []
    private var length = 0
    private var consumedThrough: Int?
    private var recentIDs: [String] = []
    private var pending: (id: String, offset: Int?, started: ContinuousClock.Instant)?

    @discardableResult
    mutating func append(_ delta: String, end: Int?, now: ContinuousClock.Instant = .now) -> Bool {
        guard !delta.isEmpty, end ?? 0 >= 0 else { return false }
        if let end, let consumedThrough, end <= consumedThrough { return false }
        let text = String(delta.suffix(4_000))
        fragments.append(Fragment(text: text, end: end, arrived: now))
        length += text.count
        while length > 4_000 { length -= fragments.removeFirst().text.count }
        return true
    }

    mutating func delegate(_ id: String, offset: Int?, now: ContinuousClock.Instant = .now) -> Bool {
        guard !recentIDs.contains(id), offset ?? 0 >= 0 else { return false }
        if let offset, let current = pending?.offset ?? consumedThrough, offset < current { return false }
        recentIDs.append(id)
        if recentIDs.count > 32 { recentIDs.removeFirst() }
        pending = (id, offset, now)
        return true
    }

    mutating func take(now: ContinuousClock.Instant = .now) -> (id: String, text: String)? {
        guard let pending else { return nil }
        // Allow a word that straddles the handoff, keeping later speech
        // for the next request. Untimed deltas stay in arrival order.
        let turn = fragments.prefix { piece in
            guard let end = piece.end, let offset = pending.offset else { return true }
            return end - 250 <= offset
        }
        let end = turn.last(where: { $0.end != nil })?.end
        if now - pending.started < .milliseconds(1_200) {
            guard let last = turn.last else { return nil }
            // Only a timestamp covering the handoff can credit time already
            // spent waiting. For a lagging or untimed tail, preserve the
            // full grace period so a late "not" or option isn't dropped.
            let quiet = now - max(last.arrived, pending.started)
            if let end = last.end, let offset = pending.offset {
                guard end >= offset - 250 else { return nil }
                if end >= offset {
                    guard now - last.arrived >= .milliseconds(75) else { return nil }
                } else if quiet < .milliseconds(350) { return nil }
            } else if quiet < .milliseconds(350) {
                return nil
            }
        }
        let text = turn.map(\.text).joined()
        length -= turn.reduce(0) { $0 + $1.text.count }
        fragments.removeFirst(turn.count)
        consumedThrough = [consumedThrough, pending.offset, end].compactMap { $0 }.max()
        self.pending = nil
        return (pending.id, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// A recording is one manual audio commit. Preview deltas are never commands.
struct PalRecordingTranscript {
    private var items: [String] = []
    private var hasFinalCommit = false
    private var completed: [String: String] = [:]

    mutating func commit(_ id: String, final: Bool = true) {
        guard !hasFinalCommit, !items.contains(id) else { return }
        items.append(id)
        hasFinalCommit = final
    }

    mutating func complete(_ id: String, text: String) { completed[id] = text }

    var final: String? {
        guard hasFinalCommit, items.allSatisfy({ completed[$0] != nil }) else { return nil }
        return items.compactMap { completed[$0] }.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Keep short scientific terms, including charge signs and subscripts.
enum PalSpeechTerms {
    static func isTechnical(_ word: String) -> Bool {
        word.contains(where: \.isNumber) || word.contains(where: { "+−⁺⁻".contains($0) })
            || word.dropFirst().contains(where: \.isUppercase)
    }

    static func words(in text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber && !"+−⁺⁻‌".contains($0) }
            .compactMap { token in
                guard (2...40).contains(token.count), token.contains(where: \.isLetter) else { return nil }
                let word = String(token)
                return word.count >= 4 || isTechnical(word) ? word : nil
            }
    }
}
