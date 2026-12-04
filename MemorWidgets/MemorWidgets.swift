import Charts
import SwiftUI
import WidgetKit

/// Memor's widgets: your study time today, this week, and as a grid of
/// days. They show what Memor last wrote to the App Group (see
/// `StudyTimeSnapshot`), and tapping one opens Study Time.
@main
struct MemorWidgetBundle: WidgetBundle {
    var body: some Widget {
        StudyTodayWidget()
        StudyWeekWidget()
        StudyGridWidget()
    }
}

// MARK: Timeline

struct StudyEntry: TimelineEntry {
    let date: Date
    let snapshot: StudyTimeSnapshot

    var today: Int { snapshot.minutes(on: date) }
    var streak: Int { snapshot.streak(on: date) }
    var goal: Int { snapshot.goal }
    var progress: Double { min(Double(today) / Double(max(goal, 1)), 1) }
}

struct StudyProvider: TimelineProvider {
    func placeholder(in context: Context) -> StudyEntry {
        StudyEntry(date: .now, snapshot: .sample())
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (StudyEntry) -> Void) {
        completion(entry(at: .now, isPreview: context.isPreview))
    }

    /// Now, and again at midnight, when today starts over at zero. Memor
    /// asks for a new timeline whenever its numbers change.
    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<StudyEntry>) -> Void) {
        let now = Date.now
        let calendar = Calendar.current
        let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(86_400)
        let entries = [entry(at: now, isPreview: false), entry(at: midnight, isPreview: false)]
        completion(Timeline(entries: entries, policy: .atEnd))
    }

    private func entry(at date: Date, isPreview: Bool) -> StudyEntry {
        if let saved = StudyTimeSnapshot.load() {
            return StudyEntry(date: date, snapshot: saved)
        }
        // The widget gallery shows made-up days; a new widget, zeros.
        let empty = StudyTimeSnapshot(start: Calendar.current.startOfDay(for: date), minutes: [0], goal: 180)
        return StudyEntry(date: date, snapshot: isPreview ? .sample(now: date) : empty)
    }
}

// MARK: Today

struct StudyTodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "StudyToday", provider: StudyProvider()) { entry in
            StudyTodayView(entry: entry)
                .widgetURL(StudyTimeSnapshot.url)
                .containerBackground(for: .widget) { Color(.systemBackground) }
        }
        .configurationDisplayName("Today")
        .description("How long you've studied today, your goal and your streak.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct StudyTodayView: View {
    let entry: StudyEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular:
            Gauge(value: entry.progress) {
                Image(systemName: "timer")
            } currentValueLabel: {
                Text(StudyTimeFormat.clock(entry.today))
                    .monospacedDigit()
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .widgetAccentable()
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label("Study Time", systemImage: "timer")
                    .font(.headline)
                    .widgetAccentable()
                Text("\(StudyTimeFormat.duration(entry.today)) of \(StudyTimeFormat.duration(entry.goal))")
                    .monospacedDigit()
                Text(entry.streak > 0 ? "\(StudyTimeFormat.streak(entry.streak)) in a row" : "Start a streak today")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .accessoryInline:
            Label("\(StudyTimeFormat.duration(entry.today)) studied" + (entry.streak > 1 ? " · \(entry.streak)-day streak" : ""), systemImage: "timer")
        default:
            small
        }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Label("Today", systemImage: "timer")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                    .widgetAccentable()
                Spacer()
                GoalRing(progress: entry.progress)
                    .frame(width: 30, height: 30)
            }
            Spacer(minLength: 4)
            Text(StudyTimeFormat.duration(entry.today))
                .font(.system(size: 32, weight: .bold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(entry.today >= entry.goal ? "Goal reached" : "\(Int(entry.progress * 100))% of \(StudyTimeFormat.duration(entry.goal))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            Label(entry.streak > 0 ? "\(StudyTimeFormat.streak(entry.streak)) streak" : "No streak yet", systemImage: "flame.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(entry.streak > 0 ? .orange : .secondary)
                .lineLimit(1)
        }
    }
}

private struct GoalRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.1), lineWidth: 5)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color.green, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .widgetAccentable()
        }
    }
}

// MARK: Week

struct StudyWeekWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "StudyWeek", provider: StudyProvider()) { entry in
            StudyWeekView(entry: entry)
                .widgetURL(StudyTimeSnapshot.url)
                .containerBackground(for: .widget) { Color(.systemBackground) }
        }
        .configurationDisplayName("This Week")
        .description("Your study time on each of the last seven days.")
        .supportedFamilies([.systemMedium])
    }
}

struct StudyWeekView: View {
    let entry: StudyEntry

    var body: some View {
        let days = entry.snapshot.days(7, endingOn: entry.date)
        let total = days.reduce(0) { $0 + $1.minutes }
        let top = max(days.map(\.minutes).max() ?? 0, entry.goal, 60)
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Label("This Week", systemImage: "calendar")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                    .widgetAccentable()
                Spacer(minLength: 4)
                Text(StudyTimeFormat.duration(total))
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text("\(StudyTimeFormat.duration(total / 7)) a day")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Label(StudyTimeFormat.duration(entry.today) + " today", systemImage: "timer")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .frame(width: 104, alignment: .leading)

            Chart {
                ForEach(days) { day in
                    BarMark(x: .value("Day", day.day, unit: .day), y: .value("Minutes", day.minutes))
                        .foregroundStyle(Calendar.current.isDate(day.day, inSameDayAs: entry.date) ? Color.accentColor : Color.green)
                        .cornerRadius(3)
                }
                RuleMark(y: .value("Goal", entry.goal))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(.orange)
            }
            .chartYScale(domain: 0...Double(top) * 1.1)
            .chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
                }
            }
            .widgetAccentable()
        }
    }
}

// MARK: Grid

struct StudyGridWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "StudyGrid", provider: StudyProvider()) { entry in
            StudyGridView(entry: entry)
                .widgetURL(StudyTimeSnapshot.url)
                .containerBackground(for: .widget) { Color(.systemBackground) }
        }
        .configurationDisplayName("Study Grid")
        .description("Your days of study as squares, greener the closer you came to your goal.")
        .supportedFamilies([.systemLarge, .systemExtraLarge])
    }
}

struct StudyGridView: View {
    let entry: StudyEntry
    @Environment(\.widgetFamily) private var family

    private var weekCount: Int { family == .systemExtraLarge ? 28 : 17 }
    private let gap: CGFloat = 3

    var body: some View {
        let weeks = makeWeeks()
        let shown = weeks.flatMap { $0 }.compactMap { $0 }
        let total = shown.reduce(0) { $0 + $1.minutes }
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Study Time", systemImage: "timer")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                        .widgetAccentable()
                    Text(StudyTimeFormat.duration(entry.today) + " today")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .monospacedDigit()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Label(StudyTimeFormat.streak(entry.streak), systemImage: "flame.fill")
                        .font(.headline)
                        .foregroundStyle(entry.streak > 0 ? .orange : .secondary)
                    Text("\(total / 60) hours in \(weekCount) weeks")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            GeometryReader { proxy in
                let cell = min(
                    (proxy.size.width - gap * CGFloat(weekCount - 1)) / CGFloat(weekCount),
                    (proxy.size.height - gap * 6) / 7
                )
                HStack(spacing: gap) {
                    ForEach(weeks.indices, id: \.self) { column in
                        VStack(spacing: gap) {
                            ForEach(0..<7, id: \.self) { row in
                                let day = weeks[column][row]
                                RoundedRectangle(cornerRadius: cell / 4.5, style: .continuous)
                                    .fill(day.map { StudyHeat.color(StudyHeat.level($0.minutes, goal: entry.goal)) } ?? .clear)
                                    .frame(width: cell, height: cell)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .widgetAccentable()
            HStack(spacing: 4) {
                Text("Goal \(StudyTimeFormat.duration(entry.goal))")
                Spacer()
                Text("Less")
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2).fill(StudyHeat.color(level)).frame(width: 9, height: 9)
                }
                Text("More")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    /// Columns of seven days up to today, the first on the calendar's
    /// first weekday; nil for days still to come.
    private func makeWeeks() -> [[StudyDay?]] {
        let calendar = Calendar.current
        let row = (calendar.component(.weekday, from: entry.date) - calendar.firstWeekday + 7) % 7
        let days = entry.snapshot.days((weekCount - 1) * 7 + row + 1, endingOn: entry.date)
        var weeks: [[StudyDay?]] = stride(from: 0, to: days.count, by: 7).map { start in
            days[start..<min(start + 7, days.count)].map(Optional.some)
        }
        if var last = weeks.popLast() {
            while last.count < 7 { last.append(nil) }
            weeks.append(last)
        }
        return weeks
    }
}

// MARK: Previews

#Preview("Today", as: .systemSmall) {
    StudyTodayWidget()
} timeline: {
    StudyEntry(date: .now, snapshot: .sample())
}

#Preview("Week", as: .systemMedium) {
    StudyWeekWidget()
} timeline: {
    StudyEntry(date: .now, snapshot: .sample())
}

#Preview("Grid", as: .systemLarge) {
    StudyGridWidget()
} timeline: {
    StudyEntry(date: .now, snapshot: .sample())
}
