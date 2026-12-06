#if DEBUG && targetEnvironment(simulator)
import Foundation
import SwiftData

/// A year of made-up study for screenshots, in the demo library only
/// (`-DemoMode YES`, see `DemoSeeder`). Made once; `-DemoReset YES`
/// throws it away with the rest.
enum StudyTimeDemo {
    @MainActor
    static func seedIfNeeded(_ container: ModelContainer, device: String) {
        guard DemoSeeder.isOn else { return }
        let context = container.mainContext
        guard ((try? context.fetchCount(FetchDescriptor<StudyLog>())) ?? 0) == 0 else { return }

        var items: [StudyItem] = []
        for notebook in (try? context.fetch(FetchDescriptor<Notebook>())) ?? [] {
            items.append(StudyItem(kind: .notebook, id: notebook.id, title: notebook.title))
        }
        for pdf in (try? context.fetch(FetchDescriptor<PDFItem>())) ?? [] {
            items.append(StudyItem(kind: .pdf, id: pdf.id, title: pdf.title))
        }
        items.append(.pal)

        var seed: UInt64 = 42
        func random() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let total = 371
        for back in (0..<total).reversed() {
            guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { continue }
            let recent = 1 - Double(back) / Double(total)
            let weekend = calendar.isDateInWeekend(day)
            var minutes = 0
            if random() < 0.3 + 0.5 * recent - (weekend ? 0.18 : 0) {
                minutes = Int(10 + random() * random() * 230 * (0.5 + recent))
            }
            if back < 12 { minutes = max(minutes, 25 + Int(random() * 170)) }
            if back == 0 { minutes = 134 }
            guard minutes > 0 else { continue }

            var beats: [StudyBeat] = []
            var left = minutes * 60
            var clock = day.addingTimeInterval(TimeInterval(9 * 3600) + random() * 3600 * 3)
            if back == 0 { clock = min(clock, Date.now.addingTimeInterval(-TimeInterval(minutes * 60 + 600))) }
            while left > 0 {
                // A sitting of 20 to 80 minutes on one or two things.
                let sitting = min(left, Int(1200 + random() * 3600))
                let main = items.isEmpty ? 0 : Int(random() * Double(items.count))
                let other = items.isEmpty ? 0 : Int(random() * Double(items.count))
                var spent = 0
                while spent < sitting {
                    let item = random() < 0.75 ? main : other
                    beats.append(StudyBeat(time: UInt32(clock.timeIntervalSince1970), item: UInt16(item)))
                    let step = 20 + Int(random() * 60)
                    clock.addTimeInterval(TimeInterval(step))
                    spent += step
                }
                left -= sitting
                // A break longer than any timeout.
                clock.addTimeInterval(1200 + random() * 5400)
            }
            let log = StudyLog(day: StudyClock.dayKey(day), dayStart: day, device: device)
            log.beats = StudyBeat.encode(beats)
            log.items = (try? JSONEncoder().encode(items)) ?? Data()
            context.insert(log)
        }
        try? context.save()
    }
}
#endif
