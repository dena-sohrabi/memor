import PencilKit
import Synchronization
import UIKit

/// Ink the study pal adds to a page: her handwriting and her marks. Undo
/// takes it off again, and Redo puts it back. (Strokes are found again by
/// their creation dates, which are hers alone.)
@MainActor
enum PalInkEditing {
    /// Her hand writes it out on the page (`PalHand`), and then it's added.
    static func add(_ strokes: [PKStroke], to canvas: PKCanvasView, actionName: String) {
        guard !strokes.isEmpty else { return }
        PalInkReading.noteHers(strokes)
        PalHand.shared.write(strokes, on: canvas) {
            commit(strokes, to: canvas, actionName: actionName)
        }
    }

    /// Adds the ink at once, as one Undo step.
    private static func commit(_ strokes: [PKStroke], to canvas: PKCanvasView, actionName: String) {
        guard !strokes.isEmpty else { return }
        var drawing = canvas.drawing
        drawing.strokes.append(contentsOf: strokes)
        canvas.drawing = drawing
        let dates = Set(strokes.map { $0.path.creationDate })
        let data = PKDrawing(strokes: strokes).dataRepresentation()
        canvas.undoManager?.registerUndo(withTarget: canvas) { canvas in
            MainActor.assumeIsolated { remove(dates, from: canvas, restoring: data, actionName: actionName) }
        }
        canvas.undoManager?.setActionName(actionName)
    }

    private static func remove(_ dates: Set<Date>, from canvas: PKCanvasView, restoring data: Data, actionName: String) {
        var drawing = canvas.drawing
        drawing.strokes.removeAll { dates.contains($0.path.creationDate) }
        canvas.drawing = drawing
        canvas.undoManager?.registerUndo(withTarget: canvas) { canvas in
            MainActor.assumeIsolated {
                guard let strokes = try? PKDrawing(data: data).strokes else { return }
                commit(strokes, to: canvas, actionName: actionName)
            }
        }
    }

    /// Changes the student's own ink (erasing or moving some of it). Undo
    /// puts the page's ink back as it was, and Redo makes the change again.
    static func replace(_ canvas: PKCanvasView, with drawing: PKDrawing, actionName: String) {
        let before = canvas.drawing.dataRepresentation()
        canvas.drawing = drawing
        canvas.undoManager?.registerUndo(withTarget: canvas) { canvas in
            MainActor.assumeIsolated {
                guard let earlier = try? PKDrawing(data: before) else { return }
                replace(canvas, with: earlier, actionName: actionName)
            }
        }
        canvas.undoManager?.setActionName(actionName)
    }
}

/// One stroke of ink, recognized again later: when it was drawn and where.
struct PalStrokeKey: Hashable {
    let date: Date
    let x: Int, y: Int, width: Int, height: Int

    init(_ stroke: PKStroke) {
        let bounds = stroke.renderBounds
        date = stroke.path.creationDate
        x = Int(bounds.minX.rounded())
        y = Int(bounds.minY.rounded())
        width = Int(bounds.width.rounded())
        height = Int(bounds.height.rounded())
    }
}

/// A handwritten word (or a piece of a drawing): strokes close together on
/// one line, with an id the study pal can point at ("h12").
struct PalInkGroup {
    let id: String
    let rect: CGRect
    /// Which handwritten line it's on, from 1, top to bottom.
    let line: Int
    let strokes: Set<PalStrokeKey>
}

/// The student's handwriting on one page, for the study pal: words she can
/// see with their ids, erase and move. The ids she was last shown are kept,
/// so she can act on them; they're made afresh each time she looks.
@MainActor
final class PalHandwriting {
    private var groups: [String: PalInkGroup] = [:]

    /// The words near `area` (or all of them), in reading order. Words are
    /// numbered across the whole page, so an id means the same word
    /// whichever part of the page she looks at.
    func list(_ drawing: PKDrawing, within area: CGRect?, limit: Int = .max) -> [PalInkGroup] {
        let all = PalInkReading.groups(in: drawing, limit: .max)
        groups = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let near = area.map { area in all.filter { $0.rect.intersects(area) } } ?? all
        return Array(near.prefix(limit))
    }

    /// The strokes of these words, and the ids she named that aren't known.
    private func keys(for ids: [String]) -> (keys: Set<PalStrokeKey>, unknown: [String]) {
        var keys = Set<PalStrokeKey>()
        var unknown: [String] = []
        for id in ids {
            let id = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let group = groups[id] { keys.formUnion(group.strokes) } else { unknown.append(id) }
        }
        return (keys, unknown)
    }

    /// Erases words by id, or every stroke that lies mostly inside `region`.
    func erase(ids: [String], region: CGRect?, on canvas: PKCanvasView) -> (result: String, isError: Bool) {
        let (keys, unknown) = keys(for: ids)
        var drawing = canvas.drawing
        let before = drawing.strokes.count
        drawing.strokes.removeAll { stroke in
            if keys.contains(PalStrokeKey(stroke)) { return true }
            guard let region else { return false }
            return Self.isMostlyInside(stroke.renderBounds, region)
        }
        let erased = before - drawing.strokes.count
        guard erased > 0 else {
            return (unknown.isEmpty ? "Nothing to erase there." : "Unknown ids \(unknown.joined(separator: ", ")): look again with look_at (label_handwriting true) for the current ids.", true)
        }
        PalInkEditing.replace(canvas, with: drawing, actionName: "Erase")
        var result = "Erased \(erased) stroke\(erased == 1 ? "" : "s"). They can undo this."
        if !unknown.isEmpty { result += " Unknown ids, not erased: \(unknown.joined(separator: ", "))." }
        return (result, false)
    }

    /// Moves words, together as a block, so the block's top-left corner
    /// ends up at `origin`.
    func move(ids: [String], to origin: CGPoint, on canvas: PKCanvasView) -> (result: String, isError: Bool) {
        let (keys, unknown) = keys(for: ids)
        guard !keys.isEmpty else {
            return ("Unknown ids \(unknown.joined(separator: ", ")): look again with look_at (label_handwriting true) for the current ids.", true)
        }
        var drawing = canvas.drawing
        let chosen = drawing.strokes.indices.filter { keys.contains(PalStrokeKey(drawing.strokes[$0])) }
        guard !chosen.isEmpty else { return ("Those words aren't on the page anymore. Look again for the current ids.", true) }
        let block = chosen.map { drawing.strokes[$0].renderBounds }.reduce(CGRect.null) { $0.union($1) }
        let shift = CGAffineTransform(translationX: origin.x - block.minX, y: origin.y - block.minY)
        for index in chosen {
            drawing.strokes[index].transform = drawing.strokes[index].transform.concatenating(shift)
        }
        PalInkEditing.replace(canvas, with: drawing, actionName: "Move Writing")
        // The moved words keep their ids, at their new place.
        for id in ids.map({ $0.lowercased() }) {
            guard let group = groups[id] else { continue }
            let moved = Set(drawing.strokes.filter { stroke in
                group.strokes.contains { $0.date == stroke.path.creationDate }
            }.map(PalStrokeKey.init))
            groups[id] = PalInkGroup(id: id, rect: group.rect.applying(shift), line: group.line, strokes: moved)
        }
        var result = "Moved it: its top-left corner is now at x \(Int(origin.x)), y \(Int(origin.y)). They can undo this."
        if !unknown.isEmpty { result += " Unknown ids, not moved: \(unknown.joined(separator: ", "))." }
        return (result, false)
    }

    /// Colors words by id, or the writing lying mostly inside `region`
    /// (not highlighter), whoever wrote it.
    func recolor(ids: [String], region: CGRect?, to color: UIColor, on canvas: PKCanvasView) -> (result: String, isError: Bool) {
        let (keys, unknown) = keys(for: ids)
        var drawing = canvas.drawing
        var changed = 0
        for index in drawing.strokes.indices {
            let stroke = drawing.strokes[index]
            let named = keys.contains(PalStrokeKey(stroke))
            let inRegion = region.map { stroke.ink.inkType != .marker && Self.isMostlyInside(stroke.renderBounds, $0) } ?? false
            guard named || inRegion else { continue }
            drawing.strokes[index].ink = PKInk(stroke.ink.inkType, color: color)
            changed += 1
        }
        guard changed > 0 else {
            if !unknown.isEmpty {
                return ("Unknown ids \(unknown.joined(separator: ", ")): look again with look_at (label_handwriting true) for the current ids.", true)
            }
            return ("No writing there to color. Check where it is with get_page_items or look_at.", true)
        }
        PalInkEditing.replace(canvas, with: drawing, actionName: "Color")
        var result = "Colored \(changed) stroke\(changed == 1 ? "" : "s"). They can undo this."
        if !unknown.isEmpty { result += " Unknown ids, not colored: \(unknown.joined(separator: ", "))." }
        return (result, false)
    }

    private static func isMostlyInside(_ bounds: CGRect, _ region: CGRect) -> Bool {
        let inside = bounds.intersection(region)
        guard !inside.isNull, bounds.width * bounds.height > 0 else { return region.contains(bounds) }
        return inside.width * inside.height >= bounds.width * bounds.height * 0.7
    }
}

/// What the study pal works out from the ink on a page.
enum PalInkReading {
    /// The creation dates of the ink she's put on pages since the app
    /// opened, so how the student writes is read from their ink alone, not
    /// her red marks and bigger writing. Only for this run: her strokes
    /// carry no mark of their own that's saved with the page.
    private static let hers = Mutex<Set<Date>>([])

    /// Remembers ink as hers (`PalInkEditing.add`).
    static func noteHers(_ strokes: [PKStroke]) {
        let dates = strokes.map { $0.path.creationDate }
        hers.withLock { $0.formUnion(dates) }
    }

    /// How the student writes: so her handwriting comes out the same size
    /// and color, with a pen as thick.
    struct Style {
        var letterHeight: CGFloat
        var color: UIColor
        var penWidth: CGFloat
    }

    /// Handwritten lines, as boxes in page points, top to bottom: strokes
    /// side by side at about the same height make one line.
    static func lines(in drawing: PKDrawing, within area: CGRect? = nil, limit: Int = .max) -> [CGRect] {
        var boxes = drawing.strokes
            .filter { $0.ink.inkType != .marker }
            .map(\.renderBounds)
            .filter { !$0.isNull && !$0.isEmpty && $0.width < 2_000 && $0.height < 600 }
        if let area { boxes = boxes.filter { $0.intersects(area) } }
        boxes.sort { $0.midY < $1.midY }

        var lines: [CGRect] = []
        for box in boxes {
            // The line it fits on: overlapping it well in height, and near it across.
            if let index = lines.lastIndex(where: { line in
                let overlap = min(line.maxY, box.maxY) - max(line.minY, box.minY)
                let gap = max(box.minX - line.maxX, line.minX - box.maxX, 0)
                return overlap >= min(line.height, box.height) * 0.4 && gap < max(line.height, box.height) * 2.5
            }) {
                lines[index] = lines[index].union(box)
            } else {
                lines.append(box)
            }
        }
        return Array(lines.sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }.prefix(limit))
    }

    /// Handwritten words, in reading order with ids h1, h2…: strokes on
    /// one line with only a small gap between them. A word in any script
    /// (English or Farsi) comes out as its own group, so a definition
    /// beside a word is separate from the word.
    static func groups(in drawing: PKDrawing, within area: CGRect? = nil, limit: Int = 200) -> [PalInkGroup] {
        var strokes = drawing.strokes
            .filter { $0.ink.inkType != .marker }
            .map { (bounds: $0.renderBounds, key: PalStrokeKey($0)) }
            .filter { !$0.bounds.isNull && !$0.bounds.isEmpty && $0.bounds.width < 2_000 && $0.bounds.height < 600 }
        if let area { strokes = strokes.filter { $0.bounds.intersects(area) } }
        strokes.sort { $0.bounds.midY < $1.bounds.midY }

        // Lines first, as above, keeping which strokes are on each.
        var lines: [(rect: CGRect, members: [Int])] = []
        for (index, stroke) in strokes.enumerated() {
            let box = stroke.bounds
            if let line = lines.lastIndex(where: { line in
                let overlap = min(line.rect.maxY, box.maxY) - max(line.rect.minY, box.minY)
                let gap = max(box.minX - line.rect.maxX, line.rect.minX - box.maxX, 0)
                return overlap >= min(line.rect.height, box.height) * 0.4 && gap < max(line.rect.height, box.height) * 2.5
            }) {
                lines[line].rect = lines[line].rect.union(box)
                lines[line].members.append(index)
            } else {
                lines.append((box, [index]))
            }
        }
        lines.sort { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }

        // Then words on each line: a gap wider than about a third of the
        // line's height starts a new one.
        var groups: [PalInkGroup] = []
        for (lineNumber, line) in lines.enumerated() {
            let members = line.members.sorted { strokes[$0].bounds.minX < strokes[$1].bounds.minX }
            let wordGap = max(line.rect.height * 0.35, 4)
            var word: (rect: CGRect, keys: Set<PalStrokeKey>)?
            func finish() {
                guard let done = word else { return }
                groups.append(PalInkGroup(id: "h\(groups.count + 1)", rect: done.rect, line: lineNumber + 1, strokes: done.keys))
                word = nil
            }
            for index in members {
                let box = strokes[index].bounds
                if let current = word, box.minX - current.rect.maxX <= wordGap {
                    word = (current.rect.union(box), current.keys.union([strokes[index].key]))
                } else {
                    finish()
                    word = (box, [strokes[index].key])
                }
            }
            finish()
            if groups.count >= limit { break }
        }
        return Array(groups.prefix(limit))
    }

    /// The size, color and pen of the student's handwriting, from their
    /// recent strokes (not hers). `fallbackHeight` when there's no
    /// handwriting yet.
    static func style(of drawing: PKDrawing, fallbackHeight: CGFloat) -> Style {
        let mine = hers.withLock { $0 }
        let drawing = mine.isEmpty ? drawing : PKDrawing(strokes: drawing.strokes.filter { !mine.contains($0.path.creationDate) })
        let recent = drawing.strokes.suffix(200).filter { $0.ink.inkType != .marker }
        var colors: [String: (color: UIColor, count: Int)] = [:]
        var widths: [CGFloat] = []
        for stroke in recent {
            let key = colorKey(stroke.ink.color)
            colors[key] = (stroke.ink.color, (colors[key]?.count ?? 0) + 1)
            // Stored as PencilKit point sizes: the width it draws is what counts.
            if let point = stroke.path.first { widths.append(PalInk.drawnWidth(ofPointSize: point.size.width, ink: stroke.ink.inkType)) }
        }
        var color = colors.values.max { $0.count < $1.count }?.color ?? .black
        // A pale pen would be hard to read.
        if lightness(of: color) > 0.8 { color = .black }
        let heights = lines(in: drawing).map(\.height).sorted()
        // A line's box runs from the tallest letter to the lowest tail;
        // a capital letter is about two thirds of it.
        let letterHeight = heights.isEmpty ? fallbackHeight : heights[heights.count / 2] * 0.62
        let penWidth = widths.isEmpty ? 1.8 : widths.sorted()[widths.count / 2]
        return Style(
            letterHeight: min(max(letterHeight, 10), 80),
            color: color,
            penWidth: min(max(penWidth, 0.6), 8)
        )
    }

    /// How thick her pen is for writing `letterHeight` tall, as the line it
    /// draws: a fine pen, about a thirteenth of the letters' height (2
    /// points on 24-point letters), leaning a little toward theirs, the same
    /// weight every time. Never thinner than `minimum` (what reads easily
    /// on screen at this zoom: small writing, tucked between a book's
    /// lines or beside a small picture, is where it faded away), up to a
    /// fifth of the letters, where it would start to clot. Bold is a third
    /// thicker: a heading, or the one word that matters.
    static func penWidth(_ style: Style, letterHeight: CGFloat, bold: Bool, minimum: CGFloat = 1.2) -> CGFloat {
        // Theirs, for writing this size, pulled most of the way to her own
        // weight, so a thick or fine pen of theirs doesn't make hers
        // heavy one day and faint the next.
        let theirs = style.penWidth * letterHeight / max(style.letterHeight, 1)
        let usual = letterHeight * 0.075
        var pen = min(max(usual + (theirs - usual) * 0.25, letterHeight * 0.062), letterHeight * 0.085)
        var least = minimum
        if bold {
            pen = min(pen * 1.35, letterHeight * 0.13)
            least *= 1.25
        }
        return max(pen, min(least, letterHeight * 0.2))
    }

    /// The lightest her ink may be (see `lightness`): about as light as a
    /// clear mid blue, still easy to read on white paper.
    private static let readableLightness: CGFloat = 0.42

    /// Her ink, dark enough to read on white paper. A pale pen (like a
    /// light sky blue) keeps its hue but gets deeper and richer; a pale
    /// gray becomes a dark one. Darker colors stay as they are.
    static func readable(_ color: UIColor) -> UIColor {
        guard lightness(of: color) > readableLightness else { return color }
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        guard color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else {
            return UIColor(white: 0.2, alpha: 1)
        }
        guard saturation > 0.12 else { return UIColor(white: 0.2, alpha: 1) }
        let richer = min(max(saturation, 0.7), 1)
        var level = brightness
        var deeper = UIColor(hue: hue, saturation: richer, brightness: level, alpha: 1)
        while lightness(of: deeper) > readableLightness, level > 0.25 {
            level -= 0.03
            deeper = UIColor(hue: hue, saturation: richer, brightness: level, alpha: 1)
        }
        return deeper
    }

    private static func colorKey(_ color: UIColor) -> String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return String(format: "%.2f %.2f %.2f", red, green, blue)
    }

    static func lightness(of color: UIColor) -> CGFloat {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue
    }
}

extension PalInk.Sketch {
    /// The drawing with `labels` in her handwriting, written the way she
    /// writes on this page (`style`): a little smaller than her notes (and
    /// smaller still on a small drawing), in the drawing's `color` made easy
    /// to read, clear of what's on the page (`strokes` and `boxes`). Never
    /// much smaller than `readable`, the size that reads easily on screen,
    /// even a label she gave a small size (a small note beside a small
    /// picture came out too tiny to see).
    func labelled(_ labels: [PalInk.SketchLabel], style: PalInkReading.Style, color: UIColor, readable: CGFloat, clearOf strokes: [PKStroke], boxes: [CGRect]) -> PalInk.Sketch {
        guard !labels.isEmpty else { return self }
        let letterHeight = max(min(style.letterHeight * 0.85, max(scale * 4.5, 8)), readable * 0.85)
        let area = (self.strokes.isEmpty ? CGRect(origin: origin, size: CGSize(width: scale * 100, height: scale * 100)) : bounds)
            .insetBy(dx: -letterHeight * 12, dy: -letterHeight * 8)
        let clearance = PalClearance(strokes: strokes, boxes: boxes, near: area)
        return labelled(labels, letterHeight: letterHeight, smallest: readable * 0.85, color: PalInkReading.readable(color), penWidth: {
            PalInkReading.penWidth(style, letterHeight: $0, bold: false, minimum: readable * 0.11)
        }, clearance: clearance)
    }
}

/// Pictures of a notebook page for the study pal: an area of it with its
/// ink, pictures and typed notes on plain paper.
@MainActor
enum PalRender {
    /// The longest side she gets, in pixels.
    static let maxPixels: CGFloat = 1_568

    /// Draws a numbered box around each handwritten word (`labels`, in page
    /// points), so she can point at words by their ids. The context is in
    /// pixels; `area` and `scale` say how page points map to them.
    static func drawLabels(_ labels: [PalInkGroup], area: CGRect, scale: CGFloat, in context: CGContext) {
        let color = UIColor(red: 0.93, green: 0.18, blue: 0.48, alpha: 1)
        let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .bold)
        for group in labels where group.rect.intersects(area) {
            let box = CGRect(
                x: (group.rect.minX - area.minX) * scale,
                y: (group.rect.minY - area.minY) * scale,
                width: group.rect.width * scale,
                height: group.rect.height * scale
            ).insetBy(dx: -2, dy: -2)
            context.setStrokeColor(color.withAlphaComponent(0.8).cgColor)
            context.setLineWidth(1.5)
            context.stroke(box)
            let text = NSAttributedString(string: group.id, attributes: [.font: font, .foregroundColor: UIColor.white])
            let size = text.size()
            let tag = CGRect(x: box.minX, y: max(box.minY - size.height - 3, 0), width: size.width + 6, height: size.height + 2)
            context.setFillColor(color.cgColor)
            context.fill(tag)
            text.draw(at: CGPoint(x: tag.minX + 3, y: tag.minY + 1))
        }
    }

    static func notebook(
        area: CGRect,
        drawing: PKDrawing,
        textBoxes: [(frame: CGRect, text: NSAttributedString)],
        images: [(frame: CGRect, image: UIImage)],
        labels: [PalInkGroup] = []
    ) -> (image: Data, size: CGSize)? {
        guard area.width > 0, area.height > 0 else { return nil }
        let scale = min(maxPixels / max(area.width, area.height), 3)
        let size = CGSize(width: (area.width * scale).rounded(), height: (area.height * scale).rounded())
        var inkImage: UIImage?
        if drawing.strokes.contains(where: { $0.renderBounds.intersects(area) }) {
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                inkImage = drawing.image(from: area, scale: scale)
            }
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let picture = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let cg = context.cgContext
            cg.saveGState()
            cg.scaleBy(x: scale, y: scale)
            cg.translateBy(x: -area.minX, y: -area.minY)
            for image in images where image.frame.intersects(area) { image.image.draw(in: image.frame) }
            inkImage?.draw(in: area)
            for box in textBoxes where box.frame.intersects(area) {
                box.text.draw(with: box.frame.insetBy(dx: 6, dy: 8), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            }
            cg.restoreGState()
            drawLabels(labels, area: area, scale: scale, in: cg)
        }
        guard let data = picture.jpegData(compressionQuality: 0.8) else { return nil }
        return (data, size)
    }
}

/// Following the study pal as she works: how far to scroll to show what
/// she's writing.
enum PalFollow {
    /// How far to move the view (in the coordinates of `view`, the part of
    /// the screen that's comfortable to read) so `target` is in it: none if
    /// it already is. Going down the page, it comes to about a third of the
    /// way down, leaving room for what she writes next; taller than the
    /// view, its top shows.
    static func shift(toShow target: CGRect, in view: CGRect) -> CGPoint {
        guard !target.isNull, target.minX.isFinite, target.minY.isFinite, view.width > 40, view.height > 40 else { return .zero }
        var shift = CGPoint.zero
        if target.minY < view.minY || target.maxY > view.maxY {
            let top = view.minY + min(view.height * 0.3, max(view.height - target.height, 0))
            shift.y = target.minY - top
        }
        if target.width > view.width || target.minX < view.minX {
            shift.x = target.minX - view.minX
        } else if target.maxX > view.maxX {
            shift.x = target.maxX - view.maxX
        }
        return shift
    }
}

/// What's already on a page around an area, so new writing can keep clear
/// of it: ink as points along its strokes (so a long curve only takes the
/// space its line runs through, not its whole box), and typed notes,
/// pictures and print as boxes.
struct PalClearance {
    private var points: [CGPoint] = []
    private var boxes: [CGRect] = []

    init() {}

    /// What's in `area`: `strokes`' ink, and `boxes`.
    init(strokes: [PKStroke], boxes: [CGRect], near area: CGRect) {
        add(strokes, near: area)
        self.boxes = boxes.filter { !$0.isNull && !$0.isEmpty && $0.intersects(area) }
    }

    mutating func add(_ strokes: [PKStroke], near area: CGRect = .infinite) {
        for stroke in strokes where stroke.renderBounds.intersects(area) {
            for point in stroke.path.interpolatedPoints(by: .distance(2)) {
                let location = point.location.applying(stroke.transform)
                if area.contains(location) { points.append(location) }
            }
        }
    }

    mutating func add(_ box: CGRect) {
        guard !box.isNull, !box.isEmpty else { return }
        boxes.append(box)
    }

    /// The place for `rect` nearest to it that nothing covers, moving it in
    /// steps of `step` up to `rings` steps away; the least covered place if
    /// none is clear. `rect` itself if it's clear. `margin` is room kept
    /// around it.
    func clearSpot(for rect: CGRect, step: CGFloat, rings: Int, margin: CGFloat = 0) -> CGRect {
        guard step > 0, step.isFinite, rings > 0 else { return rect }
        let reach = step * CGFloat(rings) + margin
        let around = rect.insetBy(dx: -reach, dy: -reach)
        let nearPoints = points.filter { around.contains($0) }
        let nearBoxes = boxes.filter { $0.intersects(around) }
        func cost(_ candidate: CGRect) -> CGFloat {
            let room = candidate.insetBy(dx: -margin, dy: -margin)
            var cost: CGFloat = 0
            for point in nearPoints where room.contains(point) { cost += 1 }
            for box in nearBoxes {
                let overlap = box.intersection(room)
                // About as much as the ink of a line across it.
                if !overlap.isNull { cost += overlap.width * overlap.height / 4 }
            }
            return cost
        }
        var best = (rect: rect, cost: cost(rect))
        guard best.cost > 0 else { return rect }
        for ring in 1...rings {
            var clear: (rect: CGRect, distance: CGFloat)?
            for row in -ring...ring {
                for column in -ring...ring where max(abs(row), abs(column)) == ring {
                    let dx = CGFloat(column) * step, dy = CGFloat(row) * step
                    let candidate = rect.offsetBy(dx: dx, dy: dy)
                    let covered = cost(candidate)
                    if covered == 0 {
                        let distance = hypot(dx, dy)
                        if distance < clear?.distance ?? .infinity { clear = (candidate, distance) }
                    } else if covered < best.cost {
                        best = (candidate, covered)
                    }
                }
            }
            if let clear { return clear.rect }
        }
        return best.rect
    }

    /// `rect` moved only across, within `span` (x), to the nearest place
    /// nothing covers, in steps of `step`; on a tie, the left one first
    /// when `leftFirst` (Persian goes on to the left). `rect` itself if
    /// it's clear; nil when no place along the span is. `margin` is room
    /// kept around it.
    func clearAcross(_ rect: CGRect, within span: ClosedRange<CGFloat>, step: CGFloat, margin: CGFloat = 0, leftFirst: Bool = false) -> CGRect? {
        let row = CGRect(x: span.lowerBound - margin, y: rect.minY - margin,
                         width: span.upperBound - span.lowerBound + margin * 2, height: rect.height + margin * 2)
        let nearPoints = points.filter { row.contains($0) }
        let nearBoxes = boxes.filter { $0.intersects(row) }
        func isClear(_ candidate: CGRect) -> Bool {
            let room = candidate.insetBy(dx: -margin, dy: -margin)
            return !nearPoints.contains { room.contains($0) } && !nearBoxes.contains { $0.intersects(room) }
        }
        if isClear(rect) { return rect }
        let lowest = span.lowerBound, highest = span.upperBound - rect.width
        guard step > 0, step.isFinite, highest >= lowest else { return nil }
        var distance = step
        while rect.minX - distance >= lowest - 0.5 || rect.minX + distance <= highest + 0.5 {
            for dx in leftFirst ? [-distance, distance] : [distance, -distance] {
                let x = rect.minX + dx
                guard x >= lowest - 0.5, x <= highest + 0.5 else { continue }
                let candidate = rect.offsetBy(dx: dx, dy: 0)
                if isClear(candidate) { return candidate }
            }
            distance += step
        }
        return nil
    }
}

/// A free spot on a page for something new: as close as it can to where
/// it's wanted, on screen, covering nothing that's there.
enum PalSpot {
    /// The top-left corner for something of `size`. `taken` is everything
    /// on the page; `preferred` where it would ideally go. `allowed`, when
    /// given, says where things may go at all (on a notebook's paper sheets
    /// in Pages mode). With `prefersScreen` off (a lesson going down the
    /// page, which the view follows), a spot off screen is as good as one on it.
    static func find(for size: CGSize, preferred: CGPoint, visible: CGRect, taken: [CGRect], below fallbackY: CGFloat, prefersScreen: Bool = true, allowed: ((CGRect) -> Bool)? = nil) -> CGPoint {
        search(for: size, preferred: preferred, visible: visible, taken: taken, prefersScreen: prefersScreen, allowed: allowed)?.origin
            ?? CGPoint(x: preferred.x, y: fallbackY + 40)
    }

    /// The clear spot `find` would pick, with how far it is from the
    /// preferred one (more when it's off screen and the screen matters), or
    /// nil when nothing's clear.
    static func search(for size: CGSize, preferred: CGPoint, visible: CGRect, taken: [CGRect], prefersScreen: Bool = true, allowed: ((CGRect) -> Bool)? = nil) -> (origin: CGPoint, cost: CGFloat)? {
        let blocked = taken.filter { !$0.isNull && !$0.isEmpty }.map { $0.insetBy(dx: -16, dy: -16) }
        let onScreen = visible.insetBy(dx: 12, dy: 12)
        // Spots on a grid around the preferred one, up to a screen and a
        // half away, cheapest first. Spots on screen win over closer ones off it.
        let step = max(16, max(visible.width, visible.height) / 70)
        let reach = Int((max(visible.width, visible.height) * 1.5 / step).rounded(.up))
        var candidates: [(origin: CGPoint, cost: CGFloat)] = []
        candidates.reserveCapacity((2 * reach + 1) * (2 * reach + 1))
        for row in -reach...reach {
            for column in -reach...reach {
                let origin = CGPoint(x: preferred.x + CGFloat(column) * step, y: preferred.y + CGFloat(row) * step)
                // Right of or below the preferred spot reads more naturally than above or left.
                var cost = hypot(origin.x - preferred.x, origin.y - preferred.y)
                if origin.x < preferred.x - 1 { cost *= 1.4 }
                if origin.y < preferred.y - 1 { cost *= 1.2 }
                if prefersScreen, !onScreen.contains(CGRect(origin: origin, size: size)) { cost += 1_500 }
                candidates.append((origin, cost))
            }
        }
        candidates.sort { $0.cost < $1.cost }
        return candidates.first { candidate in
            let frame = CGRect(origin: candidate.origin, size: size)
            if let allowed, !allowed(frame) { return false }
            return !blocked.contains { $0.intersects(frame) }
        }
    }

    /// Of some sizes for the same thing (writing wrapped wider or
    /// narrower, widest first), the widest that has a clear spot about as
    /// near the preferred one (`preferred(size)`) as the best of them,
    /// within `slack` points, and on screen when that matters. Nil when
    /// none has a clear spot.
    static func widest(of sizes: [CGSize], preferred: (CGSize) -> CGPoint, visible: CGRect, taken: [CGRect], slack: CGFloat, prefersScreen: Bool = true, allowed: ((CGRect) -> Bool)? = nil) -> (index: Int, origin: CGPoint)? {
        var found: [(origin: CGPoint, cost: CGFloat)?] = []
        for size in sizes {
            let spot = search(for: size, preferred: preferred(size), visible: visible, taken: taken, prefersScreen: prefersScreen, allowed: allowed)
            // Nothing narrower can be nearer than right where it belongs.
            if let spot, spot.cost <= slack { return (found.count, spot.origin) }
            found.append(spot)
        }
        guard let best = found.compactMap({ $0?.cost }).min() else { return nil }
        for (index, spot) in found.enumerated() {
            if let spot, spot.cost <= best + slack { return (index, spot.origin) }
        }
        return nil
    }
}

/// How wide a line of the study pal's handwriting may run before it wraps.
enum PalWritingWidth {
    /// The longest a line gets, in capital-letter heights (some 160
    /// letters): only a very wide, zoomed-out page is wider than this.
    static let longest: CGFloat = 90
    /// The fewest capital-letter heights a line gets on its own.
    static let narrowest: CGFloat = 8

    /// The wrapping width, in page points, for writing `letterHeight`
    /// tall with `across` points of room for it (from where it starts to
    /// the edge of the paper in view). It uses all of that room, the way
    /// a teacher writes across the board. Asked for (`asked`), it's kept
    /// between a few letters and the page (`limit`).
    static func width(asked: CGFloat?, letterHeight: CGFloat, across: CGFloat, limit: CGFloat) -> CGFloat {
        let least = letterHeight * narrowest
        if let asked, asked.isFinite, asked > 0 {
            return max(min(asked, limit), min(letterHeight * 4, limit))
        }
        return min(max(min(across, letterHeight * longest), least), max(limit, least))
    }

    /// Widths to try for writing with no spot yet, widest first: the full
    /// width, then narrower, down to `narrowest` letters.
    static func choices(from widest: CGFloat, letterHeight: CGFloat) -> [CGFloat] {
        let least = letterHeight * narrowest
        var widths = [widest]
        for share in [0.7, 0.5, 0.35] as [CGFloat] {
            let width = widest * share
            guard width >= least else { break }
            widths.append(width)
        }
        return widths
    }
}

/// Where the study pal writes when nobody says where: the way a teacher
/// goes on down the page, on the next free lines after what's there, lined
/// up with its margin (the right one for Persian), and across the rest of
/// the paper.
enum PalFlow {
    /// The column to write in, within `room` (the paper in view): from the
    /// left edge of what's on it in view (`content`) to the room's right
    /// edge, or for Persian from the right edge of what's there to the
    /// room's left. Empty paper: the whole room. A margin further in than a
    /// third of the room (a picture off to one side) doesn't count.
    static func column(content: [CGRect], room: CGRect, rightToLeft: Bool) -> CGRect {
        let inView = content.filter { !$0.isNull && !$0.isEmpty && $0.intersects(room) }
        if rightToLeft {
            let edge = inView.map(\.maxX).filter { $0 >= room.maxX - room.width / 3 }.max().map { min($0, room.maxX) } ?? room.maxX
            return CGRect(x: room.minX, y: room.minY, width: edge - room.minX, height: room.height)
        }
        let edge = inView.map(\.minX).filter { $0 <= room.minX + room.width / 3 }.min().map { max($0, room.minX) } ?? room.minX
        return CGRect(x: edge, y: room.minY, width: room.maxX - edge, height: room.height)
    }

    /// The top of the first free lines `height` tall across `column`, with
    /// `gap` kept from what's above and below: just after the lowest thing
    /// in view when it fits there before the bottom of the view, else the
    /// first gap in view that's tall enough, else after everything below
    /// (the view follows her writing there).
    static func top(for height: CGFloat, in column: CGRect, content: [CGRect], gap: CGFloat) -> CGFloat {
        let across = content.filter { !$0.isNull && !$0.isEmpty && $0.maxX > column.minX && $0.minX < column.maxX }
        let inView = across.filter { $0.maxY > column.minY && $0.minY < column.maxY }.sorted { $0.minY < $1.minY }
        func isFree(_ y: CGFloat) -> Bool {
            !across.contains { $0.minY < y + height + gap && $0.maxY + gap > y }
        }
        guard let lowest = inView.map(\.maxY).max() else {
            return isFree(column.minY) ? column.minY : below(column.minY, across: across, height: height, gap: gap)
        }
        let after = lowest + gap
        if after + height <= column.maxY, isFree(after) { return after }
        var y = column.minY
        for rect in inView {
            if rect.minY - gap >= y + height { return y }
            y = max(y, rect.maxY + gap)
        }
        return below(after, across: across, height: height, gap: gap)
    }

    /// The first y from `start` down with nothing in `content` across the
    /// `height` under it.
    private static func below(_ start: CGFloat, across content: [CGRect], height: CGFloat, gap: CGFloat) -> CGFloat {
        var y = start
        for rect in content.sorted(by: { $0.minY < $1.minY }) where rect.maxY + gap > y {
            if rect.minY >= y + height + gap { break }
            y = rect.maxY + gap
        }
        return y
    }
}
