import UIKit

/// The study pal checking in on her own, without being asked, at moments
/// that matter for learning:
/// - You finished a PDF page: you spent a while on it and turned to the
///   next one.
/// - You wrote for a while, then stopped: stuck, done with an exercise,
///   or thinking.
///
/// At such a moment she gets a note about it with what's on your screen,
/// and decides for herself: one thing that helps (a picture beside a hard
/// idea, a mark on a mistake, a quick question), said briefly, or nothing
/// at all. Staying quiet leaves no trace: nothing shows, nothing is said.
///
/// She holds back: never while you're talking to her or she's busy, not
/// within a few minutes of your last message, at least ten minutes apart
/// (four after one where she stayed quiet), and at most four an hour. Her
/// own changes to a page don't count as your writing. Off in Settings.
@MainActor
final class PalCheckIns {
    nonisolated static let isEnabledKey = "studyPal.checkIns"

    /// On unless turned off in Settings.
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: isEnabledKey) as? Bool ?? true
    }

    private static let tick: Duration = .seconds(5)
    /// The least time between two check-ins.
    private static let spacing: TimeInterval = 10 * 60
    /// …when she stayed quiet at the last one.
    private static let spacingAfterQuiet: TimeInterval = 4 * 60
    /// After you talked to her, she leaves you be this long.
    private static let afterTalking: TimeInterval = 3 * 60
    private static let maxPerHour = 4
    /// Time on a PDF page that counts as having read it.
    private static let readingTime: TimeInterval = 60
    /// Writing for this long, then stopping for this long, is a moment.
    private static let writingTime: TimeInterval = 45
    private static let pauseTime: TimeInterval = 75
    /// Changes to a page this soon after she worked on it are hers.
    private static let herChangesWindow: TimeInterval = 10

    /// What's going on on the page you're using.
    private struct Watch {
        let pageID: UUID
        var pageInView: Int?
        var pageSince: Date
        var contentVersion: Int
        /// The writing going on: when it started, when you last wrote, and
        /// in how many looks something changed.
        var writingStarted: Date?
        var lastWrote: Date?
        var writingLooks = 0

        mutating func forgetWriting() {
            writingStarted = nil
            lastWrote = nil
            writingLooks = 0
        }
    }

    private weak var pal: Pal?
    private var task: Task<Void, Never>?
    private var watch: Watch?
    /// When she checked in, in the last hour.
    private var recent: [Date] = []
    /// Her replies and page changes when she last checked in, to tell
    /// whether she stayed quiet.
    private var atLastCheckIn: (replies: Int, pageChanges: Int)?
    private var herPageChanges = 0
    private var herChangesUntil = Date.distantPast

    /// Starts watching, for as long as Memor runs.
    func start(for pal: Pal) {
        guard task == nil else { return }
        self.pal = pal
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.tick)
                self?.look()
            }
        }
    }

    private func look() {
        guard let pal else { return }
        let now = Date.now
        let brain = pal.brain
        if brain.isWorking || brain.pageChanges != herPageChanges {
            herPageChanges = brain.pageChanges
            herChangesUntil = now.addingTimeInterval(Self.herChangesWindow)
        }
        guard UIApplication.shared.applicationState == .active,
              let page = PalWorkspace.shared.focusedPage else {
            watch = nil
            return
        }
        guard var seen = watch, seen.pageID == page.palPageID else {
            watch = Watch(pageID: page.palPageID, pageInView: page.palPageInView, pageSince: now, contentVersion: page.palContentVersion)
            return
        }
        let name = PalWorkspace.shared.shortID(of: page)
        var moment: String?

        // A PDF page read, and the next one turned to.
        if let index = page.palPageInView, index != seen.pageInView {
            let time = now.timeIntervalSince(seen.pageSince)
            if let previous = seen.pageInView, index == previous + 1, time >= Self.readingTime {
                moment = "They just finished reading page \(previous + 1) of the PDF “\(page.palItemTitle)” (\(name)) after \(Self.duration(time)) on it, and turned to page \(index + 1). A good moment for one thing that helps page \(previous + 1) stick or makes it clearer: a picture beside something that's hard to picture, a highlight or short note on its key idea, or one quick question about it. Read the page with read_pages or look_at it if you need to. Or nothing, if it was easy going."
            }
            seen.pageInView = index
            seen.pageSince = now
            seen.forgetWriting()
        }

        // Writing, then a stop.
        let version = page.palContentVersion
        if version != seen.contentVersion {
            seen.contentVersion = version
            if now >= herChangesUntil {
                if let last = seen.lastWrote, now.timeIntervalSince(last) > Self.pauseTime { seen.forgetWriting() }
                if seen.writingStarted == nil { seen.writingStarted = now }
                seen.lastWrote = now
                seen.writingLooks += 1
            }
        } else if moment == nil, let started = seen.writingStarted, let last = seen.lastWrote,
                  now.timeIntervalSince(last) >= Self.pauseTime {
            if last.timeIntervalSince(started) >= Self.writingTime, seen.writingLooks >= 3 {
                moment = "They wrote on \(name) (\(page.palWhere)) for about \(Self.duration(last.timeIntervalSince(started))) and stopped \(Self.duration(now.timeIntervalSince(last))) ago. They may be stuck, have finished an exercise, or just be thinking. Look closely at what they just wrote (look_at): step in only if it's worth it, like a mistake, a missing step, a sign they're stuck, or a picture that would make it click."
            }
            seen.forgetWriting()
        }
        watch = seen

        if let moment { checkIn(moment, now: now, pal: pal) }
    }

    /// Lets her check in, if it's a good time.
    private func checkIn(_ moment: String, now: Date, pal: Pal) {
        guard Self.isEnabled, pal.isFreeToCheckIn,
              now.timeIntervalSince(pal.lastTalkedAt) >= Self.afterTalking else { return }
        recent.removeAll { now.timeIntervalSince($0) > 60 * 60 }
        guard recent.count < Self.maxPerHour else { return }
        if let last = recent.last {
            let wasQuiet = atLastCheckIn.map { $0.replies == pal.brain.finishedReplies && $0.pageChanges == pal.brain.pageChanges } ?? false
            guard now.timeIntervalSince(last) >= (wasQuiet ? Self.spacingAfterQuiet : Self.spacing) else { return }
        }
        recent.append(now)
        atLastCheckIn = (pal.brain.finishedReplies, pal.brain.pageChanges)
        pal.checkIn(moment)
    }

    /// "40 seconds", "about a minute", "6 minutes".
    private static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 50 { return "\(Int(seconds.rounded())) seconds" }
        if seconds < 90 { return "about a minute" }
        return "\(Int((seconds / 60).rounded())) minutes"
    }
}
