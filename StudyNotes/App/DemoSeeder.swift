#if DEBUG && targetEnvironment(simulator)
import PDFKit
import PencilKit
import SwiftData
import UIKit

/// Sample notes for screenshots and demo videos, in the simulator only.
///
/// Launch with `-DemoMode YES`: the library opens from a separate store
/// (`Demo.store`, never synced to iCloud) and, the first time, fills it with
/// notebooks written in the study pal's handwriting and a few lecture PDFs
/// with highlights and margin notes. iCloud settings sync stays off for the
/// launch. `-DemoReset YES` throws the demo library away and makes it again.
enum DemoSeeder {
    nonisolated static var isOn: Bool { UserDefaults.standard.bool(forKey: "DemoMode") }

    nonisolated static var storeURL: URL {
        URL.applicationSupportDirectory.appending(path: "Demo.store")
    }

    /// Before the container opens: a reset deletes the old demo store.
    nonisolated static func prepare() {
        guard isOn, UserDefaults.standard.bool(forKey: "DemoReset") else { return }
        let path = storeURL.path(percentEncoded: false)
        for suffix in ["", "-shm", "-wal"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        try? FileManager.default.removeItem(at: FileStore.pdfDirectory)
        try? FileManager.default.removeItem(at: FileStore.thumbnailDirectory)
    }

    @MainActor
    static func seedIfNeeded(_ container: ModelContainer) {
        guard isOn else { return }
        let defaults = UserDefaults.standard
        defaults.set("Mochi", forKey: StudyPalCharacter.nameKey)
        defaults.set(true, forKey: "studyPal.nameAsked")
        let context = container.mainContext
        let existing = (try? context.fetchCount(FetchDescriptor<Notebook>())) ?? 0
        if existing == 0 {
            let now = Date.now
            makeNotebooks(in: context, now: now)
            makePDFs(in: context, now: now)
            try? context.save()
        }
        chooseWhatOpens(in: context)
    }

    // MARK: What opens

    /// `-DemoOpen <title>` opens that notebook or PDF at launch (nothing: the
    /// library), and `-DemoPage <title>` the notebook page (`grid`: the
    /// page grid). Set before `AppNavigator` reads what was open.
    @MainActor
    private static func chooseWhatOpens(in context: ModelContext) {
        let defaults = UserDefaults.standard
        let navigationKey = "navigation.open"
        let title = defaults.string(forKey: "DemoOpen") ?? ""
        let notebooks = (try? context.fetch(FetchDescriptor<Notebook>())) ?? []
        let pdfs = (try? context.fetch(FetchDescriptor<PDFItem>())) ?? []
        for notebook in notebooks { defaults.removeObject(forKey: "notebook.showsPage.\(notebook.id.uuidString)") }
        var path: [OpenTarget] = []
        if let notebook = notebooks.first(where: { $0.title == title }) {
            let pageTitle = defaults.string(forKey: "DemoPage") ?? ""
            if pageTitle != "grid" {
                let page = notebook.sortedPages.first { $0.title == pageTitle } ?? notebook.sortedPages.first
                notebook.currentPageID = page?.id
                defaults.set(true, forKey: "notebook.showsPage.\(notebook.id.uuidString)")
            }
            path = [.notebook(notebook.id)]
        } else if let pdf = pdfs.first(where: { $0.title == title }) {
            pdf.readingPosition = nil
            path = [.pdf(pdf.id)]
        }
        try? context.save()
        if let data = try? JSONEncoder().encode(path), !path.isEmpty {
            defaults.set(data, forKey: navigationKey)
        } else {
            defaults.removeObject(forKey: navigationKey)
        }
    }

    /// After launch: `-DemoChat YES` opens her chat card, and `-DemoTour YES`
    /// walks through the library for a screen recording.
    @MainActor
    static func startShow(_ container: ModelContainer) {
        guard isOn else { return }
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "DemoChat") {
            Task {
                try? await Task.sleep(for: .seconds(max(defaults.double(forKey: "DemoChatDelay"), 2.5)))
                Pal.shared.isPaletteOpen = true
            }
        }
        guard defaults.bool(forKey: "DemoTour") else { return }
        let context = container.mainContext
        let notebooks = (try? context.fetch(FetchDescriptor<Notebook>())) ?? []
        let pdfs = (try? context.fetch(FetchDescriptor<PDFItem>())) ?? []
        func notebook(_ title: String) -> OpenTarget? { notebooks.first { $0.title == title }.map { .notebook($0.id) } }
        func pdf(_ title: String) -> OpenTarget? { pdfs.first { $0.title == title }.map { .pdf($0.id) } }
        for item in notebooks {
            item.currentPageID = item.sortedPages.first?.id
            defaults.set(true, forKey: "notebook.showsPage.\(item.id.uuidString)")
        }
        // First a quick pass through everything, so the simulator has
        // warmed up its ink and PDF rendering (cut from the recording), then
        // the tour itself, after `-DemoTourDelay` seconds in all.
        let warmUp: [(OpenTarget?, Double)] = [
            (notebook("Cell Biology"), 6),
            (notebook("Calculus II"), 4),
            (pdf("Lecture 6 - Photosynthesis"), 3),
            (pdf("Chapter 3 - The Industrial Revolution"), 3),
        ]
        let warmUpTime = warmUp.reduce(0) { $0 + $1.1 }
        let steps: [(OpenTarget?, Double)] = warmUp + [
            (nil, max(defaults.double(forKey: "DemoTourDelay") - warmUpTime, 3.5)),
            (notebook("Cell Biology"), 6),
            (nil, 2.5),
            (pdf("Lecture 6 - Photosynthesis"), 6),
            (nil, 2.5),
            (notebook("Calculus II"), 5.5),
            (nil, 2.5),
            (pdf("Chapter 3 - The Industrial Revolution"), 5),
            (nil, 3),
        ]
        Task {
            for (target, seconds) in steps {
                // Leaving a notebook forgets its page, so it opens on the page again.
                if case .notebook(let id) = target, let item = notebooks.first(where: { $0.id == id }) {
                    item.currentPageID = item.sortedPages.first?.id
                    defaults.set(true, forKey: "notebook.showsPage.\(id.uuidString)")
                }
                AppNavigator.shared.path = target.map { [$0] } ?? []
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
    }

    // MARK: Ink

    static let ink = UIColor(red: 0.11, green: 0.12, blue: 0.16, alpha: 1)
    static let blue = UIColor(red: 0.13, green: 0.35, blue: 0.80, alpha: 1)
    static let red = UIColor(red: 0.84, green: 0.22, blue: 0.20, alpha: 1)
    static let green = UIColor(red: 0.15, green: 0.60, blue: 0.33, alpha: 1)
    /// What the study pal writes in.
    static let pal = UIColor(red: 0.52, green: 0.30, blue: 0.86, alpha: 1)

    /// Strokes for one page, written top to bottom.
    private struct Page {
        /// The top-left of the screen when the page opens, at 100%.
        /// (The middle of `NotebookCanvasController.canvasExtent`.)
        static let origin = CGPoint(x: 50_000, y: 50_000)
        var strokes: [PKStroke] = []
        var boxes: [(CGRect, NSAttributedString)] = []
        var seed: UInt64 = 1

        /// Writes by hand with its top-left at `x`, `y` (screen points from the page's top-left) and returns where it went, in the same points.
        @discardableResult
        mutating func write(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat = 26, width: CGFloat? = nil, color: UIColor = DemoSeeder.ink, pen: CGFloat = 2.6) -> CGRect {
            seed &+= 7
            let writing = PalInk.handwriting(text, origin: Self.point(x, y), letterHeight: size, maxWidth: width, color: color, penWidth: Self.drawn(pen), seed: seed)
            strokes += writing.strokes
            return writing.bounds.offsetBy(dx: -Self.origin.x, dy: -Self.origin.y)
        }

        mutating func mark(_ kind: PalInk.Mark, around rect: CGRect, to: CGPoint? = nil, color: UIColor = DemoSeeder.ink, pen: CGFloat = 2.6) {
            seed &+= 7
            strokes += PalInk.mark(kind, around: rect.offsetBy(dx: Self.origin.x, dy: Self.origin.y), to: to.map { Self.point($0.x, $0.y) }, color: color, penWidth: Self.drawn(pen), seed: seed)
        }

        mutating func sketch(_ paths: [String], in rect: CGRect, color: UIColor = DemoSeeder.ink, pen: CGFloat = 2.6) {
            seed &+= 7
            strokes += PalInk.sketch(paths, in: rect.offsetBy(dx: Self.origin.x, dy: Self.origin.y), color: color, penWidth: Self.drawn(pen), seed: seed).strokes
        }

        /// The pens here were picked by eye as PencilKit point sizes, which
        /// draw a line 2 × size − 4 wide (`PalInk.pointSize(drawing:)`):
        /// the width each one drew, so the pages look as they did, but
        /// never so fine it vanishes.
        static func drawn(_ pen: CGFloat) -> CGFloat {
            max(pen * 2 - 4, 1.2)
        }

        mutating func type(_ text: NSAttributedString, x: CGFloat, y: CGFloat, width: CGFloat) {
            boxes.append((CGRect(x: Self.origin.x + x, y: Self.origin.y + y, width: width, height: 0), text))
        }

        static func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + x, y: origin.y + y)
        }
    }

    private static func typed(_ parts: [(String, Bool)], size: CGFloat = 18, color: UIColor = .black) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for (part, bold) in parts {
            let font = bold ? UIFont.systemFont(ofSize: size, weight: .semibold) : UIFont.systemFont(ofSize: size)
            text.append(NSAttributedString(string: part, attributes: [.font: font, .foregroundColor: color]))
        }
        return text
    }

    // MARK: Notebooks

    @MainActor
    private static func makeNotebooks(in context: ModelContext, now: Date) {
        let notebooks: [(String, [(String, Page)])] = [
            ("Cell Biology", [("Organelles", organelles()), ("Mitosis", mitosis()), ("Exam Review", examReview())]),
            ("Calculus II", [("Integration by Parts", integration()), ("Practice", calculusPractice())]),
            ("Spanish Vocabulary", [("Unit 4: School", spanish())]),
            ("World History", [("Causes of WWI", history())]),
            ("Organic Chemistry", [("Functional Groups", chemistry())]),
        ]
        for (index, (title, pages)) in notebooks.enumerated() {
            let notebook = Notebook(title: title)
            context.insert(notebook)
            let stamp = now.addingTimeInterval(-1_500 - Double(index) * 3_600 * 7)
            for (pageIndex, (pageTitle, content)) in pages.enumerated() {
                let page = NotebookPage(sortIndex: pageIndex)
                context.insert(page)
                page.notebook = notebook
                page.title = pageTitle
                page.drawingData = PKDrawing(strokes: content.strokes).dataRepresentation()
                // The whole page in portrait (1032 points wide), just under the toolbar.
                page.viewport = Viewport(centerX: Page.origin.x + 600, centerY: Page.origin.y + 760, zoom: 0.86)
                for (frame, text) in content.boxes {
                    let box = TextBox(x: frame.minX, y: frame.minY, width: frame.width)
                    context.insert(box)
                    box.richText = RichText.encode(text)
                    box.plainText = text.string
                    box.notebookPage = page
                }
                page.modifiedAt = stamp
                if pageIndex == 0 { notebook.currentPageID = page.id }
            }
            notebook.createdAt = stamp.addingTimeInterval(-86_400 * 12)
            notebook.modifiedAt = stamp
            notebook.lastOpenedAt = stamp
            try? context.save()
            for page in notebook.sortedPages { Thumbnails.rebuild(page) }
        }
    }

    private static func organelles() -> Page {
        var page = Page()
        let title = page.write("The Cell - Organelles", x: 70, y: 96, size: 42, pen: 3.2)
        page.mark(.underline, around: title, color: blue, pen: 3)

        // A cell, by hand.
        let cell = CGRect(x: 60, y: 200, width: 450, height: 340)
        page.sketch([
            "A 50 38 46 34 0 360",
            "A 42 36 13 11 0 360",
            "A 44 37 4 3.5 0 360",
            "A 74 22 8 4 -15 360",
            "M 68 23 Q 70 20 72 23 Q 74 26 76 22 Q 78 19 80 22",
            "A 72 55 8 4 20 360",
            "M 66 54 Q 68 51 70 54 Q 72 57 74 54 Q 76 51 78 55",
            "M 20 50 Q 24 46 28 50 Q 32 54 36 50",
            "M 22 55 Q 26 51 30 55 Q 34 59 38 55",
            "M 56 58 Q 60 56 64 58",
            "M 55 62 Q 60 60 65 62",
            "M 54 66 Q 60 64 66 66",
        ], in: cell, color: ink)
        for (x, y) in [(24.0, 26.0), (30.0, 20.0), (60.0, 16.0), (84.0, 40.0), (26.0, 64.0), (40.0, 62.0)] {
            page.sketch(["A \(x) \(y) 0.9 0.9 0 360"], in: cell, color: ink, pen: 3.4)
        }
        let nucleus = page.write("nucleus", x: 64, y: 572, size: 22, color: blue)
        page.mark(.arrow, around: nucleus, to: CGPoint(x: cell.minX + 0.40 * cell.width, y: cell.minY + 0.58 * cell.width * 0.76 - 6), color: blue, pen: 2.6)
        let mito = page.write("mitochondrion", x: 330, y: 572, size: 22, color: blue)
        page.mark(.arrow, around: mito, to: CGPoint(x: cell.minX + 0.70 * cell.width, y: cell.minY + 0.62 * cell.width * 0.76), color: blue, pen: 2.6)

        // What each one does.
        var y: CGFloat = 214
        for line in ["Nucleus - holds the DNA", "Mitochondria - make ATP", "Ribosomes - build proteins", "Golgi - packs + ships them", "ER - folds new proteins"] {
            let written = page.write(line, x: 600, y: y, size: 25, width: 520)
            y = written.maxY + 18
        }
        page.type(typed([("Quiz Friday: ", true), ("label all 8 organelles and say what each one does.", false)]), x: 600, y: y + 14, width: 360)

        // A question, and the study pal's answer beside it.
        let question = page.write("Why do muscle cells have so many mitochondria?", x: 74, y: 680, size: 25, width: 470)
        page.mark(.circle, around: question.insetBy(dx: -14, dy: -12), color: red, pen: 2.4)
        let answer = page.write("They burn tons of energy! More mitochondria = more ATP for every contraction.", x: 640, y: 690, size: 23, width: 400, color: pal, pen: 2.8)
        page.mark(.arrow, around: answer, to: CGPoint(x: question.maxX + 22, y: question.midY), color: pal, pen: 2.8)
        return page
    }

    private static func mitosis() -> Page {
        var page = Page()
        let title = page.write("Mitosis - 4 stages", x: 70, y: 96, size: 42, pen: 3.2)
        page.mark(.underline, around: title, color: green, pen: 3)
        let stages: [(String, [String])] = [
            ("Prophase", ["A 50 50 40 40 0 360", "M 35 40 Q 40 30 45 42", "M 55 55 Q 62 45 66 58", "M 40 62 Q 48 70 52 60"]),
            ("Metaphase", ["A 50 50 40 40 0 360", "M 50 14 V 86", "M 44 30 L 56 40 M 56 30 L 44 40", "M 44 46 L 56 56 M 56 46 L 44 56", "M 44 62 L 56 72 M 56 62 L 44 72"]),
            ("Anaphase", ["A 50 50 40 40 0 360", "M 30 30 L 22 40 L 30 50", "M 30 52 L 22 62 L 30 72", "M 70 30 L 78 40 L 70 50", "M 70 52 L 78 62 L 70 72"]),
            ("Telophase", ["A 28 50 24 30 0 360", "A 72 50 24 30 0 360", "A 28 50 9 9 0 360", "A 72 50 9 9 0 360"]),
        ]
        for (index, (name, shape)) in stages.enumerated() {
            let x = 70 + CGFloat(index) * 275
            page.sketch(shape, in: CGRect(x: x, y: 230, width: 190, height: 190), color: ink)
            page.write(name, x: x + 20, y: 450, size: 26, color: blue)
            if index < stages.count - 1 {
                page.mark(.arrow, around: CGRect(x: x + 196, y: 320, width: 8, height: 10), to: CGPoint(x: x + 262, y: 325), color: ink, pen: 2.8)
            }
        }
        page.write("PMAT - the order never changes", x: 70, y: 580, size: 28)
        page.write("Cytokinesis splits the cell in two right after telophase.", x: 70, y: 650, size: 24, width: 700)
        page.type(typed([("Tip: ", true), ("draw each stage from memory once a day before the exam.", false)]), x: 70, y: 760, width: 420)
        return page
    }

    private static func examReview() -> Page {
        var page = Page()
        page.write("Exam 2 Review", x: 70, y: 96, size: 42, pen: 3.2)
        page.write("Tuesday, Dec 1", x: 70, y: 170, size: 24, color: red)
        var y: CGFloat = 240
        let items = ["Cell membrane + transport", "Organelles and their jobs", "Mitosis vs meiosis", "Cellular respiration", "Photosynthesis (lecture 6)"]
        for (index, item) in items.enumerated() {
            let box = CGRect(x: 76, y: y + 4, width: 26, height: 26)
            page.mark(.box, around: box, color: ink, pen: 2)
            let line = page.write(item, x: 124, y: y, size: 27)
            if index < 3 { page.mark(.check, around: CGRect(x: 72, y: y - 4, width: 30, height: 30), color: green, pen: 3) }
            y = max(line.maxY, box.maxY) + 30
        }
        page.write("You've got 3 of 5 down! Want me to quiz you on respiration next?", x: 124, y: y + 30, size: 24, width: 640, color: pal, pen: 2.8)
        return page
    }

    private static func integration() -> Page {
        var page = Page()
        let title = page.write("Integration by Parts", x: 70, y: 96, size: 42, pen: 3.2)
        page.mark(.underline, around: title, color: red, pen: 3)
        page.type(typed([("∫ u dv  =  uv  −  ∫ v du", true)], size: 30), x: 70, y: 190, width: 420)
        page.write("Pick u with LIATE - Log, Inverse trig, Algebraic, Trig, Exp", x: 70, y: 270, size: 23, width: 640, color: blue)
        page.write("Example - integrate x e^x dx", x: 70, y: 360, size: 27)
        page.write("u = x        dv = e^x dx", x: 100, y: 420, size: 26)
        page.write("du = dx      v = e^x", x: 100, y: 475, size: 26)
        let result = page.write("= x e^x - e^x + C", x: 100, y: 545, size: 30)
        page.mark(.box, around: result.insetBy(dx: -12, dy: -10), color: ink, pen: 2.2)
        page.mark(.check, around: result.insetBy(dx: -12, dy: -10), color: green, pen: 3.2)
        page.write("Nice! I checked it by differentiating - you get x e^x back.", x: 100, y: 640, size: 22, width: 460, color: pal, pen: 2.8)

        // A quick graph.
        page.sketch([
            "M 0 86 H 100", "M 22 98 V 2",
            "M 96 83 L 100 86 L 96 89", "M 19 6 L 22 2 L 25 6",
            "0 88.5 8 89.5 15 89 22 86 32 80 42 70 52 56 60 40 66 22 70 6",
        ], in: CGRect(x: 800, y: 330, width: 320, height: 320), color: ink)
        page.write("y = x e^x", x: 960, y: 622, size: 22, color: blue)
        return page
    }

    private static func calculusPractice() -> Page {
        var page = Page()
        page.write("Practice set", x: 70, y: 96, size: 42, pen: 3.2)
        page.write("1)  integrate x cos x dx", x: 70, y: 200, size: 27)
        page.write("= x sin x + cos x + C", x: 120, y: 260, size: 27)
        page.write("2)  integrate ln x dx", x: 70, y: 360, size: 27)
        let wrong = page.write("= x ln x + C", x: 120, y: 420, size: 27)
        page.mark(.cross, around: wrong.insetBy(dx: -8, dy: -6), color: red, pen: 3)
        page.write("Close! You lost the - x. It's x ln x - x + C.", x: 520, y: 420, size: 22, width: 420, color: pal, pen: 2.8)
        return page
    }

    private static func spanish() -> Page {
        var page = Page()
        let title = page.write("Unidad 4 - La escuela", x: 70, y: 96, size: 42, pen: 3.2)
        page.mark(.underline, around: title, color: green, pen: 3)
        let words = [
            ("la biblioteca", "library"), ("el examen", "exam"), ("la tarea", "homework"),
            ("aprender", "to learn"), ("el horario", "schedule"), ("la mochila", "backpack"),
            ("el cuaderno", "notebook"), ("sacar buena nota", "to get a good grade"),
        ]
        var y: CGFloat = 210
        for (spanish, english) in words {
            page.write(spanish, x: 80, y: y, size: 27, color: blue)
            page.write(english, x: 480, y: y, size: 25)
            y += 66
        }
        page.mark(.bracket, around: CGRect(x: 70, y: 200, width: 10, height: 330), color: red, pen: 2.4)
        page.write("know these by Thursday!", x: 80, y: y + 10, size: 26, color: red)
        return page
    }

    private static func history() -> Page {
        var page = Page()
        let title = page.write("Causes of WWI - M.A.I.N.", x: 70, y: 96, size: 42, pen: 3.2)
        page.mark(.underline, around: title, color: red, pen: 3)
        let causes = [
            ("Militarism", "arms race, huge armies"),
            ("Alliances", "Triple Entente vs Triple Alliance"),
            ("Imperialism", "competing for colonies"),
            ("Nationalism", "pride + rivalry, Balkans"),
        ]
        var y: CGFloat = 220
        for (name, detail) in causes {
            let head = page.write(name, x: 80, y: y, size: 30, color: blue)
            page.mark(.circle, around: CGRect(x: head.minX - 6, y: head.minY - 4, width: 34, height: head.height + 8), color: red, pen: 2)
            page.write(detail, x: 430, y: y + 4, size: 25, width: 520)
            y += 96
        }
        page.write("The spark - June 28, 1914, Archduke Franz Ferdinand is shot in Sarajevo", x: 80, y: y + 20, size: 24, width: 820)
        return page
    }

    private static func chemistry() -> Page {
        var page = Page()
        page.write("Functional Groups", x: 70, y: 96, size: 42, pen: 3.2)
        page.sketch(["M 50 10 L 85 30 L 85 70 L 50 90 L 15 70 L 15 30 Z", "A 50 50 24 24 0 360"], in: CGRect(x: 80, y: 200, width: 220, height: 220), color: ink)
        page.write("benzene", x: 130, y: 440, size: 24, color: blue)
        var y: CGFloat = 210
        for line in ["-OH   alcohol", "-COOH   carboxylic acid", "-NH2   amine", "C=O   ketone / aldehyde", "-COO-   ester (smells fruity!)"] {
            let written = page.write(line, x: 420, y: y, size: 26)
            y = written.maxY + 26
        }
        page.type(typed([("Lab Monday: ", true), ("bring goggles and the esters worksheet.", false)]), x: 420, y: y + 20, width: 380)
        return page
    }

    // MARK: PDFs

    @MainActor
    private static func makePDFs(in context: ModelContext, now: Date) {
        let lecture = makePDF(title: "Lecture 6 - Photosynthesis", data: photosynthesisSlides(), in: context, opened: now.addingTimeInterval(-1_800))
        let reading = makePDF(title: "Chapter 3 - The Industrial Revolution", data: industrialReading(), in: context, opened: now.addingTimeInterval(-26_000))
        _ = makePDF(title: "Problem Set 4 - Integration", data: problemSet(), in: context, opened: now.addingTimeInterval(-90_000))

        if let lecture {
            highlight("Happens in the chloroplast", page: 1, color: .yellow, in: lecture, context: context)
            highlight("light energy into chemical energy", page: 1, color: .green, in: lecture, context: context)
            highlight("splits water and releases O", page: 3, color: .green, in: lecture, context: context)
            highlight("ATP and NADPH", page: 3, color: .yellow, in: lecture, context: context)
            highlight("fixes CO", page: 4, color: .pink, in: lecture, context: context)

            let note = PalInk.handwriting("on the quiz!", origin: CGPoint(x: 700, y: 420), letterHeight: 30, maxWidth: nil, color: red, penWidth: Page.drawn(2.6), seed: 41)
            var strokes = note.strokes
            strokes += PalInk.mark(.arrow, around: note.bounds, to: CGPoint(x: 560, y: 360), color: red, penWidth: Page.drawn(2.4), seed: 42)
            addInk(strokes, page: 1, to: lecture, context: context)

            var diagram = PalInk.mark(.circle, around: CGRect(x: 560, y: 540, width: 200, height: 56), to: nil, color: blue, penWidth: Page.drawn(2.6), seed: 43)
            diagram += PalInk.handwriting("where the Calvin cycle runs", origin: CGPoint(x: 620, y: 630), letterHeight: 24, maxWidth: 360, color: blue, penWidth: Page.drawn(2.4), seed: 44).strokes
            addInk(diagram, page: 2, to: lecture, context: context)

            let box = TextBox(x: 620, y: 520, width: 330, pageIndex: 3)
            context.insert(box)
            let text = typed([("Mochi: ", true), ("the O₂ you breathe comes from the water, not the CO₂!", false)], size: 17)
            box.richText = RichText.encode(text)
            box.plainText = text.string
            box.pdf = lecture
        }
        if let reading {
            highlight("the first factories", page: 0, color: .yellow, in: reading, context: context)
            highlight("steam engine", page: 0, color: .green, in: reading, context: context)
            highlight("Workers moved from farms to fast-growing cities", page: 1, color: .yellow, in: reading, context: context)
            highlight("child labor", page: 1, color: .pink, in: reading, context: context)
        }
        try? context.save()
    }

    @MainActor
    private static func makePDF(title: String, data: Data, in context: ModelContext, opened: Date) -> PDFItem? {
        let id = UUID()
        let fileName = "\(id.uuidString).pdf"
        let url = FileStore.pdfURL(fileName: fileName)
        guard (try? data.write(to: url, options: .atomic)) != nil, let document = PDFDocument(url: url) else { return nil }
        if let page = document.page(at: 0) {
            try? page.thumbnail(of: PDFImporter.thumbnailSize, for: .cropBox).pngData()?.write(to: FileStore.thumbnailURL(for: id), options: .atomic)
        }
        let item = PDFItem(id: id, title: title, fileName: fileName, pageCount: document.pageCount)
        item.fileData = data
        item.importedAt = opened.addingTimeInterval(-86_400 * 5)
        item.lastOpenedAt = opened
        item.modifiedAt = opened
        context.insert(item)
        return item
    }

    @MainActor
    private static func highlight(_ phrase: String, page index: Int, color: HighlightColor, in item: PDFItem, context: ModelContext) {
        guard let document = PDFDocument(url: FileStore.pdfURL(fileName: item.fileName)),
              let page = document.page(at: index) else { return }
        let found = document.findString(phrase, withOptions: [.caseInsensitive]).first { $0.pages.contains(page) }
        guard let found else { return }
        let rects = found.selectionsByLine().map { CodableRect($0.bounds(for: page)) }
        let highlight = Highlight(pageIndex: index, color: color, rects: rects, text: found.string ?? phrase)
        context.insert(highlight)
        highlight.pdf = item
    }

    @MainActor
    private static func addInk(_ strokes: [PKStroke], page: Int, to item: PDFItem, context: ModelContext) {
        let ink = PageInk(pageIndex: page, drawingData: PKDrawing(strokes: strokes).dataRepresentation())
        context.insert(ink)
        ink.pdf = item
    }

    // MARK: PDF pages

    private static let green700 = UIColor(red: 0.13, green: 0.47, blue: 0.29, alpha: 1)

    private static func photosynthesisSlides() -> Data {
        let size = CGSize(width: 1024, height: 768)
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size))
        let title = UIFont.systemFont(ofSize: 44, weight: .bold)
        let body = UIFont.systemFont(ofSize: 27)

        func slide(_ context: UIGraphicsPDFRendererContext, _ heading: String, _ bullets: [String], number: Int, draw: ((CGContext) -> Void)? = nil) {
            context.beginPage()
            green700.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: size.width, height: 14))
            (heading as NSString).draw(at: CGPoint(x: 70, y: 60), withAttributes: [.font: title, .foregroundColor: UIColor.black])
            var y: CGFloat = 180
            let width: CGFloat = draw == nil ? 880 : 460
            for bullet in bullets {
                let text = NSAttributedString(string: "•  " + bullet, attributes: [.font: body, .foregroundColor: UIColor.darkGray])
                let rect = text.boundingRect(with: CGSize(width: width, height: 400), options: [.usesLineFragmentOrigin], context: nil)
                text.draw(with: CGRect(x: 80, y: y, width: width, height: rect.height), options: [.usesLineFragmentOrigin], context: nil)
                y += rect.height + 26
            }
            draw?(context.cgContext)
            ("BIO 101 · Lecture 6 · \(number)" as NSString).draw(at: CGPoint(x: 70, y: 720), withAttributes: [.font: UIFont.systemFont(ofSize: 15), .foregroundColor: UIColor.gray])
        }

        return renderer.pdfData { context in
            context.beginPage()
            green700.setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            ("Photosynthesis" as NSString).draw(at: CGPoint(x: 80, y: 290), withAttributes: [.font: UIFont.systemFont(ofSize: 76, weight: .heavy), .foregroundColor: UIColor.white])
            ("How plants turn sunlight into sugar" as NSString).draw(at: CGPoint(x: 84, y: 395), withAttributes: [.font: UIFont.systemFont(ofSize: 32), .foregroundColor: UIColor.white.withAlphaComponent(0.85)])
            ("BIO 101 · Lecture 6" as NSString).draw(at: CGPoint(x: 84, y: 640), withAttributes: [.font: UIFont.systemFont(ofSize: 22, weight: .medium), .foregroundColor: UIColor.white.withAlphaComponent(0.7)])

            slide(context, "The big picture", [
                "Plants, algae and some bacteria turn light energy into chemical energy.",
                "6CO₂ + 6H₂O + light → C₆H₁₂O₆ + 6O₂",
                "Happens in the chloroplast, mostly in leaf cells.",
                "Two stages: the light reactions and the Calvin cycle.",
            ], number: 2)

            slide(context, "Inside the chloroplast", [
                "Outer and inner membranes",
                "Thylakoids: stacked discs (grana) that hold chlorophyll",
                "Stroma: the fluid around the stacks",
            ], number: 3) { cg in
                let outer = UIBezierPath(roundedRect: CGRect(x: 560, y: 190, width: 400, height: 300), cornerRadius: 150)
                UIColor(red: 0.86, green: 0.95, blue: 0.86, alpha: 1).setFill()
                outer.fill()
                green700.setStroke()
                outer.lineWidth = 5
                outer.stroke()
                for stack in 0..<4 {
                    for disc in 0..<4 {
                        let rect = CGRect(x: 620 + CGFloat(stack) * 80, y: 280 + CGFloat(disc) * 26 + CGFloat(stack % 2) * 30, width: 60, height: 20)
                        let path = UIBezierPath(ovalIn: rect)
                        UIColor(red: 0.30, green: 0.66, blue: 0.35, alpha: 1).setFill()
                        path.fill()
                    }
                }
                ("thylakoid stacks (grana)" as NSString).draw(at: CGPoint(x: 600, y: 505), withAttributes: [.font: UIFont.systemFont(ofSize: 20), .foregroundColor: UIColor.darkGray])
                ("stroma" as NSString).draw(at: CGPoint(x: 625, y: 555), withAttributes: [.font: UIFont.systemFont(ofSize: 26, weight: .semibold), .foregroundColor: green700])
                _ = cg
            }

            slide(context, "Light reactions", [
                "Take place in the thylakoid membranes.",
                "Chlorophyll absorbs red and blue light.",
                "Photosystem II splits water and releases O₂.",
                "Make ATP and NADPH to power the Calvin cycle.",
            ], number: 4)

            slide(context, "The Calvin cycle", [
                "Runs in the stroma and doesn't need light directly.",
                "The enzyme RuBisCO fixes CO₂ onto RuBP.",
                "Uses ATP and NADPH from the light reactions.",
                "Builds G3P, which becomes glucose.",
            ], number: 5) { _ in
                let center = CGPoint(x: 770, y: 380)
                let ring = UIBezierPath(arcCenter: center, radius: 150, startAngle: 0.3, endAngle: 2 * .pi - 0.1, clockwise: true)
                green700.setStroke()
                ring.lineWidth = 8
                ring.stroke()
                let labels = [("CO₂ in", CGPoint(x: 880, y: 230)), ("G3P out", CGPoint(x: 880, y: 520)), ("RuBP", CGPoint(x: 570, y: 370))]
                for (label, point) in labels {
                    (label as NSString).draw(at: point, withAttributes: [.font: UIFont.systemFont(ofSize: 24, weight: .semibold), .foregroundColor: UIColor.darkGray])
                }
            }

            slide(context, "Review questions", [
                "Where in the chloroplast does each stage happen?",
                "Where does the oxygen that plants release come from?",
                "Why does the Calvin cycle stop in the dark after a while?",
            ], number: 6)
        }
    }

    private static func industrialReading() -> Data {
        let size = CGSize(width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size))
        let paragraphs = [
            "In the middle of the eighteenth century, most people in Britain still lived in villages and made a living from the land. Cloth was spun and woven by hand at home, and goods moved slowly along rough roads and rivers. Within a hundred years that world had changed beyond recognition. Historians call this change the Industrial Revolution.",
            "It began with textiles. Inventions such as the spinning jenny and the water frame let one worker do the work of many, and the machines were soon too large and too expensive for a cottage. Owners gathered them in large buildings beside fast rivers, and the first factories were born. Workers now came to the machines, kept regular hours and were paid wages.",
            "The steam engine freed factories from the riverbank. James Watt's improved design of the 1770s used far less coal than earlier engines and could turn wheels directly, so mills could be built wherever coal could be delivered. Steam soon drove pumps in mines, looms in mills and, by the 1830s, locomotives on the new railways.",
            "Coal and iron fed each other. Better engines pumped water from deeper mines, more coal fired more furnaces, and cheaper iron built more engines, rails and bridges. Canals and then railways cut the cost of moving heavy goods, and towns in the north of England grew around the pits and the mills.",
            "Workers moved from farms to fast-growing cities such as Manchester and Leeds. Housing was built quickly and cheaply, often without clean water or drains, and diseases like cholera spread fast. Shifts of twelve hours or more were common, and child labor was widespread in mills and mines, where small hands and bodies were useful to owners.",
            "Over time, workers organized. Early trade unions were often banned, but pressure from workers, reformers and writers led to laws such as the Factory Act of 1833, which limited the hours children could work and required inspectors to enforce it. Later acts shortened the working day for women and young people.",
            "By 1850, Britain produced more iron and cotton cloth than the rest of the world combined, and the new methods were spreading to Belgium, France, Germany and the United States. The revolution changed not only how goods were made, but where people lived, how families worked and how governments saw their duties.",
            "Questions to think about: Why did industrialization start in Britain rather than elsewhere? Which changes improved people's lives, and which made them harder? How do the debates of the 1830s about working hours compare with debates about work today?",
        ]
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5
        style.paragraphSpacing = 14
        let body = NSMutableAttributedString()
        for paragraph in paragraphs {
            body.append(NSAttributedString(string: paragraph + "\n", attributes: [.font: UIFont(name: "Georgia", size: 14) ?? UIFont.systemFont(ofSize: 14), .foregroundColor: UIColor.black, .paragraphStyle: style]))
        }
        let storage = NSTextStorage(attributedString: body)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        return renderer.pdfData { context in
            var pageNumber = 0
            var index = 0
            while index < layout.numberOfGlyphs || pageNumber == 0 {
                context.beginPage()
                pageNumber += 1
                var top: CGFloat = 72
                if pageNumber == 1 {
                    ("CHAPTER 3" as NSString).draw(at: CGPoint(x: 72, y: 70), withAttributes: [.font: UIFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: UIColor.gray, .kern: 2])
                    ("The Industrial Revolution" as NSString).draw(at: CGPoint(x: 72, y: 92), withAttributes: [.font: UIFont(name: "Georgia-Bold", size: 28) ?? UIFont.boldSystemFont(ofSize: 28), .foregroundColor: UIColor.black])
                    top = 160
                }
                let frame = CGRect(x: 72, y: top, width: size.width - 144, height: size.height - top - 80)
                let container = NSTextContainer(size: frame.size)
                layout.addTextContainer(container)
                let range = layout.glyphRange(for: container)
                layout.drawGlyphs(forGlyphRange: range, at: frame.origin)
                ("\(pageNumber)" as NSString).draw(at: CGPoint(x: size.width / 2 - 4, y: size.height - 50), withAttributes: [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.gray])
                index = NSMaxRange(range)
                if range.length == 0 { break }
            }
        }
    }

    private static func problemSet() -> Data {
        let size = CGSize(width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size))
        let problems = [
            "∫ x eˣ dx", "∫ x cos x dx", "∫ ln x dx", "∫ x² sin x dx", "∫ eˣ cos x dx", "∫ arctan x dx",
        ]
        return renderer.pdfData { context in
            context.beginPage()
            ("MATH 152 · Problem Set 4" as NSString).draw(at: CGPoint(x: 72, y: 70), withAttributes: [.font: UIFont.systemFont(ofSize: 22, weight: .bold)])
            ("Integration by parts. Show your work. Due Friday." as NSString).draw(at: CGPoint(x: 72, y: 104), withAttributes: [.font: UIFont.systemFont(ofSize: 13), .foregroundColor: UIColor.darkGray])
            for (index, problem) in problems.enumerated() {
                let y = 160 + CGFloat(index) * 100
                ("\(index + 1).   \(problem)" as NSString).draw(at: CGPoint(x: 72, y: y), withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
            }
        }
    }
}
#endif
