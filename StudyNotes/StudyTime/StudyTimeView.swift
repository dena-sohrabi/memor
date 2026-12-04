import Charts
import SwiftData
import SwiftUI

/// How long you've studied: today, your streak, a year of days as a grid
/// of squares (like GitHub's), a chart, and what the time went to. Opened
/// from the timer in the library's toolbar, or a Study Time widget.
struct StudyTimeView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @AppStorage(StudyClock.timeoutKey) private var timeout = StudyClock.defaultTimeout
    @AppStorage(StudyClock.goalKey) private var goal = StudyClock.defaultGoal

    @State private var range: StudyRange?
    @State private var titles: [UUID: String] = [:]
    @State private var period = StudyPeriod.week
    @State private var selectedDay: Date?

    private var clock: StudyClock { .shared }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let range {
                        if range.seconds.allSatisfy({ $0 < 60 }) { EmptyStudyCard() }
                        StudyTiles(range: range, goal: goal)
                        card {
                            StudyYearGrid(range: range, goal: goal, selectedDay: $selectedDay)
                        }
                        card { chart(range) }
                        card { breakdown(range) }
                    } else {
                        ProgressView().padding(60)
                    }
                }
                .padding(20)
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Study Time")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        StudyTimeSettingsPage()
                    } label: {
                        Label("Study Time Settings", systemImage: "gearshape")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task(id: "\(clock.version)-\(timeout)") { reload() }
    }

    private func reload() {
        range = StudyHistory.load(days: StudyYearGrid.dayCount, timeout: timeout, context: modelContext)
        titles = StudyHistory.currentTitles(context: modelContext)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
    }

    // MARK: Chart

    private func chart(_ range: StudyRange) -> some View {
        let bars = period.bars(range)
        let total = period.total(range)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(period.title).font(.headline)
                    Text(period == .year ? "\(StudyTimeFormat.duration(total)) in all"
                                         : "\(StudyTimeFormat.duration(total)) · \(StudyTimeFormat.duration(total / period.days)) a day")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
                Picker("Period", selection: $period) {
                    ForEach(StudyPeriod.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            StudyBarChart(bars: bars, unit: period.unit, goal: period == .year ? nil : goal)
                .frame(height: 210)
        }
    }

    // MARK: Breakdown

    private func breakdown(_ range: StudyRange) -> some View {
        let selectedIndex = selectedDay.flatMap { range.index(of: $0) }
        let rows: [(item: StudyItem, seconds: Int)]
        let subtitle: String
        if let selectedIndex, let day = selectedDay {
            rows = range.items[selectedIndex]
                .map { (item: $0.key, seconds: $0.value) }
                .filter { $0.seconds >= 60 }
                .sorted { $0.seconds > $1.seconds }
            subtitle = day.formatted(.dateTime.weekday(.wide).month(.wide).day())
        } else {
            rows = range.items(lastDays: period.days)
            subtitle = period.title
        }
        let most = rows.first?.seconds ?? 1
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Where the Time Went").font(.headline)
                Spacer()
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            if rows.isEmpty {
                Text(selectedIndex == nil ? "Nothing yet." : "No study this day.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }
            ForEach(Array(rows.prefix(8).enumerated()), id: \.element.item) { index, row in
                breakdownRow(row.item, seconds: row.seconds, share: Double(row.seconds) / Double(most), color: Self.rowColors[index % Self.rowColors.count])
            }
        }
    }

    private static let rowColors: [Color] = [.green, .blue, .orange, .pink, .purple, .teal, .indigo, .brown]

    @ViewBuilder
    private func breakdownRow(_ item: StudyItem, seconds: Int, share: Double, color: Color) -> some View {
        let currentTitle = item.id.flatMap { titles[$0] }
        let isGone = item.kind != .pal && currentTitle == nil
        let row = HStack(spacing: 12) {
            Image(systemName: item.systemImage)
                .font(.callout)
                .foregroundStyle(color)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(currentTitle ?? item.title)
                        .lineLimit(1)
                        .foregroundStyle(isGone ? .secondary : .primary)
                    if isGone {
                        Text("Deleted").font(.caption).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Text(StudyTimeFormat.duration(seconds / 60))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Capsule()
                    .fill(Color.primary.opacity(0.07))
                    .frame(height: 6)
                    .overlay(alignment: .leading) {
                        GeometryReader { proxy in
                            Capsule().fill(color).frame(width: max(6, proxy.size.width * share))
                        }
                    }
            }
        }
        .contentShape(.rect)
        if let target = item.target, !isGone {
            Button {
                dismiss()
                AppNavigator.shared.open(target)
            } label: { row }
                .buttonStyle(.plain)
                .accessibilityHint("Opens it")
        } else {
            row
        }
    }
}

// MARK: Periods

enum StudyPeriod: String, CaseIterable, Identifiable {
    case week, month, year

    var id: String { rawValue }

    var label: String {
        switch self {
        case .week: "7 Days"
        case .month: "30 Days"
        case .year: "Year"
        }
    }

    var title: String {
        switch self {
        case .week: "Last 7 Days"
        case .month: "Last 30 Days"
        case .year: "Last 12 Months"
        }
    }

    var days: Int {
        switch self {
        case .week: 7
        case .month: 30
        case .year: 365
        }
    }

    var unit: Calendar.Component { self == .year ? .month : .day }

    func total(_ range: StudyRange) -> Int {
        guard self == .year else { return range.seconds.suffix(days).reduce(0, +) / 60 }
        return bars(range).reduce(0) { $0 + $1.minutes }
    }

    /// A bar a day, or a month for the year.
    func bars(_ range: StudyRange) -> [StudyDay] {
        let days = range.days
        guard self == .year else { return Array(days.suffix(self.days)) }
        // This month and the eleven before it.
        let calendar = Calendar.current
        let thisMonth = calendar.dateInterval(of: .month, for: .now)?.start ?? .now
        let first = calendar.date(byAdding: .month, value: -11, to: thisMonth) ?? thisMonth
        var months: [Date: Int] = [:]
        for day in days where day.day >= first {
            guard let month = calendar.dateInterval(of: .month, for: day.day)?.start else { continue }
            months[month, default: 0] += day.minutes
        }
        return months.map { StudyDay(day: $0.key, minutes: $0.value) }.sorted { $0.day < $1.day }
    }
}

// MARK: Tiles

private struct StudyTiles: View {
    let range: StudyRange
    let goal: Int

    var body: some View {
        let days = range.days
        let today = days.last?.minutes ?? 0
        let week = days.suffix(7).reduce(0) { $0 + $1.minutes }
        let streak = StudyDay.streak(of: days.map(\.minutes))
        let best = days.max { $0.minutes < $1.minutes }
        let longest = longestStreak(days.map(\.minutes))
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
            tile("Today", StudyTimeFormat.duration(today), systemImage: "timer", color: .green) {
                ProgressView(value: min(Double(today) / Double(max(goal, 1)), 1))
                    .tint(today >= goal ? .green : .accentColor)
                Text(today >= goal ? "Goal reached" : "\(Int(Double(today) / Double(max(goal, 1)) * 100))% of \(StudyTimeFormat.duration(goal))")
            }
            tile("Last 7 Days", StudyTimeFormat.duration(week), systemImage: "calendar", color: .blue) {
                Text("\(StudyTimeFormat.duration(week / 7)) a day")
            }
            tile("Streak", StudyTimeFormat.streak(streak), systemImage: "flame.fill", color: .orange) {
                Text("Longest: \(StudyTimeFormat.streak(longest))")
            }
            tile("Best Day", StudyTimeFormat.duration(best?.minutes ?? 0), systemImage: "trophy.fill", color: .yellow) {
                if let best, best.minutes > 0 {
                    Text(best.day.formatted(.dateTime.month(.abbreviated).day().year()))
                } else {
                    Text("Not yet")
                }
            }
        }
    }

    private func longestStreak(_ minutes: [Int]) -> Int {
        var longest = 0, current = 0
        for value in minutes {
            current = value > 0 ? current + 1 : 0
            longest = max(longest, current)
        }
        return longest
    }

    private func tile<Detail: View>(_ title: String, _ value: String, systemImage: String, color: Color, @ViewBuilder detail: () -> Detail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(color)
            Text(value)
                .font(.title.weight(.bold))
                .monospacedDigit()
                .contentTransition(.numericText())
            VStack(alignment: .leading, spacing: 6) { detail() }
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }
}

// MARK: Year grid

/// A square a day for the last year, a column a week, greener the closer
/// the day came to your goal. Tap a day to see it.
struct StudyYearGrid: View {
    let range: StudyRange
    let goal: Int
    @Binding var selectedDay: Date?

    /// 54 weeks, enough for a full year of columns whatever today is.
    static let dayCount = 378

    private static let cell: CGFloat = 13
    private static let gap: CGFloat = 3

    var body: some View {
        let weeks = makeWeeks()
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Last Year").font(.headline)
                Spacer()
                Text(caption)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            HStack(alignment: .top, spacing: 6) {
                weekdayLabels
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: Self.gap) {
                        ForEach(weeks.indices, id: \.self) { column in
                            VStack(spacing: Self.gap) {
                                monthLabel(weeks, column)
                                ForEach(0..<7, id: \.self) { row in
                                    if let day = weeks[column][row] {
                                        square(day)
                                    } else {
                                        Color.clear.frame(width: Self.cell, height: Self.cell)
                                    }
                                }
                            }
                        }
                    }
                }
                .defaultScrollAnchor(.trailing)
            }
            HStack(spacing: 4) {
                Text("Less")
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 3).fill(StudyHeat.color(level)).frame(width: 11, height: 11)
                }
                Text("More")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityHidden(true)
        }
    }

    private var caption: String {
        if let selectedDay, let index = range.index(of: selectedDay) {
            return "\(selectedDay.formatted(.dateTime.month(.abbreviated).day())): \(StudyTimeFormat.duration(range.minutes(index)))"
        }
        let hours = range.seconds.suffix(365).reduce(0, +) / 3600
        return hours == 1 ? "1 hour" : "\(hours) hours"
    }

    /// Columns of seven days, the first starting on the calendar's first
    /// weekday; nil where a day is in the future.
    private func makeWeeks() -> [[StudyDay?]] {
        let calendar = Calendar.current
        let days = range.days
        guard let today = days.last?.day else { return [] }
        let row = (calendar.component(.weekday, from: today) - calendar.firstWeekday + 7) % 7
        let shown = Array(days.suffix(52 * 7 + row + 1))
        var weeks: [[StudyDay?]] = stride(from: 0, to: shown.count, by: 7).map { start in
            Array(shown[start..<min(start + 7, shown.count)]).map(Optional.some)
        }
        if var last = weeks.popLast() {
            while last.count < 7 { last.append(nil) }
            weeks.append(last)
        }
        return weeks
    }

    private func monthLabel(_ weeks: [[StudyDay?]], _ column: Int) -> some View {
        let calendar = Calendar.current
        let month = (weeks[column].first??.day).map { calendar.component(.month, from: $0) }
        let previous = column > 0 ? (weeks[column - 1].first??.day).map { calendar.component(.month, from: $0) } : nil
        // Not over the last column or two, where it would run off the end.
        let shows = month != previous && column < weeks.count - 2
        return Color.clear
            .frame(width: Self.cell, height: 14)
            .overlay(alignment: .leading) {
                if shows, let day = weeks[column].first??.day {
                    Text(day.formatted(.dateTime.month(.abbreviated)))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
    }

    private var weekdayLabels: some View {
        let calendar = Calendar.current
        let symbols = calendar.shortWeekdaySymbols
        return VStack(alignment: .leading, spacing: Self.gap) {
            Color.clear.frame(height: 14)
            ForEach(0..<7, id: \.self) { row in
                Text(row % 2 == 1 ? symbols[(row + calendar.firstWeekday - 1) % 7] : "")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(height: Self.cell)
            }
        }
        .accessibilityHidden(true)
    }

    private func square(_ day: StudyDay) -> some View {
        let isSelected = selectedDay.map { Calendar.current.isDate($0, inSameDayAs: day.day) } ?? false
        let isToday = Calendar.current.isDateInToday(day.day)
        return RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(StudyHeat.color(StudyHeat.level(day.minutes, goal: goal)))
            .frame(width: Self.cell, height: Self.cell)
            .overlay {
                if isSelected || isToday {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(isSelected ? Color.primary : Color.accentColor, lineWidth: 1.5)
                }
            }
            .contentShape(.rect)
            .onTapGesture {
                withAnimation(.snappy) { selectedDay = isSelected ? nil : day.day }
            }
            .accessibilityElement()
            .accessibilityLabel(day.day.formatted(date: .complete, time: .omitted))
            .accessibilityValue(day.minutes > 0 ? StudyTimeFormat.duration(day.minutes) : "No study")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: Bar chart

struct StudyBarChart: View {
    let bars: [StudyDay]
    let unit: Calendar.Component
    /// A dashed line at the daily goal; nil for none.
    let goal: Int?

    @State private var selected: Date?

    var body: some View {
        let top = max(bars.map(\.minutes).max() ?? 0, goal ?? 0, 60)
        let step = Self.step(for: top)
        Chart {
            ForEach(bars) { bar in
                BarMark(x: .value("Day", bar.day, unit: unit), y: .value("Minutes", bar.minutes))
                    .foregroundStyle(isCurrent(bar) ? Color.accentColor : Color.green)
                    .cornerRadius(4)
                    .opacity(selectedBar == nil || selectedBar == bar ? 1 : 0.45)
            }
            if let goal {
                RuleMark(y: .value("Goal", goal))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .foregroundStyle(.orange)
                    .annotation(position: .top, alignment: .leading, spacing: 2) {
                        Text("Goal \(StudyTimeFormat.duration(goal))")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                    }
            }
            if let selectedBar {
                RuleMark(x: .value("Day", selectedBar.day, unit: unit))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        VStack(spacing: 2) {
                            Text(selectedBar.day.formatted(unit == .month ? .dateTime.month(.wide).year() : .dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(StudyTimeFormat.duration(selectedBar.minutes))
                                .font(.callout.weight(.semibold))
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.regularMaterial, in: .rect(cornerRadius: 10))
                    }
            }
        }
        .chartYScale(domain: 0...(Double(top) * 1.12))
        .chartYAxis {
            AxisMarks(position: .leading, values: Array(stride(from: 0, through: Int(Double(top) * 1.12), by: step))) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let minutes = value.as(Int.self) { Text(StudyTimeFormat.duration(minutes)) }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: xLabels) { value in
                AxisValueLabel(centered: true) {
                    if let date = value.as(Date.self) { Text(xLabel(date)) }
                }
            }
        }
        .chartXSelection(value: $selected)
        .animation(.snappy, value: bars)
    }

    /// Every bar for a week or a year; every seventh, back from today, for 30 days.
    private var xLabels: [Date] {
        guard unit == .day, bars.count > 7 else { return bars.map(\.day) }
        return bars.reversed().enumerated().filter { $0.offset % 7 == 0 }.map(\.element.day)
    }

    private func xLabel(_ date: Date) -> String {
        if unit == .month { return date.formatted(.dateTime.month(.narrow)) }
        if bars.count <= 7 { return date.formatted(.dateTime.weekday(.abbreviated)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    private var selectedBar: StudyDay? {
        guard let selected else { return nil }
        let calendar = Calendar.current
        return bars.first { calendar.isDate($0.day, equalTo: selected, toGranularity: unit) }
    }

    private func isCurrent(_ bar: StudyDay) -> Bool {
        Calendar.current.isDate(bar.day, equalTo: .now, toGranularity: unit)
    }

    /// Grid lines every half hour, hour or more, so there are a few.
    private static func step(for top: Int) -> Int {
        switch top {
        case ..<120: 30
        case ..<480: 60
        case ..<1200: 120
        case ..<6000: 600
        default: 1800
        }
    }
}

// MARK: Empty

private struct EmptyStudyCard: View {
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "timer")
                .font(.title2)
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 4) {
                Text("Your study time shows up here").font(.headline)
                Text("Open a notebook or PDF and start writing, reading or talking with your study pal. Memor counts the time you're active, and stops counting when you take a break.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.green.opacity(0.1), in: .rect(cornerRadius: 18))
    }
}

// MARK: Toolbar

/// Today's study time in the library's toolbar; opens Study Time.
struct StudyTimeButton: View {
    let action: () -> Void
    private var clock: StudyClock { .shared }

    var body: some View {
        let minutes = clock.todayMinutes
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "timer")
                Text(StudyTimeFormat.duration(minutes))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, 4)
        }
        .animation(.snappy, value: minutes)
        .accessibilityLabel("Study Time")
        .accessibilityValue("\(StudyTimeFormat.duration(minutes)) today")
    }
}
