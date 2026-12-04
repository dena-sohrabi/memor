import Foundation
import SwiftUI

// Shared by Memor and its widgets (both targets compile this folder).

/// Study time added up per day, for the widgets. Memor writes it to the
/// App Group's folder whenever its numbers change; the widgets only read it.
struct StudyTimeSnapshot: Codable, Equatable, Sendable {
    /// The first day in `minutes`, at its start.
    var start: Date
    /// Minutes studied on each day from `start`, one per day.
    var minutes: [Int]
    /// The daily goal, in minutes.
    var goal: Int

    static let appGroup = "group.com.denasohrabi.memor"
    /// Opens Memor's Study Time screen.
    static let url = URL(string: "memor://study-time")!

    private static var fileURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appending(path: "StudyTime.json")
    }

    static func load() -> StudyTimeSnapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func save() {
        guard let url = Self.fileURL, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Minutes on the day `date` falls on; 0 for days it doesn't have.
    func minutes(on date: Date, calendar: Calendar = .current) -> Int {
        let index = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: date)).day ?? -1
        return minutes.indices.contains(index) ? minutes[index] : 0
    }

    /// The `count` days up to and including `date`'s, oldest first.
    func days(_ count: Int, endingOn date: Date, calendar: Calendar = .current) -> [StudyDay] {
        let last = calendar.startOfDay(for: date)
        return (0..<count).reversed().compactMap { back in
            guard let day = calendar.date(byAdding: .day, value: -back, to: last) else { return nil }
            return StudyDay(day: day, minutes: minutes(on: day, calendar: calendar))
        }
    }

    /// Days in a row with some study, up to `date`. A day without any yet
    /// doesn't break it until it's over.
    func streak(on date: Date, calendar: Calendar = .current) -> Int {
        StudyDay.streak(of: days(minutes.count + 1, endingOn: date, calendar: calendar).map(\.minutes))
    }

    /// Thirty days of made-up study, for the widget gallery.
    static func sample(now: Date = .now) -> StudyTimeSnapshot {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let count = 200
        let start = calendar.date(byAdding: .day, value: -(count - 1), to: today) ?? today
        var seed: UInt64 = 7
        let minutes = (0..<count).map { index -> Int in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let roll = Int(seed >> 33) % 100
            if index >= count - 12 { return 40 + roll * 2 }
            return roll < 30 ? 0 : roll * 2
        }
        return StudyTimeSnapshot(start: start, minutes: minutes, goal: 180)
    }
}

/// One day's study.
struct StudyDay: Identifiable, Hashable, Sendable {
    var day: Date
    var minutes: Int
    var id: Date { day }

    /// Days in a row with some study, counting back from the last one. If
    /// the last (today) has none yet, the streak runs to the day before.
    static func streak(of minutes: [Int]) -> Int {
        var values = minutes[...]
        if values.last == 0 { values = values.dropLast() }
        var count = 0
        for value in values.reversed() {
            guard value > 0 else { break }
            count += 1
        }
        return count
    }
}

enum StudyTimeFormat {
    /// "2h 14m", "45m", "3h", "0m".
    static func duration(_ minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    /// "2:14", for small spaces like a lock screen gauge.
    static func clock(_ minutes: Int) -> String {
        "\(minutes / 60):" + String(format: "%02d", minutes % 60)
    }

    static func streak(_ days: Int) -> String {
        days == 1 ? "1 day" : "\(days) days"
    }
}

/// How full a day's square is in the activity grid, from the daily goal:
/// none, under a quarter of it, under half, under all of it, met.
enum StudyHeat {
    static func level(_ minutes: Int, goal: Int) -> Int {
        guard minutes > 0 else { return 0 }
        let share = Double(minutes) / Double(max(goal, 1))
        switch share {
        case ..<0.25: return 1
        case ..<0.5: return 2
        case ..<1: return 3
        default: return 4
        }
    }

    static func color(_ level: Int) -> Color {
        switch level {
        case 0: Color.primary.opacity(0.08)
        case 1: Color.green.opacity(0.3)
        case 2: Color.green.opacity(0.52)
        case 3: Color.green.opacity(0.76)
        default: Color.green
        }
    }
}
