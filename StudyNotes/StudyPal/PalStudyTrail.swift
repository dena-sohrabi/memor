import Foundation
import SwiftData

/// How they studied over a stretch of time, page by page: time on each
/// page of each notebook and PDF, and how many times they came back to
/// it. Added up from the study log's page beats (`StudyPageBeat`), the
/// same way study time is: a gap between two beats up to the timeout in
/// Settings counts, on the page of the first.
///
/// It's plain facts, with no idea of any subject. What they mean (a hard
/// page, a favorite chapter, a quick review) is for the study pal to
/// work out.
struct PalStudyTrail {
    struct Page {
        /// From 1.
        var number: Int
        var seconds = 0
        /// Separate stretches on it: another page or a break in between.
        var visits = 0
        var last = Date.distantPast
    }

    struct Item {
        var item: StudyItem
        var seconds = 0
        /// Most time first.
        var pages: [Page] = []
    }

    var start: Date
    var end: Date
    /// Most time first.
    var items: [Item]
    /// Seconds on each day, from the day `start` is in.
    var days: [(day: Date, seconds: Int)]

    var seconds: Int { items.reduce(0) { $0 + $1.seconds } }

    /// From `start` to `end`, from every iPad's logs, or only `device`'s.
    @MainActor
    static func load(from start: Date, to end: Date = .now, device: String? = nil, context: ModelContext) -> PalStudyTrail {
        StudyClock.shared.writeToLog()
        let calendar = Calendar.current
        let timeout = TimeInterval(StudyClock.timeout * 60)
        // A day before, for a stretch over midnight.
        let first = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: start)) ?? start
        let descriptor = FetchDescriptor<StudyLog>(predicate: #Predicate { $0.dayStart >= first && $0.dayStart <= end })
        var logs = (try? context.fetch(descriptor)) ?? []
        if let device { logs = logs.filter { $0.device == device } }

        // Every log's things in one list, so beats sort as plain numbers.
        var things: [StudyItem] = []
        var thingIndex: [StudyItem: Int] = [:]
        var events: [(time: TimeInterval, thing: Int, page: Int)] = []
        for log in logs {
            let logItems = log.decodedItems.map { item -> Int in
                if let index = thingIndex[item] { return index }
                things.append(item)
                thingIndex[item] = things.count - 1
                return things.count - 1
            }
            for beat in log.decodedPageBeats where logItems.indices.contains(Int(beat.item)) {
                events.append((TimeInterval(beat.time), logItems[Int(beat.item)], Int(beat.page)))
            }
        }
        events.sort { $0.time < $1.time }

        struct Key: Hashable { var thing: Int; var page: Int }
        var pages: [Key: Page] = [:]
        var daySeconds: [Date: Int] = [:]
        let (from, to) = (start.timeIntervalSince1970, end.timeIntervalSince1970)
        for (index, event) in events.enumerated() where event.time <= to {
            let key = Key(thing: event.thing, page: event.page)
            let previous = index > 0 ? events[index - 1] : nil
            let continues = previous.map { $0.thing == event.thing && $0.page == event.page && event.time - $0.time <= timeout } ?? false
            // The time until the next beat, if it's soon enough.
            var counted = 0
            if index + 1 < events.count, events[index + 1].time - event.time <= timeout {
                counted = max(Int(min(events[index + 1].time, to) - max(event.time, from)), 0)
            }
            guard event.time >= from || counted > 0 else { continue }
            var page = pages[key] ?? Page(number: event.page)
            if !continues && event.time >= from { page.visits += 1 }
            page.seconds += counted
            page.last = max(page.last, Date(timeIntervalSince1970: min(event.time, to)))
            pages[key] = page
            if counted > 0 {
                daySeconds[calendar.startOfDay(for: Date(timeIntervalSince1970: max(event.time, from))), default: 0] += counted
            }
        }

        var items: [Int: Item] = [:]
        for (key, page) in pages {
            var item = items[key.thing] ?? Item(item: things[key.thing])
            var page = page
            // A stretch that began before `start` is one visit too.
            page.visits = max(page.visits, 1)
            item.seconds += page.seconds
            item.pages.append(page)
            items[key.thing] = item
        }
        let sorted = items.values.map { item in
            var item = item
            item.pages.sort { ($0.seconds, $0.visits) > ($1.seconds, $1.visits) }
            return item
        }.sorted { $0.seconds > $1.seconds }

        var days: [(day: Date, seconds: Int)] = []
        var day = calendar.startOfDay(for: start)
        while day <= end {
            days.append((day, daySeconds[day] ?? 0))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return PalStudyTrail(start: start, end: end, items: sorted, days: days)
    }

    /// For her: each notebook and PDF with its time, the pages with the
    /// most time, the ones they came back to, and the pages they were on.
    /// `titles` are today's names, by id.
    func describe(titles: [UUID: String], pagesEach: Int = 8) -> String {
        guard !items.isEmpty else { return "No time on notebook or PDF pages in that stretch." }
        var lines: [String] = []
        if days.count > 1 {
            let described = days.map { day -> String in
                let date = day.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
                return "\(date) \(Self.duration(day.seconds))"
            }
            lines.append("By day: " + described.joined(separator: ", ") + ".")
        }
        for item in items where item.seconds >= 30 {
            let kind = item.item.kind == .pdf ? "PDF" : "Notebook"
            let title = item.item.id.flatMap { titles[$0] } ?? item.item.title
            let id = item.item.id.map { " (item_id \($0.uuidString))" } ?? ""
            var line = "- \(kind) “\(title)”\(id): \(Self.duration(item.seconds))."
            let top = item.pages.filter { $0.seconds >= 30 }.prefix(pagesEach)
            if !top.isEmpty {
                let described = top.map { page -> String in
                    let visits = page.visits > 1 ? ", \(page.visits) visits" : ""
                    return "p. \(page.number) (\(Self.duration(page.seconds))\(visits))"
                }
                line += " Most time: " + described.joined(separator: ", ") + "."
            }
            let shown = Set(top.map(\.number))
            let returned = item.pages.filter { $0.visits >= 3 && !shown.contains($0.number) }
                .sorted { $0.visits > $1.visits }.prefix(5)
            if !returned.isEmpty {
                line += " Came back most to: " + returned.map { "p. \($0.number) (\($0.visits)×)" }.joined(separator: ", ") + "."
            }
            line += " Pages they were on: " + Self.ranges(item.pages.map(\.number)) + "."
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// "3–9, 12, 40–41".
    static func ranges(_ numbers: [Int]) -> String {
        let sorted = Array(Set(numbers)).sorted()
        var parts: [String] = []
        var index = 0
        while index < sorted.count {
            var end = index
            while end + 1 < sorted.count, sorted[end + 1] == sorted[end] + 1 { end += 1 }
            parts.append(end == index ? "\(sorted[index])" : "\(sorted[index])–\(sorted[end])")
            index = end + 1
        }
        return parts.joined(separator: ", ")
    }

    /// "40 s", "12 min", "2 h 5 min".
    static func duration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) s" }
        let minutes = (seconds + 30) / 60
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }
}
