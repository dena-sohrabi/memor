import PencilKit
import UIKit

/// The study pal's hand. Ink she adds (handwriting, marks, sketches) is
/// written out on the page stroke by stroke, the way her pen moves, and
/// joins the page once it's all down, as one Undo step. So you watch her
/// write, the way a tutor writes on a board while talking.
///
/// Her strokes carry their own timing (`PalInk`'s pen knows when each
/// stroke starts and how fast it moves), and her hand plays it back,
/// faster than a real hand: in a lesson, about as long as the line she
/// says with it (`paceTarget`); otherwise quickly. Until the ink joins the
/// page, it's a picture of it over the canvas, uncovered along each stroke
/// as the pen goes, with the tip of her pen moving along it, so you see
/// where she's writing.
///
/// She has one hand: writing on any page waits for what she's writing
/// now. A page that closes, or a stopped answer, gets its ink at once
/// (`finish(on:)`, `finishAll()`).
@MainActor
final class PalHand {
    static let shared = PalHand()

    /// How long the next writing should take, set by a lesson for each
    /// step (the time it takes to say its line). Nil for her usual pace.
    var paceTarget: TimeInterval?
    /// Where the last ink she was given went, in its page's points.
    private(set) var lastBounds: CGRect?

    /// One piece of writing: its strokes, the page they go on, and what
    /// puts them there.
    @MainActor
    private final class Job {
        let strokes: [PKStroke]
        let canvas: PKCanvasView
        let commit: @MainActor () -> Void
        let pace: TimeInterval?
        var view: UIView?
        var timer: Task<Void, Never>?
        var isDone = false
        /// What to do when her pen starts on it (show it to them).
        var onStart: [@MainActor () -> Void] = []

        init(strokes: [PKStroke], canvas: PKCanvasView, pace: TimeInterval?, commit: @escaping @MainActor () -> Void) {
            self.strokes = strokes
            self.canvas = canvas
            self.pace = pace
            self.commit = commit
        }
    }

    private var jobs: [Job] = []
    /// What she's writing now.
    private var current: Job?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private init() {}

    /// She's writing, or has more to write.
    var isWriting: Bool { !jobs.isEmpty }

    /// You paused her: her pen stops where it is, mid-stroke, and nothing
    /// else she was given starts, until you resume.
    private(set) var isPaused = false

    func pause() {
        guard !isPaused else { return }
        isPaused = true
        if let view = current?.view {
            for layer in Self.animatedLayers(in: view.layer) { Self.freeze(layer) }
        }
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        if let view = current?.view {
            for layer in Self.animatedLayers(in: view.layer) { Self.thaw(layer) }
        }
        startNext()
    }

    /// Ink she's writing on `canvas`, or about to, that isn't on its page
    /// yet: what she puts next keeps clear of it too.
    func pendingStrokes(on canvas: PKCanvasView) -> [PKStroke] {
        jobs.filter { !$0.isDone && $0.canvas === canvas }.flatMap(\.strokes)
    }

    /// Writes `strokes` on `canvas` (in its drawing's coordinates), and
    /// then `commit` puts them on the page for good.
    func write(_ strokes: [PKStroke], on canvas: PKCanvasView, commit: @escaping @MainActor () -> Void) {
        guard !strokes.isEmpty else { return }
        lastBounds = strokes.map(\.renderBounds).reduce(CGRect.null) { $0.union($1) }
        let job = Job(strokes: strokes, canvas: canvas, pace: paceTarget, commit: commit)
        jobs.append(job)
        startNext()
    }

    /// Does `action` when her pen starts on the last writing she was given
    /// (to show it to them then, not while she's still writing something
    /// before it), or now if she's already on it, or done.
    func whenLastStarts(_ action: @escaping @MainActor () -> Void) {
        if let last = jobs.last, last !== current, !last.isDone {
            last.onStart.append(action)
        } else {
            action()
        }
    }

    /// Returns once everything she was given has been written.
    func finished() async {
        guard !jobs.isEmpty else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Puts everything she's writing on `canvas` on it now: the page is
    /// closing or being saved.
    func finish(on canvas: PKCanvasView) {
        for job in jobs where job.canvas === canvas { done(job) }
    }

    /// Puts everything she's writing on its page now: her answer stopped.
    func finishAll() {
        for job in jobs { done(job) }
    }

    // MARK: Writing

    private func start(_ job: Job) {
        let starting = job.onStart
        job.onStart = []
        for action in starting { action() }
        let canvas = job.canvas
        guard canvas.window != nil, let timeline = Timeline(job.strokes) else {
            done(job)
            return
        }
        let duration = Self.duration(for: timeline.total, pace: job.pace)
        let speed = duration / max(timeline.total, 0.001)
        guard let view = Self.writingView(for: job.strokes, on: canvas, timeline: timeline, speed: speed) else {
            done(job)
            return
        }
        job.view = view
        job.timer = Task { [weak self, weak job] in
            var end = ContinuousClock.now + .seconds(duration)
            var tick = ContinuousClock.now
            while ContinuousClock.now < end {
                try? await Task.sleep(for: .milliseconds(33))
                guard let job, !job.isDone else { return }
                // Paused: the time it stays paused is added on.
                let now = ContinuousClock.now
                if self?.isPaused == true { end += now - tick }
                tick = now
                // Left the screen (the page closed): it goes on at once.
                if canvas.window == nil { break }
                // Zooming while she writes: the writing stays on the page.
                let zoom = canvas.zoomScale
                if view.transform.a != zoom { view.transform = CGAffineTransform(scaleX: zoom, y: zoom) }
            }
            guard let job else { return }
            self?.done(job)
        }
    }

    /// The writing is down: it joins the page, and her next writing starts.
    private func done(_ job: Job) {
        guard !job.isDone else { return }
        job.isDone = true
        job.timer?.cancel()
        job.commit()
        if let view = job.view {
            // A moment for PencilKit to draw the real ink under it.
            Task {
                try? await Task.sleep(for: .milliseconds(120))
                view.removeFromSuperview()
            }
        }
        jobs.removeAll { $0 === job }
        if current === job { current = nil }
        startNext()
    }

    /// Starts the next writing, if her hand is free; with nothing left,
    /// whoever waited for her hears she's done.
    private func startNext() {
        guard current == nil else { return }
        guard let next = jobs.first else {
            let waiting = waiters
            waiters = []
            for waiter in waiting { waiter.resume() }
            return
        }
        // Paused: it starts once you resume.
        guard !isPaused else { return }
        current = next
        start(next)
    }

    /// How long writing takes, from how long it would take a real hand:
    /// usually three times quicker, a few seconds at most; in a lesson,
    /// the time asked for, but never slower than a hand nor so fast it's
    /// a blur.
    private static func duration(for natural: TimeInterval, pace: TimeInterval?) -> TimeInterval {
        var duration = natural / 3
        if let pace {
            duration = min(max(pace, natural / 8), natural / 1.5)
            return min(max(duration, 0.3), 14)
        }
        return min(max(duration, 0.3), 4)
    }

    // MARK: Timing

    /// When each stroke starts and how long it takes, as her pen wrote it
    /// (seconds from the first).
    private struct Timeline {
        var starts: [TimeInterval] = []
        var lengths: [TimeInterval] = []
        var total: TimeInterval = 0

        init?(_ strokes: [PKStroke]) {
            guard let first = strokes.map(\.path.creationDate).min() else { return nil }
            var previousEnd: TimeInterval = 0
            for stroke in strokes {
                let length = max(stroke.path.last?.timeOffset ?? 0, 0.02)
                var start = stroke.path.creationDate.timeIntervalSince(first)
                // Strokes from elsewhere (not her pen): one after another.
                if start < previousEnd - 0.001 || start > previousEnd + 2 { start = previousEnd + 0.06 }
                starts.append(start)
                lengths.append(length)
                previousEnd = start + length
            }
            total = previousEnd
        }
    }

    // MARK: Pausing

    /// The layers of the writing that move: each stroke's line in the
    /// mask, and the tip of her pen. Each is paused on its own, since a
    /// mask isn't counted as one of its layer's sublayers.
    private static func animatedLayers(in root: CALayer) -> [CALayer] {
        var found: [CALayer] = []
        func visit(_ layer: CALayer) {
            if !(layer.animationKeys() ?? []).isEmpty { found.append(layer) }
            layer.sublayers?.forEach(visit)
            if let mask = layer.mask { visit(mask) }
        }
        visit(root)
        return found
    }

    private static func freeze(_ layer: CALayer) {
        guard layer.speed != 0 else { return }
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        layer.speed = 0
        layer.timeOffset = now
    }

    private static func thaw(_ layer: CALayer) {
        guard layer.speed == 0 else { return }
        let pausedAt = layer.timeOffset
        layer.speed = 1
        layer.timeOffset = 0
        layer.beginTime = 0
        layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - pausedAt
    }

    // MARK: The writing on screen

    /// A picture of the finished ink over the canvas, uncovered along each
    /// stroke as her pen goes: a mask of the strokes' own lines, each drawn
    /// in at its own time and speed. Nil if it can't be drawn.
    private static func writingView(for strokes: [PKStroke], on canvas: PKCanvasView, timeline: Timeline, speed: Double) -> UIView? {
        let bounds = strokes.map(\.renderBounds).reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -2, dy: -2)
        guard !bounds.isNull, bounds.width > 0, bounds.height > 0, bounds.width.isFinite, bounds.height.isFinite else { return nil }

        // In the drawing's own coordinates, scaled with the canvas's zoom,
        // like the canvas's own layers.
        let container = UIView()
        container.isUserInteractionEnabled = false
        container.layer.anchorPoint = .zero
        container.bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        container.layer.position = .zero
        container.transform = CGAffineTransform(scaleX: canvas.zoomScale, y: canvas.zoomScale)
        canvas.addSubview(container)

        // Sharp at the size it shows on screen.
        let onScreen = container.convert(CGRect(x: 0, y: 0, width: 100, height: 100), to: nil).width / 100
        let displayScale = canvas.traitCollection.displayScale
        var scale = max(onScreen, 0.01) * displayScale
        scale = min(scale, 4_096 / max(bounds.width, bounds.height))
        var picture: UIImage?
        canvas.traitCollection.performAsCurrent {
            picture = PKDrawing(strokes: strokes).image(from: bounds, scale: max(scale, 0.05))
        }
        guard let cgImage = picture?.cgImage else {
            container.removeFromSuperview()
            return nil
        }
        let ink = CALayer()
        ink.frame = bounds
        ink.contents = cgImage
        ink.contentsGravity = .resize

        let mask = CALayer()
        mask.frame = ink.bounds
        let now = CACurrentMediaTime()
        for (index, stroke) in strokes.enumerated() {
            guard let shape = maskLine(for: stroke, offset: bounds.origin) else { continue }
            shape.layer.frame = mask.bounds
            let start = timeline.starts[index] * speed
            let length = timeline.lengths[index] * speed
            let writing = CAKeyframeAnimation(keyPath: "strokeEnd")
            writing.values = shape.progress.map { NSNumber(value: Double($0.done)) }
            writing.keyTimes = shape.progress.map { NSNumber(value: $0.time) }
            writing.calculationMode = .linear
            writing.beginTime = now + start
            writing.duration = max(length, 0.01)
            // Not drawn yet before its start; drawn in full after.
            writing.fillMode = .backwards
            shape.layer.strokeEnd = 1
            shape.layer.add(writing, forKey: "writing")
            mask.addSublayer(shape.layer)
        }
        ink.mask = mask
        container.layer.addSublayer(ink)
        if let tip = penTip(for: strokes, timeline: timeline, speed: speed, on: canvas, now: now) {
            container.layer.addSublayer(tip)
        }
        return container
    }

    /// The tip of her pen: a small dot of her ink that goes along each
    /// stroke as it's written, and through the air to the next, fading in
    /// as she starts and out as she lifts the pen at the end. In the
    /// drawing's coordinates. Nil for writing too quick to see it.
    private static func penTip(for strokes: [PKStroke], timeline: Timeline, speed: Double, on canvas: PKCanvasView, now: CFTimeInterval) -> CALayer? {
        let total = timeline.total * speed
        guard total > 0.25, let first = strokes.first else { return nil }
        // Enough points to move smoothly, not one per point of ink.
        let count = strokes.reduce(0) { $0 + $1.path.count }
        let every = max(count / 900, 1)
        var values: [NSValue] = []
        var times: [NSNumber] = []
        var widest: CGFloat = 1
        var last = 0.0
        for (index, stroke) in strokes.enumerated() {
            let points = Array(stroke.path)
            for (number, point) in points.enumerated() where number % every == 0 || number == points.count - 1 {
                widest = max(widest, point.size.width)
                let time = min(max((timeline.starts[index] + point.timeOffset) * speed / total, last), 1)
                values.append(NSValue(cgPoint: point.location.applying(stroke.transform)))
                times.append(NSNumber(value: time))
                last = time
            }
        }
        guard values.count > 1, let end = values.last?.cgPointValue else { return nil }
        times[0] = 0
        times[times.count - 1] = 1

        // A little wider than her line, and never too small to see.
        let size = max(widest * 1.7, 5 / max(canvas.zoomScale, 0.05))
        let style = canvas.traitCollection.userInterfaceStyle
        let color = style == .dark ? PKInkingTool.convertColor(first.ink.color, from: .light, to: .dark) : first.ink.color
        let tip = CALayer()
        tip.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        tip.cornerRadius = size / 2
        tip.backgroundColor = color.cgColor
        tip.shadowColor = color.cgColor
        tip.shadowOpacity = 0.45
        tip.shadowRadius = size * 0.6
        tip.shadowOffset = .zero
        tip.position = end
        tip.opacity = 0

        let moving = CAKeyframeAnimation(keyPath: "position")
        moving.values = values
        moving.keyTimes = times
        moving.calculationMode = .linear
        moving.beginTime = now
        moving.duration = total
        moving.fillMode = .both
        moving.isRemovedOnCompletion = false
        tip.add(moving, forKey: "moving")

        let showing = CAKeyframeAnimation(keyPath: "opacity")
        showing.values = [0, 0.9, 0.9, 0]
        showing.keyTimes = [0, NSNumber(value: min(0.12 / total, 0.25)), NSNumber(value: max(1 - 0.2 / total, 0.75)), 1]
        showing.beginTime = now
        showing.duration = total
        showing.fillMode = .both
        showing.isRemovedOnCompletion = false
        tip.add(showing, forKey: "showing")
        return tip
    }

    /// A line along a stroke, a little wider than its ink, for uncovering
    /// it; with how far along the line the pen is at each of its points
    /// (0 to 1) and when (0 to 1 of the stroke's time).
    private static func maskLine(for stroke: PKStroke, offset: CGPoint) -> (layer: CAShapeLayer, progress: [(done: CGFloat, time: Double)])? {
        let points = Array(stroke.path)
        guard let first = points.first else { return nil }
        let path = CGMutablePath()
        var lengths: [CGFloat] = [0]
        var widest: CGFloat = 1
        var previous = first.location.applying(stroke.transform)
        path.move(to: CGPoint(x: previous.x - offset.x, y: previous.y - offset.y))
        for point in points {
            widest = max(widest, point.size.width, point.size.height)
        }
        for point in points.dropFirst() {
            let location = point.location.applying(stroke.transform)
            path.addLine(to: CGPoint(x: location.x - offset.x, y: location.y - offset.y))
            lengths.append(lengths[lengths.count - 1] + hypot(location.x - previous.x, location.y - previous.y))
            previous = location
        }
        let total = lengths[lengths.count - 1]
        let duration = max(points.last?.timeOffset ?? 0, 0.0001)
        var progress: [(done: CGFloat, time: Double)] = []
        if total > 0.001, points.count > 1 {
            var lastTime = 0.0
            for (index, point) in points.enumerated() {
                // Times only go forward.
                let time = min(max(point.timeOffset / duration, lastTime), 1)
                progress.append((lengths[index] / total, time))
                lastTime = time
            }
            progress[0].time = 0
            progress[progress.count - 1].time = 1
        } else {
            // A dot: it's there at once.
            progress = [(0, 0), (1, 1)]
            path.addLine(to: CGPoint(x: previous.x - offset.x + 0.01, y: previous.y - offset.y))
        }
        let shape = CAShapeLayer()
        shape.path = path
        shape.fillColor = nil
        shape.strokeColor = UIColor.black.cgColor
        shape.lineWidth = widest * 1.6 + 2
        shape.lineCap = .round
        shape.lineJoin = .round
        return (shape, progress)
    }
}
