import Foundation

/// Choose the effort in the same request that answers the student. Only
/// discount recognizable simple tasks. An unfamiliar language, a short
/// reference or a bare circle can stand for a very difficult question.
enum PalEffortJudge {
    static let normal = "medium"
    static let hard = "high"
    static let quick = "low"

    static func greetingOnly(_ text: String, circled: Bool, checkIn: Bool, note: Bool) -> Bool {
        !circled && !checkIn && !note && PalMemorySearch.isGreeting(text)
    }

    static func effort(for text: String, circled: Bool, checkIn: Bool, note: Bool,
                       practice: Bool = false, followingProblem: Bool = false) -> (effort: String, why: String) {
        if checkIn { return (quick, "check-in") }
        if note { return (hard, "grading") }
        let request = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "ي", with: "ی").replacingOccurrences(of: "ك", with: "ک")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if greetingOnly(text, circled: circled, checkIn: checkIn, note: note) { return (quick, "greeting") }
        if ["undo", "redo", "undo that", "next page", "previous page", "صفحه بعد", "برگرد"].contains(request)
            || ["red", "blue", "green", "yellow", "black", "bigger", "smaller", "bold"]
                .contains(where: { request == "make it " + $0 || request == "make that " + $0 }) {
            return (quick, "simple action")
        }
        if practice { return (hard, "practice question") }
        if circled { return (hard, "circled evidence") }

        let words = request.split { !$0.isLetter }.map(String.init)
        let vocabulary = Set(words)
        let reasoning = ["solve", "prove", "derive", "calculate", "debug", "mcq", "quiz", "test", "exam", "question",
                         "why", "which", "wrong", "except", "false", "correct", "incorrect", "only", "always", "never",
                         "not", "least", "most", "if", "whether", "compare", "option", "answer", "check",
                         "recheck", "verify", "evaluate", "justify", "depth", "step", "sure", "carefully",
                         "آزمون", "تست", "سوال", "سؤال", "گزینه", "اثبات", "محاسبه", "چرا", "کدام", "کدوم", "اشتباه",
                         "غلط", "نادرست", "نیست", "مگر", "همیشه", "فقط", "مطمئنی", "حل", "بررسی", "پاسخ", "جواب"]
        if !vocabulary.isDisjoint(with: reasoning) || request.contains(where: { $0.isNumber || "=<>±√×÷≤≥".contains($0) })
            || request.contains("\n") || request.contains("study plan") || request.contains("برنامه درسی") {
            return (hard, "reasoning")
        }
        if words.count <= 8, ["translate this word", "highlight this", "recolor ", "رنگش رو ", "رنگش را "].contains(where: request.hasPrefix) {
            return (quick, "simple edit")
        }
        if words.count <= 6, !words.isEmpty,
           ["define ", "معنی ", "تعریف "].contains(where: request.hasPrefix)
            || (request.hasPrefix("what does ") && request.hasSuffix(" mean"))
            || request.hasSuffix(" یعنی چی") {
            return (quick, "short definition")
        }
        if followingProblem, words.count <= 10 { return (hard, "problem follow-up") }
        if !vocabulary.isDisjoint(with: ["this", "these", "here", "that", "those", "این", "اینا", "اینجا", "اینو", "اونو"]) {
            return (hard, "referenced material")
        }
        if words.count <= 16, ["explain ", "what is ", "what are ", "what's ", "summarize ", "translate ", "tell me about ",
                               "can you explain ", "could you explain ", "please explain ", "can you summarize ",
                               "move ", "rename ", "write ", "draw ", "توضیح ", "خلاصه ", "ترجمه "].contains(where: request.hasPrefix) {
            return (normal, "routine study")
        }
        if words.count <= 10, ["چیست", "چیه", "رو توضیح بده", "رو خلاصه کن"].contains(where: request.hasSuffix) {
            return (normal, "routine study")
        }
        return (hard, "problem or ambiguous request")
    }

    /// Each provider response gets its own allowance, including after a
    /// tool result. Never subtract earlier rounds from the next request.
    static func outputLimit(effort: String, checkIn: Bool) -> Int {
        if checkIn { return 2_048 }
        switch effort {
        case quick: return 4_096
        case hard: return 32_768
        default: return 16_384
        }
    }
}
