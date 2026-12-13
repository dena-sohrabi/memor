import Foundation
import os

/// What the study pal remembers between talks, in three layers, so she
/// knows what she needs and nothing that would get in the way:
/// - About you, and how to be with you: your name, what you study, your
///   exams, what helps you. Small, and part of every talk.
/// - Each notebook and PDF: what you're working on in it, what was hard,
///   what's left. Part of a talk only while that notebook or PDF is open.
/// - Your past talks: a line or two each. Never part of a talk on their
///   own; she looks them up (`recall`) when something calls for it.
/// - Topics: what you study, each weak, learning or strong, with why she
///   thinks so. She learns them from your talks, from how you study on
///   your own (`PalStudyReflection`), and from what she sees; the ones in
///   an open notebook or PDF are part of a talk.
///
/// Kept on the iPad and in your iCloud key-value storage, so it's the same
/// on all your iPads and comes back after a reinstall. Settings → Memory
/// shows all of it, and can forget any of it or turn remembering off.
struct PalMemory: Codable, Equatable {
    struct Note: Codable, Equatable, Identifiable {
        enum Kind: String, Codable {
            /// Something about you.
            case about
            /// How to be with you.
            case style
        }

        var id = UUID()
        var kind: Kind
        var text: String
        var date: Date
    }

    /// One talk, summed up.
    struct Talk: Codable, Equatable, Identifiable {
        var id: UUID
        var date: Date
        var summary: String
        /// Something to ask about or pick up next time.
        var followUp: String
        /// The notebooks and PDFs it was about.
        var items: [UUID] = []

        init(id: UUID, date: Date, summary: String, followUp: String, items: [UUID]) {
            self.id = id
            self.date = date
            self.summary = summary
            self.followUp = followUp
            self.items = items
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            date = try container.decode(Date.self, forKey: .date)
            summary = try container.decode(String.self, forKey: .summary)
            followUp = try container.decodeIfPresent(String.self, forKey: .followUp) ?? ""
            items = try container.decodeIfPresent([UUID].self, forKey: .items) ?? []
        }
    }

    /// What she knows about one notebook or PDF.
    struct Item: Codable, Equatable {
        struct Note: Codable, Equatable, Identifiable {
            var id = UUID()
            var text: String
            var date: Date
        }

        var title: String
        var notes: [Note] = []
        var lastStudied: Date?
    }

    /// A topic they study, and how it's going for them. Nothing in Memor
    /// knows any subject: she names topics herself, in their words.
    struct Topic: Codable, Equatable, Identifiable {
        enum Level: String, Codable, CaseIterable {
            /// They struggle with it: wrong answers, the same question
            /// again, long stays and returns to its pages.
            case weak
            /// Working on it, or not clear yet which way it's going.
            case learning
            /// They've shown they know it.
            case strong

            var title: String {
                switch self {
                case .weak: "Weak"
                case .learning: "Learning"
                case .strong: "Strong"
                }
            }
        }

        struct Evidence: Codable, Equatable {
            var text: String
            var date: Date
        }

        var id = UUID()
        /// Short, in their language: "Meiosis", "Integration by parts".
        var name: String
        /// "Biology", "Calculus", or empty.
        var subject: String
        var level: Level
        /// Why she thinks so, oldest first.
        var evidence: [Evidence] = []
        /// The notebooks and PDFs it comes up in.
        var items: [UUID] = []
        var firstSeen: Date
        var updated: Date
    }

    var notes: [Note] = []
    var talks: [Talk] = []
    /// By the notebook's or PDF's id.
    var items: [UUID: Item] = [:]
    var topics: [Topic] = []

    static let maxNotes = 60
    static let maxTalks = 200
    /// Where they are in it and what's still open or shaky: a few notes,
    /// kept current, not a diary.
    static let maxItemNotes = 4
    static let maxTopics = 150
    static let maxEvidence = 3

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        notes = try container.decodeIfPresent([Note].self, forKey: .notes) ?? []
        talks = try container.decodeIfPresent([Talk].self, forKey: .talks) ?? []
        items = try container.decodeIfPresent([UUID: Item].self, forKey: .items) ?? [:]
        topics = try container.decodeIfPresent([Topic].self, forKey: .topics) ?? []
    }

    /// Keeps it within its limits, the newest kept: memory saved when the
    /// limits were bigger is trimmed. True if anything changed.
    mutating func trim() -> Bool {
        var changed = false
        for (id, item) in items where item.notes.count > Self.maxItemNotes {
            items[id]?.notes.removeFirst(item.notes.count - Self.maxItemNotes)
            changed = true
        }
        for index in topics.indices where topics[index].evidence.count > Self.maxEvidence {
            topics[index].evidence.removeFirst(topics[index].evidence.count - Self.maxEvidence)
            changed = true
        }
        return changed
    }
}

/// A change to a topic, from a tool call, a talk or a look back at quiet
/// study.
struct PalTopicChange {
    var name: String
    var subject: String
    /// Nil keeps the level (a new topic starts as learning).
    var level: PalMemory.Topic.Level?
    /// Forget the topic instead.
    var forget = false
    /// Why, in one short sentence.
    var evidence: String
    var item: (id: UUID, title: String)?

    /// Reads one from a model's JSON. `items` turns item keys ("i1") or
    /// ids into notebooks and PDFs.
    init?(json: [String: Any], items: (String) -> (id: UUID, title: String)?) {
        func clean(_ value: Any?, _ limit: Int) -> String {
            String((value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
        }
        name = clean(json["name"], 80)
        guard !name.isEmpty else { return nil }
        subject = clean(json["subject"], 60)
        let level = clean(json["level"], 20).lowercased()
        forget = level == "forget"
        self.level = PalMemory.Topic.Level(rawValue: level)
        evidence = clean(json["evidence"] ?? json["why"], 300)
        let item = clean(json["item"], 60)
        self.item = item.isEmpty ? nil : items(item)
    }

    init(name: String, subject: String, level: PalMemory.Topic.Level?, forget: Bool = false, evidence: String, item: (id: UUID, title: String)?) {
        self.name = name
        self.subject = subject
        self.level = level
        self.forget = forget
        self.evidence = evidence
        self.item = item
    }
}

/// One line of a talk, for writing down what to remember.
struct PalLine: Equatable {
    let isStudent: Bool
    let text: String
}

/// The study pal's memory, saved in a file in the app's own storage and in
/// iCloud key-value storage. The newest save, from any iPad, wins.
@MainActor
@Observable
final class PalMemoryStore {
    static let shared = PalMemoryStore()

    /// The setting for remembering talks; on unless turned off.
    nonisolated static let isOnKey = "studyPal.remembers"

    /// Her memory's key in iCloud key-value storage.
    nonisolated static let cloudKey = "studyPal.memory"

    nonisolated static var isOn: Bool {
        UserDefaults.standard.object(forKey: isOnKey) as? Bool ?? true
    }

    private(set) var memory: PalMemory
    // In-flight writes may not put back memories the user just deleted.
    private(set) var deletionRevision = 0

    private init() {
        let fromCloud = NSUbiquitousKeyValueStore.default.data(forKey: Self.cloudKey).flatMap(Self.decode)
        memory = fromCloud ?? Self.loadFile() ?? PalMemory()
        let trimmed = memory.trim()
        // Memory from before iCloud goes up the first time.
        if trimmed || (fromCloud == nil && memory != PalMemory()) { save() }

        // Saved on another iPad, or iCloud's first download on this one.
        _ = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: NSUbiquitousKeyValueStore.default,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncWithCloud() }
        }
    }

    var aboutNotes: [PalMemory.Note] { memory.notes.filter { $0.kind == .about } }
    var styleNotes: [PalMemory.Note] { memory.notes.filter { $0.kind == .style } }
    /// Newest first.
    var recentTalks: [PalMemory.Talk] { memory.talks.reversed() }
    var isEmpty: Bool {
        memory.notes.isEmpty && memory.talks.isEmpty && memory.topics.isEmpty && !memory.items.values.contains { !$0.notes.isEmpty }
    }

    /// Weak first, then learning, then strong; the latest first in each.
    var topics: [PalMemory.Topic] {
        memory.topics.sorted { a, b in
            let order: [PalMemory.Topic.Level] = [.weak, .learning, .strong]
            let (x, y) = (order.firstIndex(of: a.level) ?? 0, order.firstIndex(of: b.level) ?? 0)
            return x != y ? x < y : a.updated > b.updated
        }
    }

    /// The topics that come up in a notebook or PDF.
    func topics(in itemID: UUID) -> [PalMemory.Topic] {
        topics.filter { $0.items.contains(itemID) }
    }

    func deleteTopic(_ id: PalMemory.Topic.ID) {
        deletionRevision &+= 1
        memory.topics.removeAll { $0.id == id }
        save()
    }

    /// Adds topics, or changes them: one with the same name (and subject,
    /// when both have one) is the same topic. Returns a line on each.
    @discardableResult
    func applyTopics(_ changes: [PalTopicChange], at date: Date = .now, persist: Bool = true) -> [String] {
        guard PalMemoryStore.isOn else { return [] }
        var done: [String] = []
        for change in changes {
            let index = memory.topics.firstIndex { Self.isSame($0, change) }
            if change.forget {
                if let index {
                    memory.topics.remove(at: index)
                    done.append("Forgot “\(change.name)”.")
                }
                continue
            }
            var topic = index.map { memory.topics[$0] }
                ?? PalMemory.Topic(name: change.name, subject: change.subject, level: change.level ?? .learning, firstSeen: date, updated: date)
            let before = index == nil ? nil : topic.level
            if let level = change.level { topic.level = level }
            if topic.subject.isEmpty { topic.subject = change.subject }
            if !change.evidence.isEmpty, topic.evidence.last?.text != change.evidence {
                topic.evidence.append(PalMemory.Topic.Evidence(text: change.evidence, date: date))
                if topic.evidence.count > PalMemory.maxEvidence {
                    topic.evidence.removeFirst(topic.evidence.count - PalMemory.maxEvidence)
                }
            }
            if let item = change.item {
                if !topic.items.contains(item.id) { topic.items.append(item.id) }
                var known = memory.items[item.id] ?? PalMemory.Item(title: item.title)
                known.title = item.title
                memory.items[item.id] = known
            }
            topic.updated = date
            if let index { memory.topics[index] = topic } else { memory.topics.append(topic) }
            switch before {
            case nil: done.append("Added “\(topic.name)” as \(topic.level.rawValue).")
            case topic.level: done.append("Updated “\(topic.name)” (still \(topic.level.rawValue)).")
            case let old?: done.append("Moved “\(topic.name)” from \(old.rawValue) to \(topic.level.rawValue).")
            }
        }
        if memory.topics.count > PalMemory.maxTopics {
            // The ones longest untouched go first.
            memory.topics.sort { $0.updated < $1.updated }
            memory.topics.removeFirst(memory.topics.count - PalMemory.maxTopics)
        }
        if persist, !done.isEmpty { save() }
        return done
    }

    private static func isSame(_ topic: PalMemory.Topic, _ change: PalTopicChange) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        guard topic.name.compare(change.name, options: options) == .orderedSame else { return false }
        return topic.subject.isEmpty || change.subject.isEmpty || topic.subject.compare(change.subject, options: options) == .orderedSame
    }

    /// Topics as lines for her: level, name, subject, where, and why.
    func describe(_ topics: [PalMemory.Topic], withEvidence: Bool = true) -> String {
        topics.map { topic in
            var line = "- [\(topic.level.rawValue)] \(topic.name)"
            if !topic.subject.isEmpty { line += " (\(topic.subject))" }
            let titles = topic.items.compactMap { memory.items[$0]?.title }
            if !titles.isEmpty { line += ", in " + titles.map { "“\($0)”" }.joined(separator: ", ") }
            if withEvidence, !topic.evidence.isEmpty {
                line += ". Why: " + topic.evidence.suffix(3).map {
                    "\($0.date.formatted(.dateTime.month(.abbreviated).day())): \($0.text)"
                }.joined(separator: " ")
            }
            return line
        }.joined(separator: "\n")
    }

    /// Notebooks and PDFs she has notes about, most recently studied first.
    var itemsWithNotes: [(id: UUID, item: PalMemory.Item)] {
        memory.items.filter { !$0.value.notes.isEmpty }
            .map { (id: $0.key, item: $0.value) }
            .sorted { ($0.item.lastStudied ?? .distantPast) > ($1.item.lastStudied ?? .distantPast) }
    }

    func item(_ id: UUID) -> PalMemory.Item? { memory.items[id] }

    func deleteNote(_ id: PalMemory.Note.ID) {
        deletionRevision &+= 1
        memory.notes.removeAll { $0.id == id }
        save()
    }

    func deleteTalk(_ id: PalMemory.Talk.ID) {
        deletionRevision &+= 1
        memory.talks.removeAll { $0.id == id }
        save()
    }

    func deleteItemNote(_ noteID: PalMemory.Item.Note.ID, from itemID: UUID) {
        deletionRevision &+= 1
        memory.items[itemID]?.notes.removeAll { $0.id == noteID }
        save()
    }

    func forgetEverything() {
        deletionRevision &+= 1
        memory = PalMemory()
        save()
    }

    /// Something she was asked to remember, or decided to, in the middle
    /// of a talk. About an item when `itemID` is set.
    func remember(_ text: String, kind: PalMemory.Note.Kind, itemID: UUID?, itemTitle: String?, at date: Date = .now) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard PalMemoryStore.isOn, !text.isEmpty else { return }
        if let itemID {
            addItemNote(text, to: itemID, title: itemTitle, at: date)
        } else if !memory.notes.contains(where: { $0.text.caseInsensitiveCompare(text) == .orderedSame }) {
            memory.notes.append(PalMemory.Note(kind: kind, text: text, date: date))
            trimNotes()
        }
        save()
    }

    /// Notes the student studied an item now, so it sorts first.
    func studied(_ itemID: UUID, title: String, at date: Date = .now) {
        guard PalMemoryStore.isOn else { return }
        var item = memory.items[itemID] ?? PalMemory.Item(title: title)
        if item.title == title, let last = item.lastStudied, date.timeIntervalSince(last) < 60 { return }
        item.title = title
        item.lastStudied = date
        memory.items[itemID] = item
        save()
    }

    /// Talks and notes that match what she's looking for, best first.
    func recall(_ query: String, limit: Int = 6) -> [String] {
        guard Self.isOn else { return [] }
        let words = PalMemorySearch.terms(query)
        func score(_ text: String) -> Int {
            PalMemorySearch.score(text, words: words)
        }
        var found: [(score: Int, date: Date, text: String)] = []
        for note in memory.notes where !words.isEmpty {
            let points = score(note.text)
            if points > 0 { found.append((points, note.date, "Student (\(note.kind.rawValue)): \(note.text)")) }
        }
        for talk in memory.talks {
            let titles = talk.items.compactMap { memory.items[$0]?.title }.joined(separator: ", ")
            let text = talk.summary + (talk.followUp.isEmpty ? "" : " To pick up: \(talk.followUp)") + (titles.isEmpty ? "" : " (in \(titles))")
            let points = words.isEmpty ? 1 : score(text)
            if points > 0 { found.append((points, talk.date, "Talk on \(talk.date.formatted(date: .abbreviated, time: .shortened)): \(text)")) }
        }
        for (_, item) in memory.items {
            for note in item.notes {
                let text = "About “\(item.title)”: \(note.text)"
                let points = words.isEmpty ? 0 : score(text)
                if points > 0 { found.append((points, note.date, text)) }
            }
        }
        return found.sorted { ($0.score, $0.date) > ($1.score, $1.date) }.prefix(limit).map(\.text)
    }

    /// Adds what she learned from a talk. A talk that's already remembered
    /// (one that went on) gets its summary replaced.
    func apply(_ update: PalMemoryUpdate, keys: PalMemoryKeys, talkID: UUID, at date: Date) {
        guard Self.isOn else { return }
        let original = memory
        let removed = Set(update.removed.compactMap { keys.notes[$0] })
        memory.notes.removeAll { removed.contains($0.id) }
        for change in update.updated {
            guard let id = keys.notes[change.key], let index = memory.notes.firstIndex(where: { $0.id == id }) else { continue }
            memory.notes[index].text = change.text
            memory.notes[index].date = date
        }
        for note in update.added where !memory.notes.contains(where: { $0.text.caseInsensitiveCompare(note.text) == .orderedSame }) {
            memory.notes.append(PalMemory.Note(kind: note.kind, text: note.text, date: date))
        }
        trimNotes()

        for key in update.removedItemNotes {
            guard let found = keys.itemNotes[key] else { continue }
            memory.items[found.0]?.notes.removeAll { $0.id == found.1 }
        }
        for change in update.updatedItemNotes {
            guard let found = keys.itemNotes[change.key],
                  let index = memory.items[found.0]?.notes.firstIndex(where: { $0.id == found.1 }) else { continue }
            memory.items[found.0]?.notes[index].text = change.text
            memory.items[found.0]?.notes[index].date = date
        }
        for note in update.addedItemNotes {
            guard let item = keys.items[note.item] else { continue }
            addItemNote(note.text, to: item.id, title: item.title, at: date)
        }

        applyTopics(update.topics.compactMap { PalTopicChange(json: $0, items: { keys.items[$0] }) }, at: date, persist: false)

        if !update.summary.isEmpty {
            let talk = PalMemory.Talk(id: talkID, date: date, summary: update.summary, followUp: update.followUp, items: keys.items.values.map { $0.id })
            memory.talks.removeAll { $0.id == talkID }
            memory.talks.append(talk)
            if memory.talks.count > PalMemory.maxTalks {
                memory.talks.removeFirst(memory.talks.count - PalMemory.maxTalks)
            }
        }
        if original != memory { save() }
    }

    private func addItemNote(_ text: String, to itemID: UUID, title: String?, at date: Date) {
        var item = memory.items[itemID] ?? PalMemory.Item(title: title ?? "Untitled")
        if let title { item.title = title }
        guard !item.notes.contains(where: { $0.text.caseInsensitiveCompare(text) == .orderedSame }) else { return }
        item.notes.append(PalMemory.Item.Note(text: text, date: date))
        if item.notes.count > PalMemory.maxItemNotes {
            item.notes.removeFirst(item.notes.count - PalMemory.maxItemNotes)
        }
        memory.items[itemID] = item
    }

    private func trimNotes() {
        if memory.notes.count > PalMemory.maxNotes {
            memory.notes.removeFirst(memory.notes.count - PalMemory.maxNotes)
        }
    }

    // MARK: File

    private static var fileURL: URL {
        URL.applicationSupportDirectory.appending(path: "StudyPal/memory.json")
    }

    /// iCloud key-value storage holds 1 MB in all, and the settings need a
    /// little of it.
    private static let cloudLimit = 900_000

    private nonisolated static func decode(_ data: Data) -> PalMemory? {
        try? JSONDecoder().decode(PalMemory.self, from: data)
    }

    private static func loadFile() -> PalMemory? {
        (try? Data(contentsOf: fileURL)).flatMap(decode)
    }

    private func syncWithCloud() {
        if let data = NSUbiquitousKeyValueStore.default.data(forKey: Self.cloudKey), let fromCloud = Self.decode(data) {
            guard fromCloud != memory else { return }
            memory = fromCloud
            // From an iPad with an older Memor, which kept more.
            if memory.trim() { save() } else { writeFile(data) }
        } else if memory != PalMemory() {
            // iCloud has none: iCloud drops what's saved before its first
            // download on an iPad, so save it again.
            save()
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(memory) else {
            PalMemoryWriter.log.error("Couldn't save the study pal's memory.")
            return
        }
        writeFile(data)
        if data.count <= Self.cloudLimit {
            NSUbiquitousKeyValueStore.default.set(data, forKey: Self.cloudKey)
        } else {
            PalMemoryWriter.log.error("The study pal's memory is too big for iCloud, so it's saved only on this iPad.")
        }
    }

    private func writeFile(_ data: Data) {
        let url = Self.fileURL
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            PalMemoryWriter.log.error("Couldn't save the study pal's memory.")
        }
    }
}

/// The short keys the memory model points at ("n3", "m2", "i1"), and what
/// they stand for.
struct PalMemoryKeys {
    var notes: [String: PalMemory.Note.ID] = [:]
    var itemNotes: [String: (UUID, PalMemory.Item.Note.ID)] = [:]
    var items: [String: (id: UUID, title: String)] = [:]
}

/// What she learned from one talk, as the model wrote it.
struct PalMemoryUpdate {
    var added: [(kind: PalMemory.Note.Kind, text: String)] = []
    /// Changed notes, by their key in the memory she was shown ("n3").
    var updated: [(key: String, text: String)] = []
    var removed: [String] = []
    var addedItemNotes: [(item: String, text: String)] = []
    var updatedItemNotes: [(key: String, text: String)] = []
    var removedItemNotes: [String] = []
    var summary = ""
    var followUp = ""
    var newName = ""
    /// Topic changes, as the model wrote them (see `PalTopicChange`).
    var topics: [[String: Any]] = []

    /// Reads the JSON reply, ignoring anything around it.
    init?(reply: String) {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
              let data = String(reply[start...end]).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func clean(_ value: Any?) -> String {
            String((value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))
        }
        for item in object["add"] as? [[String: Any]] ?? [] {
            let text = clean(item["text"])
            guard !text.isEmpty else { continue }
            let kind: PalMemory.Note.Kind = item["kind"] as? String == "style" ? .style : .about
            added.append((kind: kind, text: text))
        }
        for item in object["update"] as? [[String: Any]] ?? [] {
            let text = clean(item["text"])
            guard let key = item["id"] as? String, !text.isEmpty else { continue }
            updated.append((key: key, text: text))
        }
        removed = object["remove"] as? [String] ?? []
        for item in object["add_item_notes"] as? [[String: Any]] ?? [] {
            let text = clean(item["text"])
            guard let key = item["item"] as? String, !text.isEmpty else { continue }
            addedItemNotes.append((item: key, text: text))
        }
        for item in object["update_item_notes"] as? [[String: Any]] ?? [] {
            let text = clean(item["text"])
            guard let key = item["id"] as? String, !text.isEmpty else { continue }
            updatedItemNotes.append((key: key, text: text))
        }
        removedItemNotes = object["remove_item_notes"] as? [String] ?? []
        topics = object["topics"] as? [[String: Any]] ?? []
        summary = clean(object["summary"])
        followUp = clean(object["follow_up"])
        newName = String(clean(object["new_name"]).prefix(30))
    }
}

/// After a talk, writes down what's worth remembering, in the background,
/// with a quick model from the same company as her mind: Claude Haiku 5.5
/// or GPT-6 Luna.
@MainActor
final class PalMemoryWriter {
    /// Durations and outcomes only, never what was said.
    static let log = Logger(subsystem: "com.denasohrabi.memor", category: "memory")

    // One writer per talk. Collapse overlapping close/background saves
    // to the newest snapshot. A failed write leaves the cursor unchanged.
    private struct Snapshot {
        let lines: [PalLine]
        let items: [UUID: String]
        let revision: Int
        let date: Date
    }
    private var pending: Snapshot?
    private var running = false
    private var savedLines = 0

    func remember(_ lines: [PalLine], talkID: UUID, items: [UUID: String], mind: PalMind) {
        guard PalMemoryStore.isOn, mind.hasKey, lines.count > savedLines else { return }
        pending = Snapshot(lines: lines, items: items, revision: PalMemoryStore.shared.deletionRevision, date: .now)
        guard !running else { return }
        running = true
        Task {
            defer { running = false }
            while let snapshot = pending {
                pending = nil
                guard PalMemoryStore.isOn, PalMemoryStore.shared.deletionRevision == snapshot.revision,
                      snapshot.lines.count > savedLines else { continue }
                let fresh = snapshot.lines.dropFirst(savedLines)
                let student = fresh.filter(\.isStudent)
                if student.isEmpty || student.allSatisfy({ PalMemorySearch.isGreeting($0.text) }) {
                    savedLines = snapshot.lines.count
                    continue
                }
                if await Self.write(snapshot, from: savedLines, talkID: talkID, mind: mind) {
                    savedLines = snapshot.lines.count
                }
            }
        }
    }

    private static func write(_ snapshot: Snapshot, from offset: Int, talkID: UUID, mind: PalMind) async -> Bool {
        let date = snapshot.date
        let previous = PalMemoryStore.shared.memory.talks.last { $0.id == talkID }
        let (input, keys) = request(for: snapshot.lines, alreadyRemembered: offset, previous: previous,
                                    items: snapshot.items, at: date)
        let started = ContinuousClock.now
        do {
            let reply: String
            switch mind {
            case .claude:
                reply = try await askClaude(input)
            case .openAI:
                reply = try await OpenAIClient.respond(body: [
                    "model": OpenAIClient.choresModel,
                    "instructions": prompt,
                    "input": input,
                    "reasoning": ["effort": "low"],
                    "max_output_tokens": 4_000,
                    "store": false,
                ], for: .memory)
            }
            guard let update = PalMemoryUpdate(reply: reply) else {
                log.error("The memory reply wasn't JSON.")
                return false
            }
            guard PalMemoryStore.isOn, PalMemoryStore.shared.deletionRevision == snapshot.revision else { return false }
            PalMemoryStore.shared.apply(update, keys: keys, talkID: talkID, at: date)
            if !update.newName.isEmpty {
                UserDefaults.standard.set(update.newName, forKey: StudyPalCharacter.nameKey)
            }
            let elapsed = ContinuousClock.now - started
            log.notice("Remembered a talk in \(elapsed.components.seconds, privacy: .public)s: \(update.added.count + update.addedItemNotes.count, privacy: .public) new, \(update.updated.count + update.updatedItemNotes.count, privacy: .public) changed")
            return true
        } catch {
            log.error("Couldn't remember a talk: \(error.localizedDescription, privacy: .public)")
        }
        return false
    }

    /// What she remembers now (each note with a short key the model can
    /// point at), the notebooks and PDFs the talk was about, and the talk,
    /// newest part kept if it's long.
    private static func request(for lines: [PalLine], alreadyRemembered: Int, previous: PalMemory.Talk?, items: [UUID: String], at date: Date) -> (String, PalMemoryKeys) {
        let store = PalMemoryStore.shared
        var keys = PalMemoryKeys()
        var remembered: [String] = []
        for (index, note) in store.memory.notes.enumerated() {
            let key = "n\(index + 1)"
            keys.notes[key] = note.id
            remembered.append("[\(key)] (\(note.kind.rawValue)) \(note.text)")
        }
        var itemLines: [String] = []
        var noteNumber = 0
        for (index, entry) in items.sorted(by: { $0.value < $1.value }).enumerated() {
            let key = "i\(index + 1)"
            keys.items[key] = (id: entry.key, title: entry.value)
            itemLines.append("[\(key)] “\(entry.value)”")
            for note in store.item(entry.key)?.notes ?? [] {
                noteNumber += 1
                let noteKey = "m\(noteNumber)"
                keys.itemNotes[noteKey] = (entry.key, note.id)
                itemLines.append("    [\(noteKey)] \(note.text)")
            }
        }
        // Topics in these notebooks and PDFs, and the latest others, so
        // she keeps to the same names.
        let inTalk = Set(items.keys)
        let topics = store.topics.sorted { a, b in
            let (x, y) = (a.items.contains(where: inTalk.contains), b.items.contains(where: inTalk.contains))
            return x != y ? x : a.updated > b.updated
        }.prefix(16)
        let name = StudyPalCharacter.name ?? "The study pal"
        var talk: [String] = []
        var length = 0
        for (index, line) in lines.enumerated().reversed() {
            if index < alreadyRemembered - 2 { break }
            let text = String(line.text.prefix(1_500))
            let entry = "\(line.isStudent ? "Student" : name): \(text)"
            length += entry.count
            if length > 16_000 { break }
            talk.append(entry)
            if index == alreadyRemembered, index > 0 {
                talk.append("(Everything above this line was already written down earlier. Only what follows is new.)")
            }
        }
        let input = """
            Today is \(date.formatted(.dateTime.weekday(.wide).month(.wide).day().year())).

            What she remembers about the student:
            \(remembered.isEmpty ? "(nothing yet)" : remembered.joined(separator: "\n"))

            The notebooks and PDFs this talk was about, with what she remembers about each:
            \(itemLines.isEmpty ? "(none: the student was in the library)" : itemLines.joined(separator: "\n"))

            Topics she's keeping track of:
            \(topics.isEmpty ? "(none yet)" : store.describe(Array(topics), withEvidence: false))

            Previous summary and open question (update these using the new lines):
            \(previous.map { $0.summary + " " + $0.followUp } ?? "(none)")

            The talk:
            \(talk.reversed().joined(separator: "\n"))
            """
        return (input, keys)
    }

    private static func askClaude(_ input: String) async throws -> String {
        var reply = ""
        try await ClaudeClient.stream(body: [
            "model": ClaudeClient.choresModel,
            "max_tokens": 4_000,
            "output_config": ["effort": "low"],
            "system": prompt,
            "messages": [["role": "user", "content": input]],
        ], for: .memory) { event in
            guard event["type"] as? String == "content_block_delta",
                  let delta = event["delta"] as? [String: Any],
                  delta["type"] as? String == "text_delta",
                  let text = delta["text"] as? String else { return }
            reply += text
        }
        return reply
    }

    private static let prompt = """
        You keep the memory of a study pal: a small creature in the Memor notes app who studies with a student and is their friend. You get what she remembers now, the notebooks and PDFs the talk was about, and the talk. Her memory is read at the start of every talk, so it has to be small, current and useful: only what will still matter in a week, nothing she could see by looking at the page, never a diary of what happened.

        Reply with JSON only, no other text:
        {"add": [{"kind": "about", "text": "..."}], "update": [{"id": "n2", "text": "..."}], "remove": ["n5"], "add_item_notes": [{"item": "i1", "text": "..."}], "update_item_notes": [{"id": "m1", "text": "..."}], "remove_item_notes": ["m3"], "topics": [{"name": "...", "subject": "...", "level": "weak", "evidence": "...", "item": "i1"}], "summary": "...", "follow_up": "...", "new_name": ""}

        What not to keep (this matters most):
        - Instructions for the task at hand. "Don't summarize this", "put the formulas beside questions 61–80 in bold black", "nothing in that margin", "all on one page", "in Persian" were about that moment and that page; she'll be told again if it matters. They are not style notes and not follow-ups.
        - What was taught or answered: facts, explanations, answers to questions ("Q103 is option 2", how osmosis works). It's in their notes and their books.
        - Time on pages, visits, pencil strokes, which page they reached minutes ago, and anything else that will be stale tomorrow.
        - Anything already remembered, in other words. When a note is close to one she has, update that one (by its id) or leave it.

        What to keep:
        - "about" notes: lasting things about the person: their name, what and where they study, exams and deadlines (with real dates, worked out from today's date), goals, what they shared about their life. When something is past, update it ("Had a biology exam on November 20.") or remove it once it no longer matters.
        - "style" notes: how they want her to be, in general, across subjects and talks: only when they say it's how they always want it ("I always want full detail, never recaps", "I learn better from diagrams"), or the same wish came up again. Write it as a general rule ("Wants full detail and no recaps."), not about one page or question.
        - Item notes, per notebook or PDF (by the item's key): its current state in at most three short notes: what it covers, where they are in it, and what's still open or shaky for them ("Still mixes up lactose and maltose."). Rewrite the notes it already has (update or remove by id) so they stay current, instead of adding another note about the same thing.
        - "topics": what they're learning and how their understanding is going, whatever the subject. A topic is one teachable idea or skill, named the way their material names it, in its language ("Meiosis", "Integration by parts", "قانون دوم نیوتن"), with its subject. "level": "weak" when they struggled (got it wrong, asked again, were confused), "strong" when they showed they know it (explained it, answered right without help), "learning" when they're working on it or it's not clear yet, "forget" to drop one that was wrong. "evidence": one short sentence about their understanding ("Answered the sucrose question right after mixing it up before."), never about time or strokes. Use a topic's exact name from the list to change it; add one only for something that really came up. Judge from what they did, not from a single slip. Leave the list empty when no topic really came up.
        - Each note is one short sentence in the third person.
        - Never keep passwords, account or ID numbers, addresses, or anything they asked her not to remember. For sensitive things like health or family troubles, keep only what a caring friend would, in gentle words.
        - "summary": one short sentence on what the whole talk was about, starting with the subject ("Genetics: Mendel's laws; dominance finally clicked."). Empty if they didn't really talk.
        - "follow_up": something the student said they want to do next, or a question they left open, in a few words; otherwise empty. Not an instruction for how to do it.
        - "new_name": the name they gave her in this talk, if they named or renamed her; otherwise empty.
        - Usually most of these stay empty. If nothing is worth remembering, use empty lists and strings.
        """
}
