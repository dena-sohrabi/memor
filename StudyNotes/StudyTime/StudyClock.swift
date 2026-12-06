import Foundation
import os
import SwiftData
import UIKit
import WidgetKit

/// Counts the time you study, like WakaTime counts time coding.
///
/// Each thing you do in a notebook or PDF (a touch, a Pencil stroke, a
/// scroll, typing) or with your study pal (a message, a minute of a call)
/// is a beat, saved to today's `StudyLog`. Beats come at most every 15
/// seconds per thing, plus the last one before you stop, so a day of study
/// is a few kilobytes.
///
/// It saves every minute while you study and when Memor goes to the
/// background, and then writes the totals for the widgets. Other iPads'
/// study arrives through iCloud and shows up within five minutes, or when
/// Memor comes back to the front.
@MainActor
@Observable
final class StudyClock {
    static let shared = StudyClock()

    static let timeoutKey = "studyTime.timeout"
    static let goalKey = "studyTime.goal"
    static let timeouts = [1, 2, 5, 10, 15]
    static let goals = [30, 60, 90, 120, 180, 240, 300, 360]
    static let defaultTimeout = 5
    static let defaultGoal = 180

    /// Minutes without doing anything before the time stops counting.
    static var timeout: Int {
        let value = UserDefaults.standard.integer(forKey: timeoutKey)
        return value > 0 ? value : defaultTimeout
    }

    /// The daily goal, in minutes.
    static var goal: Int {
        let value = UserDefaults.standard.integer(forKey: goalKey)
        return value > 0 ? value : defaultGoal
    }

    /// Goes up whenever the numbers change; screens reload on it.
    private(set) var version = 0
    /// What the widgets show, also today's time in the library's toolbar.
    private(set) var snapshot: StudyTimeSnapshot?

    static let log = Logger(subsystem: "com.denasohrabi.memor", category: "study-time")

    /// The fewest seconds between two beats for the same thing.
    private static let spacing: TimeInterval = 15

    /// This iPad, so its logs are its own. The vendor ID, which (unlike a
    /// saved setting) isn't copied to a new iPad from a backup.
    let device: String
    @ObservationIgnored private var container: ModelContainer?
    @ObservationIgnored private var today: Today?
    @ObservationIgnored private var lastBeat: (date: Date, item: StudyItem)?
    /// A beat too soon after the last, kept in case it's the last one.
    @ObservationIgnored private var pending: (date: Date, item: StudyItem)?
    /// What you were last doing something in, for typing on a keyboard.
    @ObservationIgnored private var lastItem: StudyItem?
    /// The same three, for pages (see `StudyPageBeat`).
    @ObservationIgnored private var lastPageBeat: PageMoment?
    @ObservationIgnored private var pendingPage: PageMoment?
    @ObservationIgnored private var lastPage: (item: StudyItem, page: Int)?
    @ObservationIgnored private var titles: [OpenTarget: String] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var lastSettings: (timeout: Int, goal: Int)?

    /// Today's log for this iPad, being added to.
    private struct Today {
        var key: String
        var log: StudyLog
        var beats: [StudyBeat]
        var items: [StudyItem]
        var pageBeats: [StudyPageBeat] = []
        var hasChanges = false
    }

    private struct PageMoment {
        var date: Date
        var item: StudyItem
        var page: Int
    }

    private init() {
        device = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
    }

    /// Call once, at launch.
    func start(_ container: ModelContainer) {
        guard self.container == nil else { return }
        self.container = container
        #if DEBUG && targetEnvironment(simulator)
        StudyTimeDemo.seedIfNeeded(container, device: device)
        #endif
        lastSettings = (Self.timeout, Self.goal)
        let center = NotificationCenter.default
        _ = center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { StudyClock.shared.save() }
        }
        _ = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            // A new day, or study on another iPad, since Memor was last open.
            MainActor.assumeIsolated { StudyClock.shared.refresh() }
        }
        // The timeout or the goal changed, here or on another iPad.
        _ = center.addObserver(forName: UserDefaults.didChangeNotification, object: UserDefaults.standard, queue: .main) { _ in
            MainActor.assumeIsolated { StudyClock.shared.settingsMayHaveChanged() }
        }
        let timer = Timer(timeInterval: 20, repeats: true) { _ in
            MainActor.assumeIsolated { StudyClock.shared.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    // MARK: What counts

    /// You touched a window with `target` open (nil: the library, which
    /// doesn't count).
    func activity(in target: OpenTarget?) {
        guard let target = target.flatMap({ PracticeCenter.studyTarget(for: $0) }),
              let item = StudyItem(target, title: title(of: target)) else { return }
        record(item)
        if let page = Self.page(in: target) {
            lastPage = (item, page)
            recordPage(item, page: page)
        }
    }

    /// You typed on a keyboard, in whatever you last touched.
    func typed() {
        guard let lastItem, lastItem.kind != .pal else { return }
        record(lastItem)
        if let lastPage, lastPage.item == lastItem { recordPage(lastItem, page: lastPage.page) }
    }

    /// A page came into view: a notebook page opened, or a PDF turned to
    /// another page. The time from here goes to the new page, even before
    /// you touch it.
    func cameToPage(_ page: PalPage) {
        let target: OpenTarget = page.palKind == .pdf ? .pdf(page.palItemID) : .notebook(page.palItemID)
        guard let item = StudyItem(target, title: title(of: target)) else { return }
        let number = page.palPageNumber
        if let lastPage, lastPage.item == item, lastPage.page == number { return }
        lastPage = (item, number)
        recordPage(item, page: number)
    }

    /// The page you're on in `target`: the one in the window you're using,
    /// or else any open one of it.
    private static func page(in target: OpenTarget) -> Int? {
        let id: UUID
        switch target {
        case .notebook(let itemID), .pdf(let itemID): id = itemID
        case .practice: return nil
        }
        let workspace = PalWorkspace.shared
        if let focused = workspace.focusedPage, focused.palItemID == id { return focused.palPageNumber }
        return workspace.openPages.first { $0.palItemID == id }?.palPageNumber
    }

    /// You sent your study pal a message, by voice or in writing.
    func talkedToPal() {
        record(.pal, remembering: false)
    }

    private func title(of target: OpenTarget) -> String {
        if let title = titles[target] { return title }
        let context = container?.mainContext
        var title = "Untitled"
        switch target {
        case .notebook(let id):
            let descriptor = FetchDescriptor<Notebook>(predicate: #Predicate { $0.id == id })
            title = (try? context?.fetch(descriptor))?.first?.title ?? "Notebook"
        case .pdf(let id):
            let descriptor = FetchDescriptor<PDFItem>(predicate: #Predicate { $0.id == id })
            title = (try? context?.fetch(descriptor))?.first?.title ?? "PDF"
        case .practice:
            title = "Practice"
        }
        titles[target] = title
        return title
    }

    // MARK: Beats

    private func record(_ item: StudyItem, at date: Date = .now, remembering: Bool = true) {
        guard container != nil else { return }
        if remembering { lastItem = item }
        if let lastBeat, lastBeat.item == item, date >= lastBeat.date {
            let sinceLast = date.timeIntervalSince(lastBeat.date)
            if sinceLast < Self.spacing {
                pending = (date, item)
                return
            }
            // Within the shortest timeout, the gap counts whole either way:
            // the beat in between isn't needed.
            if sinceLast <= TimeInterval(StudyClock.timeouts[0] * 60), pending?.item == item {
                pending = nil
            }
        }
        addPending()
        add(item, at: date)
    }

    private func addPending() {
        guard let pending else { return }
        self.pending = nil
        if let lastBeat, pending.date <= lastBeat.date { return }
        add(pending.item, at: pending.date)
    }

    private func add(_ item: StudyItem, at date: Date) {
        guard var day = day(for: date), let index = Self.index(of: item, in: &day) else { return }
        day.beats.append(StudyBeat(time: UInt32(max(date.timeIntervalSince1970, 0)), item: UInt16(index)))
        day.hasChanges = true
        today = day
        lastBeat = (date, item)
    }

    /// Today's log, a new one after midnight.
    private func day(for date: Date) -> Today? {
        let key = Self.dayKey(date)
        if today?.key != key {
            save()
            today = openToday(key, date: date)
        }
        return today
    }

    /// `item`'s place in the day's list, added if it's new.
    private static func index(of item: StudyItem, in day: inout Today) -> Int? {
        let index: Int
        if let found = day.items.firstIndex(of: item) {
            index = found
        } else {
            day.items.append(item)
            index = day.items.count - 1
        }
        return index <= Int(UInt16.max) ? index : nil
    }

    /// A moment on a page: kept when it's another page than the last, or
    /// 15 seconds after it on the same page.
    private func recordPage(_ item: StudyItem, page: Int, at date: Date = .now) {
        guard container != nil, page > 0 else { return }
        if let last = lastPageBeat, last.item == item, last.page == page, date >= last.date,
           date.timeIntervalSince(last.date) < Self.spacing {
            pendingPage = PageMoment(date: date, item: item, page: page)
            return
        }
        addPendingPage()
        addPage(PageMoment(date: date, item: item, page: page))
    }

    private func addPendingPage() {
        guard let pendingPage else { return }
        self.pendingPage = nil
        if let lastPageBeat, pendingPage.date <= lastPageBeat.date { return }
        addPage(pendingPage)
    }

    private func addPage(_ moment: PageMoment) {
        guard var day = day(for: moment.date), let index = Self.index(of: moment.item, in: &day) else { return }
        day.pageBeats.append(StudyPageBeat(time: UInt32(max(moment.date.timeIntervalSince1970, 0)), item: UInt16(index),
                                           page: UInt16(clamping: moment.page)))
        day.hasChanges = true
        today = day
        lastPageBeat = moment
    }

    private func openToday(_ key: String, date: Date) -> Today? {
        guard let context = container?.mainContext else { return nil }
        let device = device
        let descriptor = FetchDescriptor<StudyLog>(predicate: #Predicate { $0.day == key && $0.device == device })
        if let log = try? context.fetch(descriptor).first {
            return Today(key: key, log: log, beats: log.decodedBeats, items: log.decodedItems, pageBeats: log.decodedPageBeats)
        }
        let log = StudyLog(day: key, dayStart: Calendar.current.startOfDay(for: date), device: device)
        context.insert(log)
        return Today(key: key, log: log, beats: [], items: [])
    }

    /// Puts the beats so far in today's log (without saving), so adding up
    /// includes them.
    func writeToLog() {
        addPending()
        addPendingPage()
        guard var day = today, day.hasChanges else { return }
        day.log.beats = StudyBeat.encode(day.beats)
        day.log.pageBeats = StudyPageBeat.encode(day.pageBeats)
        day.log.items = (try? JSONEncoder().encode(day.items)) ?? Data()
        day.log.updatedAt = .now
        day.hasChanges = false
        today = day
        isUnsaved = true
    }

    @ObservationIgnored private var isUnsaved = false

    /// Saves the beats so far, and updates the totals and the widgets.
    func save() {
        writeToLog()
        guard isUnsaved, let context = container?.mainContext else { return }
        isUnsaved = false
        lastSave = .now
        do {
            try context.save()
        } catch {
            Self.log.error("Couldn't save study time: \(String(describing: error), privacy: .public)")
        }
        refresh()
    }

    private func tick() {
        // A minute of a call with her is a minute of study.
        if Pal.shared.call.state == .live { talkedToPal() }
        if Date.now.timeIntervalSince(lastSave) >= 60 { save() }
        // Study on another iPad arrives from iCloud; midnight starts a new day.
        if Date.now.timeIntervalSince(lastRefresh) >= 300 { refresh() }
    }

    // MARK: Totals

    @ObservationIgnored private var lastRefresh = Date.distantPast

    /// Adds up the last 200 days for the toolbar and the widgets, and
    /// tells screens to reload.
    func refresh() {
        guard let context = container?.mainContext else { return }
        lastRefresh = .now
        let range = StudyHistory.load(days: 200, timeout: Self.timeout, context: context)
        let snapshot = range.snapshot(goal: Self.goal)
        version += 1
        guard snapshot != self.snapshot else { return }
        self.snapshot = snapshot
        snapshot.save()
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func settingsMayHaveChanged() {
        let now = (timeout: Self.timeout, goal: Self.goal)
        guard let last = lastSettings, last != now else { return }
        lastSettings = now
        refresh()
    }

    /// Today's minutes, for the toolbar.
    var todayMinutes: Int { snapshot?.minutes(on: .now) ?? 0 }

    // MARK: Days

    static func dayKey(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
