import Foundation
import SwiftData

/// A quiz the study pal made for you from what you studied (`make_practice`).
/// You answer it on a practice sheet (`PracticeSheetScreen`); when you
/// finish, she checks your written answers and the sheet is saved as a page
/// in your Practice notebook (`PracticeCenter`).
///
/// The questions and your answers are kept as JSON: a set is written once
/// and answered once, so they don't need records of their own. It follows
/// the CloudKit rules in `Models.swift`.
@Model
final class PracticeSet {
    var id: UUID = UUID()
    var title: String = ""
    /// What it covers, in a few words: "Today's pages", "Biology ch. 5".
    var scope: String = ""
    /// "quiz" for now; exams and flashcard decks come later.
    var kindName: String = "quiz"
    var createdAt: Date = Date.now
    var finishedAt: Date? = nil
    /// When she'd checked every written answer.
    var gradedAt: Date? = nil
    /// The question you're on (from 0), so the sheet reopens there.
    var currentIndex: Int = 0
    /// `[PracticeQuestion]` as JSON.
    var questionsData: Data = Data()
    /// `[PracticeAnswer]` as JSON, your handwriting included.
    @Attribute(.externalStorage) var answersData: Data? = nil
    /// The page of the Practice notebook the finished sheet is on, and the
    /// pictures on it, so they can be redrawn once she's checked it.
    var savedPageID: UUID? = nil
    var savedImageIDs: [UUID] = []

    init(title: String, scope: String, questions: [PracticeQuestion]) {
        self.title = title
        self.scope = scope
        self.questionsData = (try? JSONEncoder().encode(questions)) ?? Data()
        self.answersData = (try? JSONEncoder().encode(questions.map { PracticeAnswer(questionID: $0.id) })) ?? nil
    }

    var isFinished: Bool { finishedAt != nil }

    /// What it is, for the library: "Quiz" (or a future kind's name).
    var kindLabel: String {
        kindName == "quiz" ? "Quiz" : kindName.capitalized
    }

    var questions: [PracticeQuestion] {
        (try? JSONDecoder().decode([PracticeQuestion].self, from: questionsData)) ?? []
    }

    /// One answer per question, in the same order (blank ones for questions
    /// not answered yet).
    var answers: [PracticeAnswer] {
        get {
            let saved = answersData.flatMap { try? JSONDecoder().decode([PracticeAnswer].self, from: $0) } ?? []
            return questions.map { question in
                saved.first { $0.questionID == question.id } ?? PracticeAnswer(questionID: question.id)
            }
        }
        set { answersData = try? JSONEncoder().encode(newValue) }
    }
}

/// One question on a practice sheet.
struct PracticeQuestion: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// Pick one option. Memor checks it.
        case multipleChoice = "multiple_choice"
        /// Write a short answer by hand or type it. She checks it.
        case shortAnswer = "short_answer"
    }

    var id = UUID()
    var kind: Kind
    var prompt: String
    var options: [String] = []
    /// The right option, from 0 (multiple choice only).
    var correctOption: Int?
    /// The right answer: the right option's text, or a model answer.
    var answer: String
    /// Why, in a sentence or two, shown once you've answered.
    var explanation: String
    var topic: String
    /// The page it came from.
    var source: PracticeSource?
}

/// The notebook or PDF page a question came from.
struct PracticeSource: Codable, Hashable, Sendable {
    var itemID: UUID
    var isPDF: Bool
    var title: String
    /// From 1: a PDF's page, or a notebook page's number.
    var page: Int?

    var description: String {
        page.map { "page \($0) of “\(title)”" } ?? "“\(title)”"
    }
}

/// Your answer to one question, and how it went.
struct PracticeAnswer: Codable, Hashable, Sendable {
    enum Verdict: String, Codable, Sendable {
        case correct, partial, wrong
    }

    var questionID: UUID
    /// The option you picked, from 0.
    var choice: Int?
    var text: String = ""
    /// Your handwriting, as `PKDrawing` data.
    var ink: Data?
    /// You answered and can't change it anymore.
    var isSubmitted = false
    /// Time spent on it.
    var seconds: Double = 0
    /// Nil until it's checked: right away for multiple choice, by her for
    /// written answers.
    var verdict: Verdict?
    /// What she said about a written answer.
    var feedback: String = ""

    init(questionID: UUID) {
        self.questionID = questionID
    }

    var points: Double {
        switch verdict {
        case .correct: 1
        case .partial: 0.5
        case .wrong, nil: 0
        }
    }

    var hasWriting: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || ink != nil
    }
}

extension PracticeSet {
    /// The score so far: points, out of how many questions, and how many
    /// written answers are still waiting for her.
    var score: (points: Double, total: Int, waiting: Int) {
        let pairs = zip(questions, answers)
        let points = pairs.reduce(0.0) { $0 + $1.1.points }
        let waiting = pairs.filter { $0.0.kind == .shortAnswer && $0.1.isSubmitted && $0.1.hasWriting && $0.1.verdict == nil }.count
        return (points, questions.count, waiting)
    }

    /// "7 / 10" or "7.5 / 10".
    static func format(_ points: Double) -> String {
        points.rounded() == points ? String(Int(points)) : String(format: "%.1f", points)
    }
}

extension String {
    /// Mostly Persian, Arabic or Hebrew letters, so it reads right to left.
    var isMostlyRightToLeft: Bool {
        var rightToLeft = 0, leftToRight = 0
        for scalar in unicodeScalars where scalar.properties.isAlphabetic {
            switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: rightToLeft += 1
            default: leftToRight += 1
            }
        }
        return rightToLeft > leftToRight
    }
}

extension PracticeQuestion {
    /// How options are numbered: ۱ ۲ ۳ ۴ in Persian, A B C D otherwise.
    static func optionLabel(_ index: Int, rightToLeft: Bool) -> String {
        if rightToLeft {
            let digits = ["۱", "۲", "۳", "۴", "۵", "۶", "۷", "۸"]
            return digits.indices.contains(index) ? digits[index] : String(index + 1)
        }
        let letters = ["A", "B", "C", "D", "E", "F", "G", "H"]
        return letters.indices.contains(index) ? letters[index] : String(index + 1)
    }

    /// The question reads right to left.
    var isRightToLeft: Bool {
        ([prompt] + options).joined(separator: " ").isMostlyRightToLeft
    }
}
