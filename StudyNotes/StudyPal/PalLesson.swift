import UIKit

/// A lesson: the study pal teaching on your page the way a tutor does at a
/// board, talking you through it while she writes it (her `teach` tool).
///
/// Each step is a line she says and, usually, one thing she does on the
/// page while she says it (a heading or key phrase by hand, part of a
/// diagram, a label, a mark, a picture), with her usual page tools. Steps
/// play in order: her voice says the line while her hand (`PalHand`)
/// writes, paced to take about as long, and the next step starts once both
/// are done. In Chat mode the line shows in her card instead, with time to
/// read it.
///
/// It starts as soon as its first step has come in, while her mind is
/// still writing the rest (`feed`), so she starts teaching within moments
/// instead of after the whole lesson is made. Pictures start being made the
/// moment their step comes in, and go on the page when they're ready while
/// she goes on.
///
/// Things go where a tutor would put them: the first in free space beside
/// what you circled (or in view), and each next one on the line under the
/// one before (`PalPlace.under`), unless she says where. A diagram can grow
/// over several steps, with labels at its own coordinates, and a mark with
/// no place marks what she just wrote.
///
/// Like a tutor going from the book to the board and back, a step can turn
/// to the board (`turn_to`): a fresh page in her Board notebook, on their
/// screen, to explain on with room; and back to the book, the page the
/// lesson started on, to point at what it says now that it makes sense or
/// tuck a summary beside it.
@MainActor
final class PalLesson {
    static let toolName = "teach"

    /// How a lesson's lines reach the student, from `PalBrain`.
    struct Voice {
        /// Adds the line to her reply (her card shows it in Chat mode).
        let show: @MainActor (String) -> Void
        /// Says the line, returning once it's been said; false if it isn't
        /// said out loud (Chat mode, or she was hushed).
        let say: @MainActor (String) async -> Bool
        /// What she's doing besides talking, for her thought bubble.
        let activity: @MainActor (PalActivity?) -> Void
        /// Returns once she isn't paused (at once, if she isn't).
        let whilePaused: @MainActor () async -> Void
    }

    private struct Step {
        let say: String
        let tool: String?
        let input: [String: Any]
    }

    /// The tools a step can use: the ones that put something on the page,
    /// or show it.
    private static let stepTools: Set<String> = ["write_by_hand", "draw", "mark", "add_note", "highlight_text", "show_area", "clip_from_pdf", "add_image_from_web", "draw_picture", turnTool]
    /// The step that turns to the board, or back to the book: the lesson's
    /// own, not one of her tools.
    private static let turnTool = "turn_to"
    /// Tools that put something new in a free spot.
    private static let placingTools: Set<String> = ["write_by_hand", "add_note", "draw", "add_image_from_web", "draw_picture", "clip_from_pdf"]
    /// Tools that take a while: they go on without holding up the lesson.
    private static let slowTools: Set<String> = ["add_image_from_web", "draw_picture"]

    private var context: PalTools.Context
    private let voice: Voice
    private var scanner = PalStepScanner()
    private var steps: [Step] = []
    /// How many of the steps' objects have come in, including any that
    /// couldn't be read.
    private var received = 0
    private var isInputComplete = false
    private var isStopped = false
    private var isFinished = false
    private var player: Task<Void, Never>?
    private var nextStep: CheckedContinuation<Void, Never>?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// What each step did, for her, by step number.
    private var results: [Int: String] = [:]
    private var played = 0
    /// Pictures still on their way to the page.
    private var pictures: [Task<Void, Never>] = []
    /// Something went on a page.
    private(set) var changedPage = false

    /// What the lesson last put on a page, and which page: what a mark
    /// with no place marks.
    private var lastPlaced: (frame: CGRect, page: String)?
    /// The same, with a drawing taken whole (all the parts it was drawn
    /// in): what the next thing goes under, or beside.
    private var lastBlock: (frame: CGRect, page: String)?
    /// The last drawing: where its (0, 0) is, how big one of its units is,
    /// the box it was drawn in, and where all its parts are.
    private var lastDrawing: (origin: CGPoint, scale: CGFloat, box: CGSize, page: String, frame: CGRect)?

    /// The page the lesson started on, once it's turned to the board: what
    /// it turns back to.
    private var book: (stableID: UUID, itemID: UUID, kind: PalPageKind, pageInView: Int?, circle: PalCircle?)?
    /// Her board page in this lesson: turning to the board again comes back
    /// to it.
    private var board: (notebook: UUID, page: UUID)?
    /// The page the lesson last turned to: steps that don't say which page
    /// go on it.
    private weak var turnedTo: PalPage?
    /// On a fresh board, a line across the top of the view: the first thing
    /// goes under it, top left, like on a clean board.
    private var boardTop: (frame: CGRect, page: String)?
    /// On each PDF (by its `palStableID`), the page of it the lesson works
    /// on (from 0): steps that don't say stay on it when the PDF scrolls.
    private var pdfPages: [UUID: Int] = [:]

    init(context: PalTools.Context, voice: Voice) {
        self.context = context
        self.voice = voice
    }

    /// At least one step has played.
    var hasStarted: Bool { played > 0 }

    // MARK: Input

    /// The lesson's input so far, as it streams in: each step starts as
    /// soon as it's complete.
    func feed(_ json: String) {
        guard !isInputComplete, !isStopped else { return }
        for object in scanner.feed(json) { add(object) }
    }

    /// All of the input is in. Steps the stream didn't give one by one come
    /// from the whole of it.
    func finish(arguments: String) {
        guard !isInputComplete else { return }
        feed(arguments)
        if let input = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any],
           let all = input["steps"] as? [Any] {
            for object in all.dropFirst(received) { add(object as? [String: Any] ?? [:]) }
        }
        isInputComplete = true
        wake()
        startPlaying()
    }

    private func add(_ object: [String: Any]) {
        received += 1
        let say = (object["say"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var tool = (object["tool"] as? String)?.trimmingCharacters(in: .whitespaces)
        if tool?.isEmpty ?? true || tool == "null" || tool == "none" { tool = nil }
        let input = object["input"] as? [String: Any] ?? [:]
        if let tool, Self.slowTools.contains(tool), !isStopped {
            PalTools.prefetchPicture(tool, input: input)
        }
        steps.append(Step(say: say, tool: tool, input: input))
        wake()
        startPlaying()
    }

    // MARK: Playing

    private func startPlaying() {
        guard player == nil, !isStopped else { return }
        player = Task { [weak self] in await self?.play() }
    }

    private func wake() {
        let waiting = nextStep
        nextStep = nil
        waiting?.resume()
    }

    private func play() async {
        while !isStopped {
            // Paused: the next step waits (the one playing holds too: her
            // voice and her hand are paused).
            await voice.whilePaused()
            if isStopped { break }
            if played < steps.count {
                await perform(steps[played], number: played + 1)
                played += 1
            } else if isInputComplete {
                break
            } else {
                await withCheckedContinuation { nextStep = $0 }
            }
        }
        if !pictures.isEmpty {
            voice.activity(PalTools.status(for: "draw_picture"))
            for picture in pictures { await picture.value }
            voice.activity(nil)
        }
        isFinished = true
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume() }
    }

    /// Stops after the step that's playing; pictures still being made are
    /// left.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        for picture in pictures { picture.cancel() }
        PalTools.forgetPrefetchedPictures()
        wake()
        if player == nil {
            isFinished = true
            let waiting = waiters
            waiters = []
            for waiter in waiting { waiter.resume() }
        }
    }

    /// Waits for the whole lesson, and says what each step did, for her.
    func result() async -> PalTools.Outcome {
        if !isFinished { await withCheckedContinuation { waiters.append($0) } }
        var lines: [String] = []
        if isStopped, played < steps.count {
            lines.append("Stopped after step \(played) of \(steps.count).")
        } else {
            lines.append("Taught all \(steps.count) steps. They heard (or read) each line as it played, while you wrote, so don't repeat any of it; at most, end with one short line. Don't add to what you taught now: only if a step didn't work, fix just that.")
        }
        for number in results.keys.sorted() {
            if let result = results[number] { lines.append("Step \(number): \(result)") }
        }
        let failed = results.values.contains { $0.hasPrefix("Didn't work:") }
        return .text(lines.joined(separator: "\n"), isError: failed && !changedPage, changedPage: changedPage)
    }

    /// One step: she says its line while she does its part on the page,
    /// and it's over once both are.
    private func perform(_ step: Step, number: Int) async {
        let started = ContinuousClock.now
        let line = step.say
        let words = line.split(whereSeparator: \.isWhitespace).count
        var speaking: Task<Bool, Never>?
        if !line.isEmpty {
            voice.show(line)
            speaking = Task { [weak self] in await self?.voice.say(line) ?? false }
        }
        if step.tool == nil { PalTrace.record(.step(number: number, say: line, tool: nil, arguments: nil)) }
        if step.tool != nil {
            // Her hand takes about as long as the line (at a relaxed pace
            // of a little over two words a second).
            PalHand.shared.paceTarget = max(Double(words) / 2.4, 0.8)
            await act(step, number: number)
            PalHand.shared.paceTarget = nil
        }
        let wasSaid = await speaking?.value ?? false
        if !wasSaid, !line.isEmpty, !isStopped {
            // Not said out loud: time to read it before the next step (a
            // step that really explains something is a few sentences).
            let reading = min(max(Double(words) / 3.5, 1), 20)
            let elapsed = ContinuousClock.now - started
            let rest = Duration.seconds(reading) - elapsed
            if rest > .zero { try? await Task.sleep(for: rest) }
        }
    }

    /// Does a step's part on the page, placed as the lesson goes.
    private func act(_ step: Step, number: Int) async {
        guard let tool = step.tool else { return }
        guard Self.stepTools.contains(tool) else {
            results[number] = "Didn't work: \(tool) can't be a lesson step. Use it on its own."
            return
        }
        if tool == Self.turnTool {
            PalTrace.record(.step(number: number, say: step.say, tool: tool, arguments: nil))
            await turn(step.input, number: number)
            return
        }
        var input = step.input
        var context = self.context
        pinPage(tool, &input)
        let page = Self.page(for: tool, input: input)
        if let page { pinPDFPage(tool, on: page, &input) }
        let key = page.map { Self.key($0, pdfPage: input["pdf_page"]) } ?? ""
        // On a fresh board, from its top.
        let fromTop = lastBlock?.page != key && boardTop?.page == key
        let previous = lastBlock?.page == key ? lastBlock?.frame : fromTop ? boardTop?.frame : nil
        let lastThing = lastPlaced?.page == key ? lastPlaced?.frame : nil
        let drawing = lastDrawing?.page == key ? lastDrawing : nil

        // Lesson extras, turned into the tool's own input.
        let beside = input.removeValue(forKey: "beside") as? Bool ?? false
        let sameDrawing = input.removeValue(forKey: "same_drawing") as? Bool ?? false
        let continuesDrawing = tool == "draw" && sameDrawing && drawing != nil
        let xKey = tool == "clip_from_pdf" ? "to_x" : "x"
        let yKey = tool == "clip_from_pdf" ? "to_y" : "y"
        let hasSpot = Self.number(input[xKey]) != nil && Self.number(input[yKey]) != nil
        let isTucked = tool == "write_by_hand" && ["after_line", "above_text", "below_text"].contains { !(Self.text(input[$0]) ?? "").isEmpty }

        // Persian writing, and everything in a lesson taught in Persian,
        // goes from the right, the way a Persian board does.
        context.rightToLeft = PalInk.isRightToLeft(step.say)
            || (["write_by_hand", "add_note"].contains(tool) && PalInk.isRightToLeft(Self.text(input["text"]) ?? ""))

        if continuesDrawing, let drawing {
            // The same box, so the drawing's units land where they did before.
            let longer = max(drawing.box.width, drawing.box.height, 1)
            let fit = drawing.scale * 100 / longer
            input["x"] = Double(drawing.origin.x)
            input["y"] = Double(drawing.origin.y)
            input["width"] = Double(drawing.box.width * fit)
            input["height"] = Double(drawing.box.height * fit)
        } else if Self.placingTools.contains(tool), !hasSpot, !isTucked, let previous {
            if beside, !fromTop {
                context.beside = previous
            } else {
                context.under = previous
            }
        } else if tool == "mark", let lastThing,
                  Self.number(input["x"]) == nil, (Self.text(input["text"]) ?? "").isEmpty, (Self.text(input["line"]) ?? "").isEmpty {
            // A mark with no place: on what she just wrote.
            input["x"] = Double(lastThing.minX)
            input["y"] = Double(lastThing.minY)
            input["width"] = Double(lastThing.width)
            input["height"] = Double(lastThing.height)
        }
        // (JSONSerialization throws an exception, not an error, on what it can't write.)
        guard JSONSerialization.isValidJSONObject(input),
              let data = try? JSONSerialization.data(withJSONObject: input),
              let arguments = String(data: data, encoding: .utf8) else {
            results[number] = "Didn't work: its input couldn't be read."
            return
        }
        PalTrace.record(.step(number: number, say: step.say, tool: tool, arguments: arguments))

        if Self.slowTools.contains(tool) {
            // Made in the background (started when the step came in): it
            // goes on the page when it's ready, and she goes on.
            let context = context
            let stepInput = input
            pictures.append(Task { [weak self] in
                let outcome = await PalTools.run(name: tool, arguments: arguments, context: context)
                self?.record(outcome, tool: tool, number: number, input: stepInput, key: key, continuesDrawing: false)
            })
            return
        }
        let outcome = await PalTools.run(name: tool, arguments: arguments, context: context)
        record(outcome, tool: tool, number: number, input: input, key: key, continuesDrawing: continuesDrawing)
    }

    /// Keeps what a step did, and where it went, for the steps after it.
    /// `continuesDrawing`: a part of the last drawing.
    private func record(_ outcome: PalTools.Outcome, tool: String, number: Int, input: [String: Any], key: String, continuesDrawing: Bool) {
        PalTrace.record(.stepDone(number: number, tool: tool, outcome: outcome))
        let text = outcome.output as? String ?? ""
        results[number] = outcome.isError ? "Didn't work: \(text)" : "\(tool): \(text)"
        guard !outcome.isError else { return }
        if outcome.changedPage { changedPage = true }
        guard Self.placingTools.contains(tool) else { return }
        var placed = PalTools.placedFrame(in: text)
        if placed == nil, tool == "add_note", let id = PalTools.noteID(in: text), let page = Self.page(for: tool, input: input) {
            placed = PalTools.itemFrame(id, on: page, pageIndex: Self.number(input["pdf_page"]).map { Int($0) - 1 })
        }
        guard let frame = placed else { return }
        lastPlaced = (frame, key)
        var block = frame
        if continuesDrawing, let drawing = lastDrawing, drawing.page == key { block = block.union(drawing.frame) }
        lastBlock = (block, key)
        if tool == "draw", let map = Self.drawingMap(in: text) {
            let box = CGSize(width: Self.number(input["width"]) ?? 100, height: Self.number(input["height"]) ?? 100)
            lastDrawing = (map.origin, map.scale, box, key, block)
        }
    }

    // MARK: The board and the book

    /// A `turn_to` step: to the board (a fresh page to explain on, on their
    /// screen; the same one if the lesson's been there), or back to the
    /// book (the page the lesson started on).
    private func turn(_ input: [String: Any], number: Int) async {
        let to = (Self.text(input["to"]) ?? "").lowercased()
        guard to == "board" || to == "book" else {
            results[number] = "Didn't work: turn_to's `to` is \"board\" or \"book\"."
            return
        }
        // A picture still on its way goes up before she turns away.
        if !pictures.isEmpty {
            voice.activity(PalTools.status(for: "draw_picture"))
            for picture in pictures { await picture.value }
            voice.activity(nil)
        }
        guard !isStopped else { return }
        let workspace = PalWorkspace.shared
        if to == "board" {
            if book == nil, let here = turnedTo ?? workspace.focusedPage ?? workspace.visiblePages.first {
                let circle = context.circle?.pageID == here.palPageID ? context.circle : nil
                book = (here.palStableID, here.palItemID, here.palKind, here.palPageInView, circle)
            }
            let pageID: UUID
            var description = "the board page from before"
            if let board, PalAppTools.showNotebookPage(notebook: board.notebook, page: board.page) {
                pageID = board.page
            } else if let made = PalAppTools.newBoardPage(title: Self.text(input["title"])) {
                board = (made.notebook, made.page)
                pageID = made.page
                description = made.description
            } else {
                results[number] = "Didn't work: there was no page to turn to."
                return
            }
            guard let page = await Self.opened(pageID) else {
                results[number] = "Didn't work: the board page didn't open, so the steps after it went where they were."
                return
            }
            turnedTo = page
            let key = Self.key(page, pdfPage: nil)
            if lastBlock?.page != key {
                let visible = page.palSnapshot().area
                let inset = min(max(visible.width * 0.06, 24), 60)
                boardTop = (CGRect(x: visible.minX + inset, y: visible.minY + inset - 18,
                                   width: max(visible.width - inset * 2, 1), height: 0), key)
            }
            results[number] = "turn_to: On the board: \(description), \(workspace.shortID(of: page))."
        } else {
            guard let book else {
                results[number] = "turn_to: Still on the book (the lesson hadn't left it)."
                return
            }
            // On a PDF, the page the lesson was working on.
            let pdfPage = pdfPages[book.stableID] ?? book.circle?.pageIndex ?? book.pageInView
            if book.kind == .notebook {
                PalAppTools.showNotebookPage(notebook: book.itemID, page: book.stableID)
            } else {
                PalAppTools.showPDF(book.itemID, pageIndex: pdfPage)
            }
            guard let page = await Self.opened(book.stableID) else {
                results[number] = "Didn't work: the book didn't open again, so the steps after it went where they were."
                return
            }
            turnedTo = page
            if let circle = book.circle {
                // What they circled, on the page as it's open now.
                context.circle = PalCircle(pageID: page.palPageID, pageIndex: circle.pageIndex, rect: circle.rect, image: circle.image)
            }
            // Back where they were: what they circled, or what she last
            // put there.
            let key = Self.key(page, pdfPage: book.kind == .pdf ? pdfPage.map { $0 + 1 } : nil)
            if let area = book.circle?.rect ?? (lastBlock?.page == key ? lastBlock?.frame : nil) {
                page.palFollow(area, pageIndex: book.circle?.pageIndex ?? pdfPage)
            }
            results[number] = "turn_to: Back on the book: “\(page.palItemTitle)”, \(page.palWhere), \(workspace.shortID(of: page))."
        }
    }

    /// After a turn, a step that doesn't say which page goes on the page
    /// the lesson turned to (not whichever window they happen to be in);
    /// and a clip from the book's PDF comes from it, open or not.
    private func pinPage(_ tool: String, _ input: inout [String: Any]) {
        if tool == "clip_from_pdf", let book, book.kind == .pdf, (Self.text(input["pdf"]) ?? "").isEmpty {
            input["pdf"] = book.itemID.uuidString
        }
        guard let turnedTo, (Self.text(input["page"]) ?? "").isEmpty else { return }
        // A clip goes on a notebook page.
        if tool == "clip_from_pdf", turnedTo.palKind != .notebook { return }
        let name = PalWorkspace.shared.shortID(of: turnedTo)
        if name != "?" { input["page"] = name }
    }

    /// On a PDF, keeps a step on the lesson's page of it: the one the step
    /// names (from then on), else the one the lesson's been on, else what
    /// they circled or the page in view. Without it, a step that doesn't
    /// say goes on whichever page has scrolled into view, with what came
    /// before (to go under) on another page. A clip's `pdf_page` is the
    /// page it's copied from, so it's left alone.
    private func pinPDFPage(_ tool: String, on page: PalPage, _ input: inout [String: Any]) {
        guard page.palKind == .pdf, tool != "clip_from_pdf" else { return }
        if let named = Self.number(input["pdf_page"]) {
            pdfPages[page.palStableID] = Int(named) - 1
            return
        }
        let circled = context.circle?.pageID == page.palPageID ? context.circle?.pageIndex : nil
        guard let index = pdfPages[page.palStableID] ?? circled ?? page.palPageInView else { return }
        pdfPages[page.palStableID] = index
        input["pdf_page"] = index + 1
    }

    /// Waits a few seconds at most for the page `stableID` to be on their
    /// screen, and a moment more for it to settle (its scroll and zoom).
    private static func opened(_ stableID: UUID) async -> PalPage? {
        let workspace = PalWorkspace.shared
        let deadline = ContinuousClock.now + .seconds(4)
        var found: PalPage?
        while found == nil, ContinuousClock.now < deadline {
            if let page = workspace.focusedPage, page.palStableID == stableID {
                found = page
            } else {
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
        found = found ?? workspace.openPages.first { $0.palStableID == stableID }
        if found != nil { try? await Task.sleep(for: .milliseconds(250)) }
        return found
    }

    /// Which page something went on, the same when the page is opened
    /// again: what's placed next goes under what's there, not over it.
    private static func key(_ page: PalPage, pdfPage: Any?) -> String {
        "\(page.palStableID.uuidString) \(number(pdfPage).map { String(Int($0)) } ?? "")"
    }

    // MARK: Reading what tools said

    /// The page a step works on, the way the tool finds it.
    private static func page(for tool: String, input: [String: Any]) -> PalPage? {
        let workspace = PalWorkspace.shared
        if let name = text(input["page"]), !name.isEmpty { return workspace.page(shortID: name) }
        if tool == "clip_from_pdf" {
            return (workspace.visiblePages + workspace.openPages).first { $0.palKind == .notebook && $0.canAddImages }
        }
        return workspace.focusedPage ?? workspace.visiblePages.first
    }

    /// Where a drawing's (0, 0) went and how big its units are, from what
    /// `draw` said ("x = 120.0 + 1.5 × u, y = 300.0 + 1.5 × v").
    private static func drawingMap(in text: String) -> (origin: CGPoint, scale: CGFloat)? {
        guard let regex = try? NSRegularExpression(pattern: #"x = (-?\d+(?:\.\d+)?) \+ (\d+(?:\.\d+)?) × u, y = (-?\d+(?:\.\d+)?) \+ (\d+(?:\.\d+)?) × v"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let values = (1...4).compactMap { index -> CGFloat? in
            guard let range = Range(match.range(at: index), in: text), let value = Double(text[range]) else { return nil }
            return CGFloat(value)
        }
        guard values.count == 4, values[1] > 0 else { return nil }
        return (CGPoint(x: values[0], y: values[2]), values[1])
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    private static func text(_ value: Any?) -> String? {
        (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: The tool

    /// The `teach` tool, in the Responses API's format. Not strict: each
    /// step's input is whatever its own tool takes.
    static func definition(canDraw: Bool) -> [String: Any] {
        let tools = stepTools.filter { canDraw || !slowTools.contains($0) }.sorted()
        let pictures = canDraw
            ? " Pictures (draw_picture, add_image_from_web) start being made the moment you send their step and go on the page when ready, while you go on, so say what's coming (\"I'll put a picture of it beside this\")."
            : ""
        let description = """
            Do things on their page while you talk them through it, the way a tutor does: explaining at a board, and just as much checking their answers, correcting, marking or writing questions. One step at a time, so they follow along as it appears instead of waiting for it all and hearing about it after. Each step is a line you say (out loud in Voice mode, in your card in Chat) and, usually, one thing you do on the page while you say it: a heading, a key phrase, a formula or an example by hand, a part of a diagram with its labels, a mark, a picture. Memor plays the steps in order the moment each one comes in: your hand writes while you talk, paced to your line, and the next step starts when both are done. Say more than you write, like a teacher: a full, natural sentence out loud, a few key words on the page.

            Put the whole explanation in the lesson, and only there: not in your reply before it (that's said out loud first, so they'd hear it twice) and not again after it. Every heading, number, label, line and arrow goes in the step that talks about it, so it appears as you say it. Whatever you add after the lesson, or in other tool calls beside it, shows up after you've stopped talking, out of step with what you said. Never leave a diagram's details for later.

            A step's input is what its tool takes, plus these, for lessons:
            - Leave x and y null: the first thing goes in free space beside what they circled (or in view), and each next thing on the next line under the one before (under the whole of a diagram), like notes down a board. beside: true puts it beside the step before instead (a picture beside the notes: to their right, or their left in Persian). In Persian everything lines up from the right. Give x and y to put it somewhere else.
            - A diagram or graph grows over several steps. Its first draw step sets the box; each next draw step with same_drawing: true carries on in the same box and coordinates, drawing the part you're talking about together with its labels (draw's labels, at the drawing's own points). A graph, say: the axes with their names and the numbers along them; then the curve; then each line, level or phase that matters, with its value or name, as you explain it; then an arrow or a circle (drawn) on the key part. A picture of a structure or a process grows like a Ninja Nerd whiteboard: the outline of the whole first, then each part drawn and colored in as you name it, in the color it keeps on the whole board, and each step of a process with its circled number and colored arrow as you explain it.
            - mark with no area, text or line marks what the step before put on the page (underline the heading you just wrote, box a result).
            - turn_to moves the lesson the way a tutor turns from the book to the board and back. Input: to ("board" or "book") and title (the board page's title, or null). "board" opens a fresh page in your Board notebook on their screen, room to explain on, starting at its top (the same page if the lesson's been there already). "book" goes back to the page the lesson started on, by what they circled. The steps after it go on that page. Say where you're going in its line ("Let me show you on the board."; "Now look at what the book says.").
            - tool null: just say it.\(pictures)
            Returns what each step did and where.
            """
        let step: [String: Any] = [
            "type": "object",
            "properties": [
                "say": ["type": "string", "description": "What you say during this step, as you'd say it beside them, in the language you're talking in: as much as this step needs to really explain it (what happens, why, how it links up), usually two to five natural sentences."],
                "tool": ["type": ["string", "null"], "enum": (tools as [Any]) + [NSNull()], "description": "The tool for what you do on the page while you say it, or null to only say it."] as [String: Any],
                "input": ["type": ["object", "null"], "description": "That tool's input, as you'd give it to the tool, with the lesson extras (beside, same_drawing); for turn_to, its to and title. Null with no tool."] as [String: Any],
            ] as [String: Any],
            "required": ["say", "tool", "input"],
        ]
        return [
            "type": "function",
            "name": toolName,
            "description": description,
            "strict": false,
            "parameters": [
                "type": "object",
                "properties": [
                    "steps": ["type": "array", "items": step, "description": "The lesson, in order: as many steps as it takes, about 3 to 6 for a small idea and 8 to 20 for a diagram, a graph or a worked example."] as [String: Any],
                ] as [String: Any],
                "required": ["steps"],
            ] as [String: Any],
        ]
    }
}

/// Finds a lesson's steps in its input while it's still coming in: each
/// object in the input's top-level "steps" array, as soon as it's complete.
/// It reads only what's new each time.
struct PalStepScanner {
    private var processed = 0
    private var depth = 0
    private var inString = false
    private var escaped = false
    /// Reading a string at the top level of the input (a key, or a value).
    private var readingTopString = false
    private var topString: [UInt8] = []
    /// The last string at the top level, to spot the "steps" key.
    private var lastTopString = ""
    /// The depth inside the steps array, once it's open.
    private var stepsDepth: Int?
    private var isPastSteps = false
    private var stepStart: Int?

    /// Takes the whole input so far (it only grows), and returns the steps
    /// completed since last time: an empty object for one that couldn't be
    /// read, so they still count.
    mutating func feed(_ text: String) -> [[String: Any]] {
        let bytes = Array(text.utf8)
        guard bytes.count > processed else { return [] }
        var found: [[String: Any]] = []
        for index in processed..<bytes.count {
            let byte = bytes[index]
            if inString {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                    if readingTopString {
                        readingTopString = false
                        lastTopString = String(decoding: topString, as: UTF8.self)
                    }
                    continue
                }
                if readingTopString { topString.append(byte) }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""):
                inString = true
                if depth == 1 {
                    readingTopString = true
                    topString = []
                }
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                if byte == UInt8(ascii: "["), depth == 1, lastTopString == "steps", stepsDepth == nil, !isPastSteps {
                    stepsDepth = depth + 1
                }
                if byte == UInt8(ascii: "{"), let stepsDepth, depth == stepsDepth {
                    stepStart = index
                }
                depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                if byte == UInt8(ascii: "}"), let stepsDepth, depth == stepsDepth, let start = stepStart {
                    let object = (try? JSONSerialization.jsonObject(with: Data(bytes[start...index]))) as? [String: Any]
                    found.append(object ?? [:])
                    stepStart = nil
                }
                if byte == UInt8(ascii: "]"), let stepsDepth, depth == stepsDepth - 1 {
                    self.stepsDepth = nil
                    isPastSteps = true
                }
            default:
                break
            }
        }
        processed = bytes.count
        return found
    }
}
