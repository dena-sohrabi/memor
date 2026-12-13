import Foundation
import Observation
import SwiftData
import UIKit

/// What happens around a practice sheet: finishing it, telling the study
/// pal so she checks your written answers and updates your topics, saving
/// the finished sheet to your Practice notebook, and letting her know which
/// sheet is on your screen.
@MainActor
@Observable
final class PracticeCenter {
    static let shared = PracticeCenter()

    /// The practice sheet on screen, and where you are in it.
    struct OnScreen: Equatable {
        let id: UUID
        let title: String
        var index: Int
        var count: Int
        var question: String
        var answeredCurrent: Bool
        var isFinished: Bool
    }

    private(set) var onScreen: OnScreen?

    /// The Practice notebook, kept on this iPad (and found by its title on
    /// another one).
    private static let notebookKey = "practice.notebookID"
    static let notebookTitle = "Practice"

    private init() {}

    // MARK: On screen

    func show(_ state: OnScreen) {
        if onScreen != state { onScreen = state }
    }

    func hide(_ id: UUID) {
        if onScreen?.id == id { onScreen = nil }
    }

    /// For her: the practice sheet on their screen, if there is one.
    func onScreenSummary() -> String? {
        guard let sheet = onScreen else { return nil }
        if sheet.isFinished {
            return "- On their screen: the results of the quiz “\(sheet.title)” (practice_id \(sheet.id.uuidString)), which they finished."
        }
        let state = sheet.answeredCurrent ? "they've answered it" : "they haven't answered it yet, so don't give the answer away unless they ask for it (a hint is fine)"
        return "- On their screen: the quiz “\(sheet.title)” (practice_id \(sheet.id.uuidString)) you made, on question \(sheet.index + 1) of \(sheet.count); \(state). The current question as displayed follows. Use get_practice_answers for their submitted work or other questions.\n\(sheet.question)"
    }

    // MARK: Finding

    static func fetch(_ id: UUID, in context: ModelContext) -> PracticeSet? {
        var descriptor = FetchDescriptor<PracticeSet>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first
    }

    /// The set on screen, or else the one made last.
    static func current(in context: ModelContext) -> PracticeSet? {
        if let id = shared.onScreen?.id, let set = fetch(id, in: context) { return set }
        var descriptor = FetchDescriptor<PracticeSet>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first
    }

    /// Where time on `target` counts in Study Time: a practice sheet's goes
    /// to the notebook or PDF most of its questions came from, or else the
    /// Practice notebook. Notebooks and PDFs count as themselves.
    static func studyTarget(for target: OpenTarget) -> OpenTarget? {
        guard case .practice(let id) = target else { return target }
        // Asked at every touch, so it's worked out once per sheet.
        if let known = studyTargets[id] { return known }
        let found = findStudyTarget(id)
        studyTargets[id] = found
        return found
    }

    private static var studyTargets: [UUID: OpenTarget] = [:]

    private static func findStudyTarget(_ id: UUID) -> OpenTarget? {
        guard let context = PalLibrary.container?.mainContext, let set = fetch(id, in: context) else { return nil }
        let sources = set.questions.compactMap(\.source)
        let counts = Dictionary(grouping: sources, by: \.itemID).mapValues(\.count)
        if let top = counts.max(by: { $0.value < $1.value })?.key, let source = sources.first(where: { $0.itemID == top }) {
            return source.isPDF ? .pdf(source.itemID) : .notebook(source.itemID)
        }
        return existingNotebook(in: context).map { .notebook($0.id) }
    }

    // MARK: Finishing

    /// You finished the sheet: unanswered questions count as wrong, the sheet
    /// goes into the Practice notebook, and she's told, so she checks your
    /// written answers and updates your topics.
    func finish(_ set: PracticeSet, in context: ModelContext) {
        guard !set.isFinished else { return }
        set.finishedAt = .now
        var answers = set.answers
        for index in answers.indices where !answers[index].isSubmitted {
            answers[index].isSubmitted = true
        }
        for (index, question) in set.questions.enumerated() where answers[index].verdict == nil {
            // A blank answer is wrong; a written one waits for her.
            if question.kind == .multipleChoice || !answers[index].hasWriting {
                answers[index].verdict = .wrong
            }
        }
        set.answers = answers
        if set.score.waiting == 0 { set.gradedAt = .now }
        try? context.save()
        saveToNotebook(set, in: context)
        tellPal(set)
    }

    private func tellPal(_ set: PracticeSet) {
        let score = set.score
        let multipleChoice = zip(set.questions, set.answers).filter { $0.0.kind == .multipleChoice }
        let right = multipleChoice.filter { $0.1.verdict == .correct }.count
        var note = "They just finished the quiz “\(set.title)” you made (practice_id \(set.id.uuidString)): \(score.total) questions"
        if !multipleChoice.isEmpty { note += ", \(right) of \(multipleChoice.count) multiple choice right" }
        note += ". Call get_practice_answers to see every question with their answer"
        if score.waiting > 0 {
            note += ", then grade their \(score.waiting) written answer\(score.waiting == 1 ? "" : "s") with grade_practice (their handwriting comes as pictures; judge what they meant, not their spelling)"
        }
        note += ". Update their topics with update_topics from what the whole quiz shows. Then tell them how it went, briefly and warmly: the score, and the one or two things worth going back to, with where they are."
        Pal.shared.tell(note)
    }

    /// Her grades for written answers: `grades` maps a question's index to
    /// its verdict and her feedback.
    func applyGrades(_ grades: [Int: (verdict: PracticeAnswer.Verdict, feedback: String)], to set: PracticeSet, in context: ModelContext) {
        var answers = set.answers
        for (index, grade) in grades where answers.indices.contains(index) {
            answers[index].verdict = grade.verdict
            answers[index].feedback = grade.feedback
        }
        set.answers = answers
        if set.isFinished, set.score.waiting == 0 { set.gradedAt = .now }
        try? context.save()
        if set.isFinished { saveToNotebook(set, in: context) }
    }

    // MARK: The Practice notebook

    private static func existingNotebook(in context: ModelContext) -> Notebook? {
        if let saved = UserDefaults.standard.string(forKey: notebookKey).flatMap(UUID.init(uuidString:)) {
            var descriptor = FetchDescriptor<Notebook>(predicate: #Predicate { $0.id == saved })
            descriptor.fetchLimit = 1
            if let notebook = (try? context.fetch(descriptor))?.first { return notebook }
        }
        let title = notebookTitle
        var descriptor = FetchDescriptor<Notebook>(predicate: #Predicate { $0.title == title }, sortBy: [SortDescriptor(\.createdAt)])
        descriptor.fetchLimit = 1
        let found = (try? context.fetch(descriptor))?.first
        if let found { UserDefaults.standard.set(found.id.uuidString, forKey: notebookKey) }
        return found
    }

    /// The Practice notebook, made the first time it's needed.
    static func notebook(in context: ModelContext) -> Notebook {
        if let notebook = existingNotebook(in: context) { return notebook }
        let notebook = Notebook(title: notebookTitle)
        context.insert(notebook)
        UserDefaults.standard.set(notebook.id.uuidString, forKey: notebookKey)
        return notebook
    }

    /// Puts the finished sheet on its page of the Practice notebook (a new
    /// page the first time; redrawn after she's checked it). Each question
    /// is a picture, laid out down the page so none is cut by a sheet's
    /// edge in the Pages style.
    func saveToNotebook(_ set: PracticeSet, in context: ModelContext) {
        let notebook = Self.notebook(in: context)
        let page: NotebookPage
        if let id = set.savedPageID, let existing = notebook.sortedPages.first(where: { $0.id == id }) {
            page = existing
            for image in existing.images ?? [] where set.savedImageIDs.contains(image.id) {
                context.delete(image)
            }
        } else {
            // A new notebook's blank first page is used for the first sheet.
            let pages = notebook.sortedPages
            if pages.isEmpty {
                page = notebook.ensureFirstPage(in: context)
            } else if pages.count == 1, let only = pages.first, Self.isBlank(only) {
                page = only
            } else {
                page = notebook.addPage(after: pages.last, in: context)
            }
            page.title = set.title
        }

        var ids: [UUID] = []
        var y = NotebookSheets.origin.y + Self.margin
        var sheet = 0
        for block in PracticeResultsRenderer.blocks(for: set) {
            let size = block.size
            let sheetRect = NotebookSheets.rect(at: sheet)
            if y + size.height > sheetRect.maxY - Self.margin, y > sheetRect.minY + Self.margin, size.height <= sheetRect.height - 2 * Self.margin {
                sheet += 1
                y = NotebookSheets.rect(at: sheet).minY + Self.margin
            }
            guard let cgImage = block.cgImage, let prepared = ImageImport.encode(cgImage, hasAlpha: false, lossless: true) else { continue }
            let frame = CGRect(x: NotebookSheets.origin.x + Self.margin, y: y, width: size.width, height: size.height)
            let image = CanvasImage(frame: frame, imageData: prepared.data)
            image.isLocked = true
            context.insert(image)
            image.page = page
            ids.append(image.id)
            y += size.height + Self.spacing
            if y > NotebookSheets.rect(at: sheet).maxY {
                while y > NotebookSheets.rect(at: sheet).maxY { sheet += 1 }
                y = max(y, NotebookSheets.rect(at: sheet).minY + Self.margin)
            }
        }
        set.savedPageID = page.id
        set.savedImageIDs = ids
        page.modifiedAt = .now
        notebook.modifiedAt = .now
        try? context.save()
        Thumbnails.rebuild(page)
    }

    private static let margin: CGFloat = 24
    private static let spacing: CGFloat = 16

    private static func isBlank(_ page: NotebookPage) -> Bool {
        (page.images ?? []).isEmpty && (page.textBoxes ?? []).isEmpty
            && (page.drawingData.flatMap { $0.isEmpty ? nil : $0 } == nil)
    }

    /// Opens the finished sheet's page in the Practice notebook.
    func openSavedPage(of set: PracticeSet, in context: ModelContext) {
        guard let pageID = set.savedPageID, let notebook = Self.existingNotebook(in: context) else { return }
        notebook.currentPageID = pageID
        PalNavigator.shared.show(notebook: notebook.id, page: pageID)
        AppNavigator.shared.open(.notebook(notebook.id))
    }

    /// Opens the page a question came from in a window of its own, beside
    /// the sheet.
    func openSource(_ source: PracticeSource, in context: ModelContext) {
        if source.isPDF {
            if let page = source.page { PalNavigator.shared.show(pdf: source.itemID, pageIndex: max(page - 1, 0)) }
            AppNavigator.shared.openInNewWindow(.pdf(source.itemID))
            return
        }
        let id = source.itemID
        var descriptor = FetchDescriptor<Notebook>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        if let page = source.page, let notebook = (try? context.fetch(descriptor))?.first,
           let notebookPage = notebook.sortedPages[safe: page - 1] {
            notebook.currentPageID = notebookPage.id
            PalNavigator.shared.show(notebook: id, page: notebookPage.id)
        }
        AppNavigator.shared.openInNewWindow(.notebook(id))
    }
}
