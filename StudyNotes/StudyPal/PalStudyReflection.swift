import Foundation
import os
import PDFKit
import PencilKit
import SwiftData
import UIKit

/// The study pal looking back at how you studied on your own, the way a
/// tutor would after watching you work: which pages you spent time on and
/// came back to, what's on them, and what you wrote there. From that she
/// updates her topics (weak, learning, strong) and her notes on each
/// notebook and PDF, so she knows your studying even when you didn't talk
/// to her.
///
/// It runs in the background with the same quick model as her memory, at
/// most every 30 minutes and only after 10 minutes or more of study on
/// pages: when Memor goes to the background, comes back, and every 10
/// minutes while it's open. Each iPad looks back at its own study. Off
/// when remembering is off in Settings.
@MainActor
final class PalStudyReflection {
    static let shared = PalStudyReflection()

    /// Up to when this iPad's study has been looked back at.
    private static let doneUntilKey = "studyPal.reflectedUntil"
    private static let spacing: TimeInterval = 30 * 60
    private static let enoughStudy = 10 * 60
    /// The furthest back it looks, after a long time without.
    private static let longest: TimeInterval = 3 * 24 * 60 * 60
    private static let maxPages = 8
    private static let maxPictures = 3

    private var isRunning = false
    private var lastTry = Date.distantPast
    private var timer: Timer?
    /// Time iOS gives it to finish after Memor goes to the background.
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    private init() {}

    /// Call once, at launch, after `StudyClock` starts.
    func start() {
        guard timer == nil else { return }
        let center = NotificationCenter.default
        _ = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PalStudyReflection.shared.lookBackIfDue(inBackground: true) }
        }
        _ = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PalStudyReflection.shared.lookBackIfDue() }
        }
        let timer = Timer(timeInterval: 10 * 60, repeats: true) { _ in
            MainActor.assumeIsolated { PalStudyReflection.shared.lookBackIfDue() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Looks back at the study since last time, if it's time and there's
    /// enough of it.
    func lookBackIfDue(inBackground: Bool = false, now: Date = .now) {
        guard PalMemoryStore.isOn, !isRunning, let mind = PalMind.current, mind.hasKey,
              now.timeIntervalSince(lastTry) >= Self.spacing,
              let context = PalLibrary.container?.mainContext else { return }
        let saved = UserDefaults.standard.object(forKey: Self.doneUntilKey) as? Date
        let from = max(saved ?? now.addingTimeInterval(-12 * 60 * 60), now.addingTimeInterval(-Self.longest))
        let trail = PalStudyTrail.load(from: from, to: now, device: StudyClock.shared.device, context: context)
        guard trail.seconds >= Self.enoughStudy else { return }

        lastTry = now
        isRunning = true
        if inBackground {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Study pal looks back") {
                // Out of time: it tries again next time.
                MainActor.assumeIsolated { PalStudyReflection.shared.endBackgroundTask() }
            }
        }
        Task {
            defer {
                isRunning = false
                endBackgroundTask()
            }
            if await lookBack(at: trail, mind: mind, context: context) {
                UserDefaults.standard.set(now, forKey: Self.doneUntilKey)
            }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: Looking back

    private enum Part {
        case text(String)
        case image(Data)
    }

    private func lookBack(at trail: PalStudyTrail, mind: PalMind, context: ModelContext) async -> Bool {
        let revision = PalMemoryStore.shared.deletionRevision
        let started = ContinuousClock.now
        let titles = StudyHistory.currentTitles(context: context)
        // The notebooks and PDFs ("i1") and her notes on them ("m1"), by
        // short keys the model points at.
        var keys = PalMemoryKeys()
        var parts: [Part] = []
        var overview: [String] = []
        var noteNumber = 0
        for (index, item) in trail.items.enumerated() where item.seconds >= 60 {
            guard let id = item.item.id else { continue }
            let key = "i\(index + 1)"
            let title = titles[id] ?? item.item.title
            keys.items[key] = (id, title)
            let notes = (PalMemoryStore.shared.item(id)?.notes ?? []).map { note -> String in
                noteNumber += 1
                keys.itemNotes["m\(noteNumber)"] = (id, note.id)
                return "    [m\(noteNumber)] \(note.text)"
            }
            overview.append("[\(key)] \(item.item.kind == .pdf ? "PDF" : "Notebook") “\(title)”: \(PalStudyTrail.duration(item.seconds))" + (notes.isEmpty ? "" : "\n  What she remembers about it:\n" + notes.joined(separator: "\n")))
        }
        guard !keys.items.isEmpty else { return true }

        let store = PalMemoryStore.shared
        let ids = Set(keys.items.values.map(\.id))
        let topics = store.topics.sorted { a, b in
            let (x, y) = (a.items.contains(where: ids.contains), b.items.contains(where: ids.contains))
            return x != y ? x : a.updated > b.updated
        }.prefix(16)

        parts.append(.text("""
            Today is \(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day().year())). They studied on their own from \(trail.start.formatted(.dateTime.weekday(.wide).hour().minute())) to \(trail.end.formatted(.dateTime.weekday(.wide).hour().minute())).

            The notebooks and PDFs they used:
            \(overview.joined(separator: "\n"))

            Page by page (time on each page, and visits: separate times they came to it):
            \(trail.describe(titles: titles, pagesEach: 12))

            Topics she's keeping track of:
            \(topics.isEmpty ? "(none yet)" : store.describe(Array(topics), withEvidence: false))

            The pages they spent the most time on or came back to, with what's on them:
            """))
        parts += await pages(of: trail, keys: keys, context: context)

        guard PalMemoryStore.isOn, store.deletionRevision == revision else { return false }
        let reply: String
        do {
            reply = try await ask(parts, mind: mind)
        } catch {
            PalMemoryWriter.log.error("Couldn't look back at study: \(error.localizedDescription, privacy: .public)")
            return false
        }
        guard PalMemoryStore.isOn, store.deletionRevision == revision else { return false }
        guard var update = PalMemoryUpdate(reply: reply) else {
            PalMemoryWriter.log.error("The look-back reply wasn't JSON.")
            return false
        }
        // Only topics and notes on these notebooks and PDFs: nobody talked.
        update.added = []
        update.updated = []
        update.removed = []
        update.summary = ""
        update.followUp = ""
        update.newName = ""
        store.apply(update, keys: keys, talkID: UUID(), at: .now)
        let elapsed = ContinuousClock.now - started
        PalMemoryWriter.log.notice("Looked back at \(trail.seconds / 60, privacy: .public) min of study in \(elapsed.components.seconds, privacy: .public)s: \(update.topics.count, privacy: .public) topic changes, \(update.addedItemNotes.count + update.updatedItemNotes.count + update.removedItemNotes.count, privacy: .public) note changes")
        return true
    }

    /// The pages that matter most: the most time, and the most returns.
    private func pages(of trail: PalStudyTrail, keys: PalMemoryKeys, context: ModelContext) async -> [Part] {
        var chosen: [(key: String, kind: StudyItem.Kind, id: UUID, page: PalStudyTrail.Page)] = []
        for (key, item) in keys.items {
            guard let found = trail.items.first(where: { $0.item.id == item.id }) else { continue }
            for page in found.pages where page.seconds >= 90 || page.visits >= 2 {
                chosen.append((key, found.item.kind, item.id, page))
            }
        }
        chosen.sort { $0.page.seconds + 120 * ($0.page.visits - 1) > $1.page.seconds + 120 * ($1.page.visits - 1) }

        var parts: [Part] = []
        var pictures = 0
        for entry in chosen.prefix(Self.maxPages) {
            let head = "[\(entry.key)] page \(entry.page.number): \(PalStudyTrail.duration(entry.page.seconds)), \(entry.page.visits) visit\(entry.page.visits == 1 ? "" : "s")."
            switch entry.kind {
            case .pdf:
                parts.append(.text(head + "\n" + (await pdfPage(entry.id, number: entry.page.number, context: context))))
            case .notebook:
                let page = notebookPage(entry.id, number: entry.page.number, context: context)
                parts.append(.text(head + "\n" + page.text))
                if let image = page.image, pictures < Self.maxPictures {
                    parts.append(.image(image))
                    pictures += 1
                }
            case .pal:
                continue
            }
        }
        return parts
    }

    /// A PDF page's text, with what they highlighted, typed and wrote on it.
    private func pdfPage(_ id: UUID, number: Int, context: ModelContext) async -> String {
        guard let pdf = (try? context.fetch(FetchDescriptor<PDFItem>(predicate: #Predicate { $0.id == id })))?.first else {
            return "(The PDF was deleted.)"
        }
        let index = number - 1
        let fileName = pdf.fileName
        let text = await Task.detached(priority: .utility) { () -> String in
            guard let url = PDFFiles.localURL(id: id, fileName: fileName), let document = PDFDocument(url: url),
                  !document.isLocked, let page = document.page(at: index) else { return "" }
            return String((page.string ?? "").prefix(2_500))
        }.value
        var lines = [text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(No text on this page: it may be a scan or a picture.)" : "Text on the page:\n" + text]
        let highlights = (pdf.highlights ?? []).filter { $0.pageIndex == index && !$0.text.isEmpty }
        if !highlights.isEmpty {
            lines.append("They highlighted: " + highlights.map { "“\($0.text.prefix(200))”" }.joined(separator: "; "))
        }
        let typed = (pdf.textBoxes ?? []).filter { $0.pageIndex == index && !$0.isDeleted && !$0.plainText.isEmpty }
        if !typed.isEmpty {
            lines.append("Their typed notes on it: " + typed.map { "“\($0.plainText.prefix(300))”" }.joined(separator: "; "))
        }
        if let ink = (pdf.pageInk ?? []).first(where: { $0.pageIndex == index })?.drawingData,
           let drawing = try? PKDrawing(data: ink), !drawing.strokes.isEmpty {
            lines.append("They wrote on it with the Pencil (\(drawing.strokes.count) strokes).")
        }
        return lines.joined(separator: "\n")
    }

    /// A notebook page's title and typed notes, and a picture of its ink.
    private func notebookPage(_ id: UUID, number: Int, context: ModelContext) -> (text: String, image: Data?) {
        guard let notebook = (try? context.fetch(FetchDescriptor<Notebook>(predicate: #Predicate { $0.id == id })))?.first else {
            return ("(The notebook was deleted.)", nil)
        }
        let pages = notebook.sortedPages
        guard pages.indices.contains(number - 1) else { return ("(That page was deleted or moved.)", nil) }
        let page = pages[number - 1]
        var lines = ["Page “\(page.displayTitle(number: number))”."]
        let typed = (page.textBoxes ?? []).filter { !$0.isDeleted && !$0.plainText.isEmpty }
        if !typed.isEmpty {
            lines.append("Typed notes: " + typed.map { "“\($0.plainText.prefix(400))”" }.joined(separator: "; "))
        }
        var image: Data?
        if let data = page.drawingData, let drawing = try? PKDrawing(data: data), !drawing.strokes.isEmpty {
            image = PalRender.notebook(area: drawing.bounds.insetBy(dx: -24, dy: -24), drawing: drawing, textBoxes: [], images: [])?.image
            lines.append(image == nil ? "They wrote on it by hand." : "Their handwriting on it is in the picture below.")
        }
        if typed.isEmpty, image == nil { lines.append("(Nothing written on it yet.)") }
        return (lines.joined(separator: "\n"), image)
    }

    // MARK: The model

    private func ask(_ parts: [Part], mind: PalMind) async throws -> String {
        switch mind {
        case .claude:
            let content: [[String: Any]] = parts.map { part in
                switch part {
                case .text(let text): ["type": "text", "text": text]
                case .image(let jpeg): ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]]
                }
            }
            var reply = ""
            try await ClaudeClient.stream(body: [
                "model": ClaudeClient.choresModel,
                "max_tokens": 6_000,
                "output_config": ["effort": "low"],
                "system": Self.prompt,
                "messages": [["role": "user", "content": content]],
            ], for: .memory) { event in
                guard event["type"] as? String == "content_block_delta",
                      let delta = event["delta"] as? [String: Any],
                      delta["type"] as? String == "text_delta",
                      let text = delta["text"] as? String else { return }
                reply += text
            }
            return reply
        case .openAI:
            let content: [[String: Any]] = parts.map { part in
                switch part {
                case .text(let text): ["type": "input_text", "text": text]
                case .image(let jpeg): ["type": "input_image", "image_url": "data:image/jpeg;base64," + jpeg.base64EncodedString(), "detail": "auto"]
                }
            }
            return try await OpenAIClient.respond(body: [
                "model": OpenAIClient.choresModel,
                "instructions": Self.prompt,
                "input": [["role": "user", "content": content]],
                "reasoning": ["effort": "low"],
                "max_output_tokens": 6_000,
                "store": false,
            ], for: .memory)
        }
    }

    private static let prompt = """
        You keep track of what a student is learning, for their study pal: a small creature in the Memor notes app who studies with them. Nobody talked: they studied on their own, and you look back at it the way a good tutor would after watching them work. You get each notebook and PDF they used with what she remembers about it, the time on each page and how often they came back to it, the pages that mattered most (their text, what they highlighted, typed or wrote by hand), and the topics she already keeps. They could be studying anything, at any level, in any language.

        Her memory is read at the start of every talk, so it has to stay small and current. Most of the time the right answer changes little or nothing.

        Reply with JSON only, no other text:
        {"topics": [{"name": "...", "subject": "...", "level": "learning", "evidence": "...", "item": "i1"}], "add_item_notes": [{"item": "i1", "text": "..."}], "update_item_notes": [{"id": "m1", "text": "..."}], "remove_item_notes": ["m2"]}

        - "topics": what their own work on those pages shows about their understanding. A topic is one teachable idea or skill, named the way their material names it, in its language, with its subject. Use a topic's exact name from her list to change it. "level": "learning" for something they're working through; "weak" only when their work shows struggle (wrong or crossed-out working, a question left unanswered, the same page again and again with no progress); "strong" only when their own work shows it (correct worked answers); "forget" to drop one that was wrong. Time and returns are hints, not proof: a page they kept going back to may be hard, or just important. Never call something weak or strong from one short visit. "evidence": one short sentence on what their work shows ("Wrote sucrose as two glucoses."), not minutes, visits or strokes. "item": the key of the notebook or PDF.
        - Only topics their work really says something about: a handful at most, not every heading on a page. Don't add a topic that's already there under another name.
        - Notes on each notebook or PDF: at most three, kept current: where they are in it, and what's still open or shaky. Rewrite her notes (update_item_notes by id) when they've moved on, and remove ones that are outdated or repeat another, instead of adding a new note about the same thing. Add one only for something new and lasting. One short sentence each, in the third person. Never what was on the page (it's there), never time, visits or strokes.
        - If nothing is worth changing, reply with empty lists.
        """
}
