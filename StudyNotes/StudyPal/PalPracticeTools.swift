import Foundation
import SwiftData

/// Quizzes the study pal makes from what they studied (`PracticeSet`):
/// she writes the questions, Memor shows them on a practice sheet, and when
/// they finish she reads their answers and checks the written ones.
@MainActor
enum PalPracticeTools {
    static func definitions() -> [[String: Any]] {
        let text: (String) -> [String: Any] = { ["type": "string", "description": $0] }
        let practiceID: [String: Any] = ["type": ["string", "null"], "description": "The quiz's practice_id. Null for the one on their screen, or else the one made last."]
        return [
            PalTools.function("make_practice",
                              """
                              Make a quiz for them and open it on a practice sheet, where they answer on their own: they tap an option, or write a short answer by hand (or type it). Multiple-choice answers are checked as they go; you check the written ones when they finish (Memor tells you). Use it whenever they ask you to quiz them, test them, or give them questions or practice, and when you offered and they said yes.

                              Make it personal, from their own material, before you call this:
                              - What: what they ask for; otherwise what they studied lately (study_history), leaning toward weak and learning topics (get_topics) with a few strong ones mixed in.
                              - Read the pages first (read_pages, look_at), so every question comes from what's on them, and give each its source page. Don't ask about what isn't in their material unless they ask for more.
                              - Style: like the questions they actually work on. If test PDFs (questions with options) are among what they study, write yours the same way: the same language, number of options, kinds of questions (like "which is wrong", or "how many of these statements are right") and difficulty.
                              - Write in the language of their material. Don't number or letter the options yourself; Memor does.
                              - 5 to 15 questions unless they ask for a number, mostly multiple choice with 4 options, and a few short-answer ones that make them explain or recall in their own words.
                              - Check every question before you send it: the answer really is right according to their page, exactly one option is right, and every wrong option is wrong for a clear reason.

                              Once it's open, say a short word to start them off. Don't read out or repeat the questions.
                              """,
                              ["title": text("A short title, in the language of the questions, like “Meiosis — quick quiz”."),
                               "scope": text("What it covers, in a few words, like “Today's pages” or “Chapter 5, pages 40–55”."),
                               "questions": [
                                "type": "array",
                                "items": [
                                    "type": "object",
                                    "properties": [
                                        "type": ["type": "string", "enum": ["multiple_choice", "short_answer"]],
                                        "prompt": text("The question, complete on its own."),
                                        "options": ["type": "array", "items": ["type": "string"], "description": "For multiple choice, the options without numbers or letters (usually 4). Empty for short answer."] as [String: Any],
                                        "correct_option": ["type": ["integer", "null"], "description": "For multiple choice, the right option, from 1. Null for short answer."],
                                        "answer": text("Copy the exact text at correct_option, without its label. For short answers give a model answer."),
                                        "explanation": text("Why it's right, shown once they've answered: the reasoning or mechanism behind it, and what makes the tempting wrong answers wrong, the way a good teacher would explain it."),
                                        "topic": text("The topic it tests, named as in your topics (get_topics) when it's one of them."),
                                        "source_item": ["type": ["string", "null"], "description": "The notebook or PDF it came from: its item_id, or an open page's name (N1, P1). Null if it isn't from one."],
                                        "source_page": ["type": ["integer", "null"], "description": "The page it came from, from 1: a PDF's page or a notebook page's number. Null if you don't know."],
                                    ] as [String: Any],
                                    "required": ["type", "prompt", "options", "correct_option", "answer", "explanation", "topic", "source_item", "source_page"],
                                    "additionalProperties": false,
                                ] as [String: Any],
                               ] as [String: Any]]),
            PalTools.function("get_practice_answers",
                              "See a quiz you made: every question, the right answer, and what they answered (their handwriting comes as pictures), with what's checked so far.",
                              ["practice_id": practiceID]),
            PalTools.function("grade_practice",
                              "Check their written (short-answer) answers in a quiz, after get_practice_answers. Judge what they meant, not their spelling or handwriting: correct when it has what matters, partial when it's on the way but missing something important, wrong otherwise. Your feedback is shown under their answer, to them, in the quiz's language: what's right, what's missing or wrong and why.",
                              ["practice_id": practiceID,
                               "grades": [
                                "type": "array",
                                "items": [
                                    "type": "object",
                                    "properties": [
                                        "question": ["type": "integer", "description": "The question's number, from 1."],
                                        "verdict": ["type": "string", "enum": ["correct", "partial", "wrong"]],
                                        "feedback": text("To them about their answer: what's right in it, what's missing or wrong and why, so they understand it, not only the verdict."),
                                    ] as [String: Any],
                                    "required": ["question", "verdict", "feedback"],
                                    "additionalProperties": false,
                                ] as [String: Any],
                               ] as [String: Any]]),
        ]
    }

    static func run(name: String, input: [String: Any]) -> PalTools.Outcome? {
        switch name {
        case "make_practice": makePractice(input)
        case "get_practice_answers": getAnswers(input)
        case "grade_practice": grade(input)
        default: nil
        }
    }

    static func status(for name: String) -> PalActivity? {
        switch name {
        case "make_practice": PalActivity(text: "Making your quiz…", symbol: "checklist")
        case "get_practice_answers": PalActivity(text: "Reading your answers…", symbol: "doc.text.magnifyingglass")
        case "grade_practice": PalActivity(text: "Checking your answers…", symbol: "checkmark.seal")
        default: nil
        }
    }

    private static let maxQuestions = 40

    // MARK: Making a quiz

    private static func makePractice(_ input: [String: Any]) -> PalTools.Outcome {
        guard let context = PalLibrary.container?.mainContext else { return .text("The library isn't ready.", isError: true) }
        let title = string(input["title"]) ?? ""
        let list = input["questions"] as? [[String: Any]] ?? []
        guard !list.isEmpty else { return .text("Give at least one question.", isError: true) }
        guard list.count <= maxQuestions else { return .text("At most \(maxQuestions) questions in one quiz.", isError: true) }

        var questions: [PracticeQuestion] = []
        var problems: [String] = []
        for (index, json) in list.enumerated() {
            let position = index + 1
            let prompt = string(json["prompt"]) ?? ""
            guard !prompt.isEmpty else {
                problems.append("Question \(position) has no prompt.")
                continue
            }
            let kind = PracticeQuestion.Kind(rawValue: string(json["type"]) ?? "") ?? .multipleChoice
            let options = (json["options"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            var answer = string(json["answer"]) ?? ""
            var correct: Int?
            if kind == .multipleChoice {
                guard (2...8).contains(options.count) else {
                    problems.append("Question \(position) needs 2 to 8 options (it has \(options.count)).")
                    continue
                }
                guard let right = json["correct_option"] as? Int, (1...options.count).contains(right) else {
                    problems.append("Question \(position): correct_option must be one of its options, from 1 to \(options.count).")
                    continue
                }
                guard PalQuestion.consistent(options: options, index: right - 1, answer: answer) else {
                    problems.append("Question \(position) needs distinct, nonempty options and the exact answer text at correct_option. Re-solve the question and reconcile the key.")
                    continue
                }
                correct = right - 1
                answer = options[right - 1]
            }
            guard !answer.isEmpty else {
                problems.append("Question \(position) needs an answer.")
                continue
            }
            questions.append(PracticeQuestion(
                kind: kind,
                prompt: prompt,
                options: kind == .multipleChoice ? options : [],
                correctOption: correct,
                answer: answer,
                explanation: string(json["explanation"]) ?? "",
                topic: string(json["topic"]) ?? "",
                source: source(item: string(json["source_item"]), page: number(json["source_page"]), context: context)
            ))
        }
        guard problems.isEmpty else {
            return .text("Nothing was made. Fix these and call make_practice again with all the questions:\n" + problems.joined(separator: "\n"), isError: true)
        }

        let set = PracticeSet(title: title.isEmpty ? "Quiz" : title, scope: string(input["scope"]) ?? "", questions: questions)
        context.insert(set)
        try? context.save()
        // She may be in a notebook's or PDF's own window: the main window
        // comes forward with the sheet.
        AppNavigator.shared.open(.practice(set.id), showingMainWindow: true)
        PalRecentActions.shared.record("Made the quiz “\(set.title)” (practice_id \(set.id.uuidString)) with \(questions.count) questions and opened it.")
        let written = questions.filter { $0.kind == .shortAnswer }.count
        return .text("The quiz “\(set.title)” (practice_id \(set.id.uuidString)) is open on their screen: \(questions.count) questions\(written > 0 ? ", \(written) of them written" : ""). They answer it on their own; Memor tells you when they finish.", changedPage: true)
    }

    /// The page a question came from, from an item_id or an open page's name.
    private static func source(item value: String?, page: Int?, context: ModelContext) -> PracticeSource? {
        guard let value, !value.isEmpty else { return nil }
        if let open = PalWorkspace.shared.page(shortID: value) {
            return PracticeSource(itemID: open.palItemID, isPDF: open.palKind == .pdf, title: open.palItemTitle, page: page ?? open.palPageNumber)
        }
        guard let id = UUID(uuidString: value) else { return nil }
        var notebooks = FetchDescriptor<Notebook>(predicate: #Predicate { $0.id == id })
        notebooks.fetchLimit = 1
        if let notebook = (try? context.fetch(notebooks))?.first {
            return PracticeSource(itemID: id, isPDF: false, title: notebook.title, page: page)
        }
        var pdfs = FetchDescriptor<PDFItem>(predicate: #Predicate { $0.id == id })
        pdfs.fetchLimit = 1
        if let pdf = (try? context.fetch(pdfs))?.first {
            return PracticeSource(itemID: id, isPDF: true, title: pdf.title, page: page)
        }
        return nil
    }

    // MARK: Their answers

    private static func practiceSet(_ input: [String: Any], _ context: ModelContext) -> PracticeSet? {
        if let value = string(input["practice_id"]), !value.isEmpty {
            return UUID(uuidString: value).flatMap { PracticeCenter.fetch($0, in: context) }
        }
        return PracticeCenter.current(in: context)
    }

    private static func getAnswers(_ input: [String: Any]) -> PalTools.Outcome {
        guard let context = PalLibrary.container?.mainContext else { return .text("The library isn't ready.", isError: true) }
        guard let set = practiceSet(input, context) else { return .text("No quiz has that practice_id.", isError: true) }
        let questions = set.questions
        let answers = set.answers
        let score = set.score
        var head = "“\(set.title)” (practice_id \(set.id.uuidString))"
        if !set.scope.isEmpty { head += ", \(set.scope)" }
        head += set.isFinished
            ? ". Finished. Score so far: \(PracticeSet.format(score.points)) of \(score.total)\(score.waiting > 0 ? ", with \(score.waiting) written answer\(score.waiting == 1 ? "" : "s") for you to grade" : "")."
            : ". They're still answering it."

        var parts: [[String: Any]] = []
        var pending = head
        func flush() {
            if !pending.isEmpty { parts.append(["type": "input_text", "text": pending]) }
            pending = ""
        }
        for (index, question) in questions.enumerated() {
            let answer = answers[safe: index] ?? PracticeAnswer(questionID: question.id)
            var lines = ["", "\(index + 1). [\(question.kind == .multipleChoice ? "multiple choice" : "short answer")\(question.topic.isEmpty ? "" : ", \(question.topic)")] \(question.prompt)"]
            if question.kind == .multipleChoice {
                for (optionIndex, option) in question.options.enumerated() {
                    let marks = [optionIndex == question.correctOption ? "stored key" : nil, optionIndex == answer.choice ? "their pick" : nil].compactMap { $0 }
                    lines.append("   [\(PracticeQuestion.optionLabel(optionIndex, rightToLeft: question.isRightToLeft))] \(option)\(marks.isEmpty ? "" : " ← \(marks.joined(separator: ", "))")")
                }
                if answer.choice == nil { lines.append("   Not answered\(set.isFinished ? "" : " yet").") }
            } else {
                lines.append("   Model answer: \(question.answer)")
                if !answer.text.isEmpty { lines.append("   They typed: \(answer.text)") }
                if answer.ink != nil { lines.append("   They wrote by hand (the picture below).") }
                if !answer.hasWriting { lines.append("   Not answered\(set.isFinished ? "" : " yet").") }
            }
            if let verdict = answer.verdict {
                lines.append("   Checked: \(verdict.rawValue)\(answer.feedback.isEmpty ? "" : " (“\(answer.feedback)”)")")
            } else if answer.isSubmitted, answer.hasWriting {
                lines.append("   Not checked yet.")
            }
            if answer.seconds > 0 { lines.append("   Time: \(Int(answer.seconds.rounded())) s") }
            if let source = question.source { lines.append("   From \(source.description) (item_id \(source.itemID.uuidString))") }
            pending += lines.joined(separator: "\n")
            if let jpeg = PracticeInk.jpeg(answer.ink) {
                flush()
                parts.append(["type": "input_image", "image_url": "data:image/jpeg;base64," + jpeg.base64EncodedString(), "detail": "high"])
            }
        }
        flush()
        return PalTools.Outcome(output: parts)
    }

    // MARK: Grading

    private static func grade(_ input: [String: Any]) -> PalTools.Outcome {
        guard let context = PalLibrary.container?.mainContext else { return .text("The library isn't ready.", isError: true) }
        guard let set = practiceSet(input, context) else { return .text("No quiz has that practice_id.", isError: true) }
        let questions = set.questions
        var grades: [Int: (verdict: PracticeAnswer.Verdict, feedback: String)] = [:]
        var problems: [String] = []
        for json in input["grades"] as? [[String: Any]] ?? [] {
            guard let position = number(json["question"]), questions.indices.contains(position - 1) else {
                problems.append("There's no question \(json["question"] ?? "?").")
                continue
            }
            guard questions[position - 1].kind == .shortAnswer else {
                problems.append("Question \(position) is multiple choice; Memor checked it.")
                continue
            }
            guard let verdict = PracticeAnswer.Verdict(rawValue: string(json["verdict"]) ?? "") else {
                problems.append("Question \(position) needs a verdict: correct, partial or wrong.")
                continue
            }
            grades[position - 1] = (verdict, String((string(json["feedback"]) ?? "").prefix(400)))
        }
        guard !grades.isEmpty else {
            return .text(problems.isEmpty ? "Give at least one grade." : problems.joined(separator: "\n"), isError: true)
        }
        PracticeCenter.shared.applyGrades(grades, to: set, in: context)
        let score = set.score
        var result = "Saved. Score: \(PracticeSet.format(score.points)) of \(score.total)."
        if score.waiting > 0 { result += " \(score.waiting) written answer\(score.waiting == 1 ? " is" : "s are") still to grade." }
        if !problems.isEmpty { result += "\n" + problems.joined(separator: "\n") }
        return .text(result, changedPage: true)
    }

    // MARK: Helpers

    private static func number(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, number.doubleValue.isFinite else { return nil }
        return number.intValue
    }

    private static func string(_ value: Any?) -> String? {
        (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
