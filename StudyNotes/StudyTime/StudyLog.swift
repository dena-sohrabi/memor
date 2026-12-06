import Foundation
import SwiftData

/// One iPad's study on one day: a "beat" for each moment you did something
/// in a notebook or PDF (wrote, typed, scrolled, turned a page) or talked
/// to your study pal, like WakaTime's heartbeats.
///
/// Time is added up from the beats when it's shown (see `StudyHistory`):
/// a gap between two beats shorter than the timeout in Settings counts as
/// studying. So changing the timeout changes past days too.
///
/// It syncs with the library to your iCloud. Each iPad keeps its own log
/// for a day, so two iPads never write over each other's.
@Model
final class StudyLog {
    /// The day, "2026-12-03", in the time zone it was on.
    var day: String = ""
    /// When that day started, for finding a range of days.
    var dayStart: Date = Date.distantPast
    /// The iPad that wrote it (see `StudyClock.device`).
    var device: String = ""
    /// `StudyBeat`s, six bytes each.
    var beats: Data = Data()
    /// `[StudyItem]` as JSON; a beat names one by its index.
    var items: Data = Data()
    /// `StudyPageBeat`s, eight bytes each: which page of a notebook or PDF
    /// you were on, for the study pal (see `PalStudyTrail`). Items are the
    /// same list as `beats` use.
    var pageBeats: Data = Data()
    var updatedAt: Date = Date.now

    init(day: String, dayStart: Date, device: String) {
        self.day = day
        self.dayStart = dayStart
        self.device = device
    }

    var decodedBeats: [StudyBeat] { StudyBeat.decode(beats) }
    var decodedPageBeats: [StudyPageBeat] { StudyPageBeat.decode(pageBeats) }
    var decodedItems: [StudyItem] { (try? JSONDecoder().decode([StudyItem].self, from: items)) ?? [] }
}

/// A moment of study: when, and in what.
struct StudyBeat: Equatable, Sendable {
    /// Seconds since 1970.
    var time: UInt32
    /// Index into the log's items.
    var item: UInt16

    var date: Date { Date(timeIntervalSince1970: TimeInterval(time)) }

    static func encode(_ beats: [StudyBeat]) -> Data {
        var data = Data(capacity: beats.count * 6)
        for beat in beats {
            withUnsafeBytes(of: beat.time.littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: beat.item.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    static func decode(_ data: Data) -> [StudyBeat] {
        var beats: [StudyBeat] = []
        beats.reserveCapacity(data.count / 6)
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset + 6 <= raw.count {
                let time = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                let item = UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 4, as: UInt16.self))
                beats.append(StudyBeat(time: time, item: item))
                offset += 6
            }
        }
        return beats
    }
}

/// A moment on one page of a notebook or PDF. These come whenever you
/// turn to another page, and at most every 15 seconds on the same one.
struct StudyPageBeat: Equatable, Sendable {
    /// Seconds since 1970.
    var time: UInt32
    /// Index into the log's items.
    var item: UInt16
    /// The page, from 1: a PDF's page, or a notebook page's number.
    var page: UInt16

    var date: Date { Date(timeIntervalSince1970: TimeInterval(time)) }

    static func encode(_ beats: [StudyPageBeat]) -> Data {
        var data = Data(capacity: beats.count * 8)
        for beat in beats {
            withUnsafeBytes(of: beat.time.littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: beat.item.littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: beat.page.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    static func decode(_ data: Data) -> [StudyPageBeat] {
        var beats: [StudyPageBeat] = []
        beats.reserveCapacity(data.count / 8)
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset + 8 <= raw.count {
                let time = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                let item = UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 4, as: UInt16.self))
                let page = UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 6, as: UInt16.self))
                beats.append(StudyPageBeat(time: time, item: item, page: page))
                offset += 8
            }
        }
        return beats
    }
}

/// What you studied: a notebook, a PDF, or talking with your study pal.
/// Two are the same thing when their kind and ID are; the title is what it
/// was called then, for after it's deleted.
struct StudyItem: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case notebook, pdf, pal
    }

    var kind: Kind
    var id: UUID?
    var title: String

    static let pal = StudyItem(kind: .pal, id: nil, title: "Study Pal")

    init(kind: Kind, id: UUID?, title: String) {
        self.kind = kind
        self.id = id
        self.title = title
    }

    /// Nil for a practice sheet: its time goes to the notebook or PDF its
    /// questions came from (see `PracticeCenter.studyTarget(for:)`).
    init?(_ target: OpenTarget, title: String) {
        switch target {
        case .notebook(let id): self.init(kind: .notebook, id: id, title: title)
        case .pdf(let id): self.init(kind: .pdf, id: id, title: title)
        case .practice: return nil
        }
    }

    var target: OpenTarget? {
        switch kind {
        case .notebook: id.map { .notebook($0) }
        case .pdf: id.map { .pdf($0) }
        case .pal: nil
        }
    }

    var systemImage: String {
        switch kind {
        case .notebook: "book.closed.fill"
        case .pdf: "doc.text.fill"
        case .pal: "bubble.left.and.bubble.right.fill"
        }
    }

    static func == (lhs: StudyItem, rhs: StudyItem) -> Bool {
        lhs.kind == rhs.kind && lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hasher.combine(id)
    }
}

// MARK: Adding it up

/// Study time over a run of days, from every iPad's beats.
struct StudyRange: Sendable {
    /// The first day, at its start.
    var start: Date
    /// Seconds studied each day from `start`.
    var seconds: [Int]
    /// Seconds per thing studied, each day.
    var items: [[StudyItem: Int]]

    func minutes(_ index: Int) -> Int { seconds.indices.contains(index) ? seconds[index] / 60 : 0 }

    var days: [StudyDay] {
        let calendar = Calendar.current
        return seconds.indices.compactMap { index in
            calendar.date(byAdding: .day, value: index, to: start).map { StudyDay(day: $0, minutes: seconds[index] / 60) }
        }
    }

    /// The index of the day `date` falls on, if it's in the range.
    func index(of date: Date) -> Int? {
        let calendar = Calendar.current
        let index = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: date)).day ?? -1
        return seconds.indices.contains(index) ? index : nil
    }

    /// Seconds per thing studied over the last `count` days, most first.
    func items(lastDays count: Int) -> [(item: StudyItem, seconds: Int)] {
        var total: [StudyItem: Int] = [:]
        for day in items.suffix(count) {
            for (item, seconds) in day { total[item, default: 0] += seconds }
        }
        return total
            .map { (item: $0.key, seconds: $0.value) }
            .filter { $0.seconds >= 60 }
            .sorted { $0.seconds > $1.seconds }
    }

    /// For the widgets.
    func snapshot(goal: Int) -> StudyTimeSnapshot {
        StudyTimeSnapshot(start: start, minutes: seconds.map { $0 / 60 }, goal: goal)
    }
}

enum StudyHistory {
    /// The `count` days up to today, gaps of up to `timeout` minutes
    /// counted as studying. Beats from all your iPads are put together, so
    /// time on two iPads at once isn't counted twice.
    ///
    /// Days before yesterday rarely change (only when another iPad's study
    /// arrives), so they're added up once and kept; each call adds up only
    /// yesterday and today again.
    @MainActor
    static func load(days count: Int, timeout: Int, context: ModelContext, now: Date = .now) -> StudyRange {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(count - 1), to: today) ?? today
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let recentCount = min(count, 2)
        let settledCount = count - recentCount

        StudyClock.shared.writeToLog()
        // A day before each part too, for a gap over its first midnight.
        let first = calendar.date(byAdding: .day, value: -1, to: start) ?? start
        let descriptor = FetchDescriptor<StudyLog>(predicate: #Predicate { $0.dayStart >= first })
        let logs = (try? context.fetch(descriptor)) ?? []
        let dayBeforeYesterday = calendar.date(byAdding: .day, value: -1, to: yesterday) ?? yesterday
        let settledLogs = logs.filter { $0.dayStart < yesterday }
        let recentLogs = logs.filter { $0.dayStart >= dayBeforeYesterday }

        var settled: Part
        let key = SettledKey(start: start, count: settledCount, timeout: timeout, logs: settledLogs.count,
                             updated: settledLogs.reduce(0) { $0 + $1.updatedAt.timeIntervalSince1970 })
        if let cached = settledCache[key] {
            settled = cached
        } else {
            settled = add(settledLogs, from: start, days: settledCount, timeout: timeout)
            if settledCache.count > 4 { settledCache.removeAll() }
            settledCache[key] = settled
        }
        let recent = add(recentLogs, from: count > 1 ? yesterday : today, days: recentCount, timeout: timeout)
        settled.seconds += recent.seconds
        settled.items += recent.items
        return StudyRange(start: start, seconds: settled.seconds, items: settled.items)
    }

    private struct Part {
        var seconds: [Int]
        var items: [[StudyItem: Int]]
    }

    /// What the days before yesterday were added up from.
    private struct SettledKey: Hashable {
        var start: Date
        var count: Int
        var timeout: Int
        var logs: Int
        var updated: TimeInterval
    }

    @MainActor private static var settledCache: [SettledKey: Part] = [:]

    /// Adds up `count` days from `start` out of `logs`.
    private static func add(_ logs: [StudyLog], from start: Date, days count: Int, timeout: Int) -> Part {
        var seconds = Array(repeating: 0, count: count)
        var perItem = Array(repeating: [StudyItem: Int](), count: count)
        guard count > 0 else { return Part(seconds: seconds, items: perItem) }
        let calendar = Calendar.current
        // Where each day starts, and the day after the last.
        let edges: [TimeInterval] = (0...count).map {
            (calendar.date(byAdding: .day, value: $0, to: start) ?? start).timeIntervalSince1970
        }

        // Every log's things in one list, so beats sort as plain numbers.
        var items: [StudyItem] = []
        var itemIndex: [StudyItem: Int32] = [:]
        var events: [(time: UInt32, item: Int32)] = []
        for log in logs {
            let logItems = log.decodedItems.map { item -> Int32 in
                if let index = itemIndex[item] { return index }
                items.append(item)
                let index = Int32(items.count - 1)
                itemIndex[item] = index
                return index
            }
            for beat in log.decodedBeats where logItems.indices.contains(Int(beat.item)) {
                events.append((beat.time, logItems[Int(beat.item)]))
            }
        }
        events.sort { $0.time < $1.time }

        let limit = TimeInterval(timeout * 60)
        for (previous, next) in zip(events, events.dropFirst()) {
            let gap = TimeInterval(next.time) - TimeInterval(previous.time)
            guard gap > 0, gap <= limit else { continue }
            // Split at midnights, so each day gets its own part.
            var from = max(TimeInterval(previous.time), edges[0])
            let to = min(TimeInterval(next.time), edges[count])
            guard from < to else { continue }
            var day = dayIndex(from, edges)
            let item = items[Int(previous.item)]
            while from < to, day < count {
                let end = min(to, edges[day + 1])
                let part = Int(end - from)
                seconds[day] += part
                perItem[day][item, default: 0] += part
                from = end
                day += 1
            }
        }
        return Part(seconds: seconds, items: perItem)
    }

    /// The day `time` falls in: the last edge at or before it.
    private static func dayIndex(_ time: TimeInterval, _ edges: [TimeInterval]) -> Int {
        var low = 0, high = edges.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if edges[middle] <= time { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// What notebooks and PDFs are called now, by ID.
    @MainActor
    static func currentTitles(context: ModelContext) -> [UUID: String] {
        var titles: [UUID: String] = [:]
        for notebook in (try? context.fetch(FetchDescriptor<Notebook>())) ?? [] { titles[notebook.id] = notebook.title }
        for pdf in (try? context.fetch(FetchDescriptor<PDFItem>())) ?? [] { titles[pdf.id] = pdf.title }
        return titles
    }
}
