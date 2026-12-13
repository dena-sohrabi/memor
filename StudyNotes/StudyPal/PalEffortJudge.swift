import Foundation

/// Route locally. A short question can still be a difficult problem, especially
/// with a picture. Use low effort only for recognizable lightweight requests.
enum PalEffortJudge {
    static let normal = "medium"
    static let hard = "high"
    static let quick = "low"

    static func effort(for text: String, circled: Bool, checkIn: Bool, note: Bool) -> (effort: String, why: String) {
        if checkIn { return (quick, "check-in") }
        if note { return (normal, "practice") }
        let request = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let words = Set(request.split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: ["solve", "prove", "derive", "calculate", "debug", "mcq", "اثبات", "محاسبه"])
            || ["step by step", "step-by-step", "check my work", "where did i go wrong", "still don't understand",
                "still don't get", "why can't it be", "why isn't it", "why not option", "why is that wrong",
                "why is this wrong", "are you sure", "that doesn't make sense", "check your answer",
                "چرا گزینه", "مطمئنی", "جوابت اشتباه", "study plan", "think carefully", "in depth", "حل کن", "قدم به قدم",
                "اشتباه کردم", "هنوز نفهمیدم", "برنامه درسی"].contains(where: request.contains) {
            return (hard, "reasoning")
        }
        if circled { return (normal, "circled material") }
        if PalMemorySearch.isGreeting(request) || ["undo", "redo", "undo that", "next page", "previous page", "صفحه بعد", "برگرد"].contains(request) {
            return (quick, "short interaction")
        }
        if ["make it", "make that"].contains(where: request.hasPrefix),
           ["red", "blue", "green", "yellow", "black", "bigger", "smaller", "bold"].contains(where: { request == "make it " + $0 || request == "make that " + $0 }) {
            return (quick, "simple edit")
        }
        if request.utf8.count <= 120, !request.contains("\n"),
           ["move it ", "recolor ", "rename this ", "highlight this",
            "translate this word", "رنگش رو ", "رنگش را "].contains(where: request.hasPrefix) {
            return (quick, "simple edit")
        }
        return (normal, "study")
    }

    static func outputLimit(effort: String, checkIn: Bool) -> Int {
        if checkIn { return 2_048 }
        switch effort {
        case quick: return 4_096
        case hard: return 32_768
        default: return 16_384
        }
    }
}

/// Stop a runaway turn at a complete tool-result boundary. Page edits may
/// legitimately repeat, so only count consecutive rounds where the same tools all failed.
struct PalTurnBudget {
    let checkIn: Bool
    private var previousFailure: [String] = []
    private var failures = 0

    init(checkIn: Bool) { self.checkIn = checkIn }

    mutating func shouldStop(rounds: Int, failedTools: [String]) -> Bool {
        failures = failedTools.isEmpty ? 0 : (previousFailure == failedTools ? failures + 1 : 1)
        previousFailure = failedTools
        return failures >= 3 || rounds >= (checkIn ? 3 : 12)
    }
}
