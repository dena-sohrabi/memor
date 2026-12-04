import Foundation
import SwiftData

/// What the study pal uses to learn each student over time, whatever they
/// study: how they studied, page by page (`PalStudyTrail`), and the
/// topics she keeps, each weak, learning or strong, with why.
///
/// Nothing here knows a subject or an exam. Memor gives her the facts and
/// a place to keep what she makes of them; her judgment does the rest.
@MainActor
enum PalLearningTools {
    static func definitions() -> [[String: Any]] {
        let text: (String) -> [String: Any] = { ["type": "string", "description": $0] }
        let item: [String: Any] = ["type": ["string", "null"], "description": "A notebook or PDF: its item_id, or an open page's name (N1, P1). Null for all of them."]
        return [
            PalTools.function("study_history",
                              "See how they studied, from what Memor records as they work (even when they don't talk to you): time on each notebook and PDF, the pages they spent most time on and came back to, the pages they were on, day by day, plus your talks then and the topics that changed. Use it when they ask about their day or week, before you quiz them, make questions or plan for them, and whenever knowing what they actually studied would help.",
                              ["days": ["type": "integer", "description": "How many days back: 1 for today, 7 for the last week, up to 60."],
                               "item": item]),
            PalTools.function("get_topics",
                              "List the topics you keep track of for them: each weak, learning or strong, where it comes up, and why you think so.",
                              ["item": item,
                               "level": ["type": "string", "enum": ["all", "weak", "learning", "strong"], "description": "Only topics at this level, or all."]]),
            PalTools.function("update_topics",
                              "Add topics, change how they're going, or forget them, when you see a real sign: they got something wrong or right, asked about the same thing again, explained it well, or kept going back to the same pages. Name a topic the way their material does, in its language, and give one short sentence of evidence. Changing a topic's level needs its exact name from get_topics.",
                              ["changes": [
                                "type": "array",
                                "items": [
                                    "type": "object",
                                    "properties": [
                                        "name": text("The topic: one idea or skill, like “Meiosis” or “Integration by parts”."),
                                        "subject": text("Its subject, like “Biology”, or empty."),
                                        "level": ["type": "string", "enum": ["weak", "learning", "strong", "keep", "forget"], "description": "How it's going now. keep leaves the level and adds the evidence; forget drops the topic."],
                                        "evidence": text("What you saw, in one short sentence."),
                                        "item": item,
                                    ] as [String: Any],
                                    "required": ["name", "subject", "level", "evidence", "item"],
                                    "additionalProperties": false,
                                ] as [String: Any],
                              ] as [String: Any]]),
        ]
    }

    /// Runs one of these tools. Nil when `name` isn't one.
    static func run(name: String, input: [String: Any]) -> PalTools.Outcome? {
        switch name {
        case "study_history": studyHistory(input)
        case "get_topics": getTopics(input)
        case "update_topics": updateTopics(input)
        default: nil
        }
    }

    static func status(for name: String) -> PalActivity? {
        switch name {
        case "study_history": PalActivity(text: "Looking back at your studying…", symbol: "chart.bar.doc.horizontal")
        case "get_topics": PalActivity(text: "Checking your topics…", symbol: "list.bullet.clipboard")
        case "update_topics": PalActivity(text: "Noting how it's going…", symbol: "checklist")
        default: nil
        }
    }

    // MARK: Study history

    private static func studyHistory(_ input: [String: Any]) -> PalTools.Outcome {
        guard let context = PalLibrary.container?.mainContext else { return .text("The library isn't ready.", isError: true) }
        let days = min(max((input["days"] as? NSNumber)?.intValue ?? 1, 1), 60)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let start = calendar.date(byAdding: .day, value: -(days - 1), to: today) ?? today
        var only: (id: UUID, title: String)?
        if let value = input["item"] as? String, !value.isEmpty {
            guard let found = item(value) else { return .text("No notebook or PDF has that id or open page name.", isError: true) }
            only = found
        }

        var trail = PalStudyTrail.load(from: start, context: context)
        if let only { trail.items = trail.items.filter { $0.item.id == only.id } }
        let titles = StudyHistory.currentTitles(context: context)
        let span = days == 1 ? "Today" : "The last \(days) days (from \(start.formatted(.dateTime.weekday(.wide).month(.wide).day())))"
        var parts = ["\(span), \(only.map { "in “\($0.title)”" } ?? "in all their notebooks and PDFs"): \(PalStudyTrail.duration(trail.seconds)) on pages."]
        parts.append(trail.describe(titles: titles))

        guard PalMemoryStore.isOn else { return .text(parts.joined(separator: "\n\n")) }
        let store = PalMemoryStore.shared
        let talks = store.memory.talks.filter { talk in
            talk.date >= start && (only.map { talk.items.contains($0.id) } ?? true)
        }
        if !talks.isEmpty {
            parts.append("Your talks then:\n" + talks.map { talk in
                "- \(talk.date.formatted(.dateTime.weekday(.abbreviated).hour().minute())): \(talk.summary)" + (talk.followUp.isEmpty ? "" : " To pick up: \(talk.followUp)")
            }.joined(separator: "\n"))
        }
        let topics = store.topics.filter { topic in
            topic.updated >= start && (only.map { topic.items.contains($0.id) } ?? true)
        }
        if !topics.isEmpty {
            parts.append("Topics that changed then:\n" + store.describe(topics))
        }
        return .text(parts.joined(separator: "\n\n"))
    }

    // MARK: Topics

    private static func getTopics(_ input: [String: Any]) -> PalTools.Outcome {
        guard PalMemoryStore.isOn else { return .text("They turned remembering off in Settings, so you don't keep topics.", isError: true) }
        let store = PalMemoryStore.shared
        var topics = store.topics
        if let value = input["item"] as? String, !value.isEmpty {
            guard let found = item(value) else { return .text("No notebook or PDF has that id or open page name.", isError: true) }
            topics = topics.filter { $0.items.contains(found.id) }
        }
        if let level = (input["level"] as? String).flatMap(PalMemory.Topic.Level.init(rawValue:)) {
            topics = topics.filter { $0.level == level }
        }
        guard !topics.isEmpty else { return .text("No topics like that yet.") }
        return .text(store.describe(topics))
    }

    private static func updateTopics(_ input: [String: Any]) -> PalTools.Outcome {
        guard PalMemoryStore.isOn else { return .text("They turned remembering off in Settings, so you can't keep topics.", isError: true) }
        let changes = (input["changes"] as? [[String: Any]] ?? []).compactMap { json -> PalTopicChange? in
            var json = json
            if json["level"] as? String == "keep" { json["level"] = nil }
            return PalTopicChange(json: json, items: item)
        }
        guard !changes.isEmpty else { return .text("Give at least one topic with a name.", isError: true) }
        let done = PalMemoryStore.shared.applyTopics(changes)
        return .text(done.isEmpty ? "Nothing changed." : done.joined(separator: "\n"))
    }

    // MARK: Notebooks and PDFs

    /// A notebook or PDF from its id or an open page's name.
    static func item(_ value: String) -> (id: UUID, title: String)? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let page = PalWorkspace.shared.page(shortID: value) { return (page.palItemID, page.palItemTitle) }
        guard let id = UUID(uuidString: value) else { return nil }
        if let page = PalWorkspace.shared.openPages.first(where: { $0.palItemID == id }) { return (id, page.palItemTitle) }
        guard let context = PalLibrary.container?.mainContext else { return nil }
        if let notebook = (try? context.fetch(FetchDescriptor<Notebook>(predicate: #Predicate { $0.id == id })))?.first {
            return (id, notebook.title)
        }
        if let pdf = (try? context.fetch(FetchDescriptor<PDFItem>(predicate: #Predicate { $0.id == id })))?.first {
            return (id, pdf.title)
        }
        return nil
    }
}
