import PencilKit
import UIKit
import os

/// The study pal's pen. She writes on your page in real handwriting (PencilKit
/// ink, so you can erase it, lasso it and move it like your own), marks
/// your work with circles, underlines, arrows and ticks, and sketches
/// diagrams and little pictures by hand.
///
/// Her letters are traced from a handwriting font (`PalGlyphTracer`) the
/// first time they're needed and kept behind a lock; everything else is
/// plain math with nothing shared. So it can be called from anywhere, and
/// the same `seed` always gives the same strokes.
nonisolated enum PalInk {
    /// How a piece of handwriting came out: its strokes, in page points, and the area they cover.
    struct Writing: Sendable {
        let strokes: [PKStroke]
        let bounds: CGRect
    }

    /// The marks she can make on your work.
    enum Mark: String, CaseIterable, Sendable {
        case circle, underline, doubleUnderline, box, strike, arrow, check, cross, bracket
    }

    // MARK: Handwriting

    /// Line spacing, in capital-letter heights. Persian reaches further
    /// below the line (ی, ن, ر…), so its lines sit further apart.
    private static func lineSpacing(for text: String) -> CGFloat {
        text.contains(where: isArabicScript) ? 1.95 : 1.8
    }
    /// The space between two drawn letters, in capital-letter heights.
    /// (Letters traced from the font keep the font's own spacing.)
    private static let letterGap: CGFloat = 0.16
    /// The forward lean of the drawn letters: tan(6°). Letters traced from
    /// the font already lean the way the font does.
    private static let slant: CGFloat = 0.105

    /// Writes `text` by hand, with the top-left of its ink at `origin` (page points, y grows down): the first line's baseline sits as far below `origin` as its tallest letter reaches.
    /// `letterHeight` is the height of a capital letter (x-height ≈ 0.6 of it; a Persian alef is as tall as a capital). Lines wrap at word boundaries within `maxWidth` (nil = no wrapping); "\n" starts a new line. Line spacing ≈ 1.8 × letterHeight (1.95 with Persian), so tails and the capitals under them don't touch.
    /// Persian is written right to left with its letters joined: a paragraph that's mostly Persian (even one that opens with an English term) starts on the right, and its lines line up on the right edge of the writing.
    /// The letters are traced from a handwriting font when the iPad has one, with drawn letters for anything it lacks; `penWidth` is kept near the font's own line for the size. `seed` makes the natural wobble repeatable.
    static func handwriting(_ text: String, origin: CGPoint, letterHeight: CGFloat, maxWidth: CGFloat?, color: UIColor, penWidth: CGFloat, seed: UInt64 = 1) -> Writing {
        let empty = Writing(strokes: [], bounds: CGRect(origin: origin, size: .zero))
        guard letterHeight > 0, letterHeight.isFinite, !text.isEmpty else { return empty }
        let arranged = arrange(text, maxWidth: wrapWidth(maxWidth, letterHeight: letterHeight))
        let penWidth = fontPen(penWidth, letterHeight: letterHeight)
        // The pen's edge, not the middle of its line, starts at `origin`.
        let origin = CGPoint(x: origin.x + penWidth / 2, y: origin.y + penWidth / 2)
        var random = SplitMix64(seed: seed)
        var pen = Pen(color: color, width: penWidth, speed: letterHeight * 8)
        // Points along a stroke sit about half a pen width apart.
        let step = min(max(penWidth * 0.5 / letterHeight, 0.012), 0.05)

        for (row, line) in arranged.lines.enumerated() {
            let baseline = origin.y + (arranged.top + CGFloat(row) * arranged.spacing) * letterHeight
            // The line drifts gently up and down, like writing without ruled lines.
            let drift = Wave(&random, amplitude: 0.02 * letterHeight, wavelength: 7 * letterHeight)
            for letter in line.letters {
                guard !letter.glyph.strokes.isEmpty else {
                    pen.pause(0.13 + 0.08 * Double(random.unit()))
                    continue
                }
                // Each letter comes out a little different (size, lean and
                // spacing), but they all stay on the line.
                let scale = 1 + random.signed() * 0.025
                let lean = letter.glyph.slant + random.signed() * 0.012
                let shiftX = line.offset + letter.x + random.signed() * 0.012
                let shiftY = random.signed() * 0.005
                let middle = letter.glyph.middle
                for path in letter.glyph.strokes {
                    // A slow, tiny wander so lines aren't machine-perfect.
                    let wanderX = Wave(&random, amplitude: 0.006, wavelength: 0.55)
                    let wanderY = Wave(&random, amplitude: 0.006, wavelength: 0.8)
                    let samples = resample(path, step: step)
                    var points: [CGPoint] = []
                    points.reserveCapacity(samples.count)
                    for sample in samples {
                        let y = (sample.point.y + wanderY.offset(at: sample.s)) * scale + shiftY
                        let x = middle + (sample.point.x + wanderX.offset(at: sample.s) - middle) * scale + y * lean
                        let pageX = origin.x + (shiftX + x) * letterHeight
                        points.append(CGPoint(x: pageX, y: baseline - y * letterHeight + drift.offset(at: pageX - origin.x)))
                    }
                    pen.draw(points)
                    pen.pause(0.035 + 0.035 * Double(random.unit()))
                }
                pen.pause(0.05 + 0.06 * Double(random.unit()))
            }
            pen.pause(0.3 + 0.12 * Double(random.unit()))
        }
        return Writing(strokes: pen.strokes, bounds: pen.bounds ?? empty.bounds)
    }

    /// The size handwriting would take, without making strokes (the same layout as above, so the two agree).
    /// It runs from the top of the ink (the first line's tallest letter) to the bottom of the lowest descender, and from the first letter's ink to the end of the longest line, with a pen as thick as the font's own line; the hand's small wobble can add a little.
    static func measure(_ text: String, letterHeight: CGFloat, maxWidth: CGFloat?) -> CGSize {
        guard letterHeight > 0, letterHeight.isFinite, !text.isEmpty else { return .zero }
        let size = arrange(text, maxWidth: wrapWidth(maxWidth, letterHeight: letterHeight)).size
        guard size.width > 0 else { return .zero }
        let pen = (handFont?.thickness ?? 0.1) * letterHeight
        return CGSize(width: size.width * letterHeight + pen, height: size.height * letterHeight + pen)
    }

    /// The wrapping width in capital-letter heights. (Line widths already
    /// include the lean.)
    private static func wrapWidth(_ maxWidth: CGFloat?, letterHeight: CGFloat) -> CGFloat {
        guard let maxWidth, maxWidth.isFinite else { return .infinity }
        return max(maxWidth / letterHeight, 0)
    }

    /// The pen for writing `letterHeight` tall: as thick as asked, but kept
    /// near the font's own line (from 65% of it to three times it, or a
    /// bold pen's thickness for the size when the font's line is very
    /// fine), so the traced letters keep their shape. (The font is a bold
    /// one; a finer pen than its line reads as neat handwriting, not as
    /// marker.)
    private static func fontPen(_ asked: CGFloat, letterHeight: CGFloat) -> CGFloat {
        let asked = max(asked, 0.1)
        guard let handFont else { return asked }
        let line = handFont.thickness * letterHeight
        return min(max(asked, line * 0.65), max(line * 3, letterHeight * 0.27, 1.35))
    }

    // MARK: Layout

    /// Where some ink lies, in capital-letter heights: x from the start of
    /// its letter (or line), y up from the baseline.
    private struct Extent: Sendable {
        var minX: CGFloat
        var maxX: CGFloat
        var minY: CGFloat
        var maxY: CGFloat

        func union(_ other: Extent) -> Extent {
            Extent(minX: min(minX, other.minX), maxX: max(maxX, other.maxX), minY: min(minY, other.minY), maxY: max(maxY, other.maxY))
        }

        func shifted(by dx: CGFloat) -> Extent {
            Extent(minX: minX + dx, maxX: maxX + dx, minY: minY, maxY: maxY)
        }
    }

    /// A letter placed on a line, `x` capital-letter heights from the line's start.
    private struct Placed {
        let glyph: Glyph
        let x: CGFloat
    }

    /// Part of a line: letters at one bidi level (`bidiLevels`), in the
    /// order they're read. It stays together when the line is put in the
    /// order it's seen. At an odd level it reads right to left, and is a
    /// single piece already turned round inside.
    private struct Segment {
        var glyphs: [Glyph]
        var level: Int

        var advance: CGFloat { glyphs.reduce(0) { $0 + $1.advance } }
    }

    private struct TextLine {
        /// Its letters in the order they're read (and written), each at the
        /// place it's seen.
        var letters: [Placed] = []
        /// How long it is, from where the first letter starts to where the
        /// next would.
        var cursor: CGFloat = 0
        /// How far the line moves sideways so its first letter's ink starts
        /// right at the left edge.
        var offset: CGFloat = 0
        /// Where the line's ink lies (before `offset`), or nil while it has none.
        var ink: Extent?

        /// It's written right to left (its first word on the right).
        var rightToLeft = false

        mutating func place(_ glyph: Glyph, at x: CGFloat) {
            letters.append(Placed(glyph: glyph, x: x))
            if let box = glyph.ink?.shifted(by: x) {
                ink = ink?.union(box) ?? box
            }
        }

        /// A line made of `segments` (in the order they're read): each goes
        /// where it's seen (`visualOrder`), so a Persian line starts on the
        /// right, "ATP synthase" still reads left to right inside it, and a
        /// full stop after an English word ends the Persian sentence at its
        /// left. The letters stay in reading order, so the pen writes them
        /// the way they're read.
        static func laidOut(_ segments: [Segment], rightToLeft: Bool) -> TextLine {
            var line = TextLine()
            line.rightToLeft = rightToLeft
            var starts = [CGFloat](repeating: 0, count: segments.count)
            for index in PalInk.visualOrder(segments.map(\.level)) {
                starts[index] = line.cursor
                line.cursor += segments[index].advance
            }
            for (segment, start) in zip(segments, starts) {
                var x = start
                for glyph in segment.glyphs {
                    line.place(glyph, at: x)
                    x += glyph.advance
                }
            }
            return line
        }
    }

    /// Text laid out for writing: its lines, where the first baseline sits,
    /// and the size of its ink, all in capital-letter heights.
    private struct Arrangement {
        var lines: [TextLine]
        /// From the top of the ink down to the first line's baseline.
        var top: CGFloat
        var size: CGSize
        /// From one baseline to the next.
        var spacing: CGFloat
    }

    /// Lays the text out (see `layout`) and works out where its ink lies,
    /// so `handwriting` and `measure` agree.
    private static func arrange(_ text: String, maxWidth: CGFloat) -> Arrangement {
        var lines = layout(text, maxWidth: maxWidth)
        let spacing = lineSpacing(for: text)
        for index in lines.indices {
            if lines[index].rightToLeft {
                lines[index].offset = -(lines[index].ink?.minX ?? 0)
            } else if let first = lines[index].letters.min(by: { $0.x < $1.x }), let ink = first.glyph.ink {
                // The leftmost letter (a Persian phrase at the start of an
                // English line is read from its right). An indent, which
                // has no ink, stays.
                lines[index].offset = -(first.x + ink.minX)
            }
        }
        // The top is the first line's tallest letter (a capital's height when it's empty).
        let top = lines.first?.ink?.maxY ?? 1
        var width: CGFloat = 0
        var height = top
        for (row, line) in lines.enumerated() {
            let baseline = top + CGFloat(row) * spacing
            height = max(height, baseline - min(line.ink?.minY ?? 0, 0))
            if let ink = line.ink { width = max(width, ink.maxX + line.offset) }
        }
        // Right-to-left lines end at the right edge of the writing.
        for index in lines.indices where lines[index].rightToLeft {
            if let ink = lines[index].ink { lines[index].offset = width - ink.maxX }
        }
        return Arrangement(lines: lines, top: top, size: CGSize(width: width, height: max(height, 0)), spacing: spacing)
    }

    /// How far some letters reach: from where the first starts to the end
    /// of the last one's ink.
    private static func reach(of glyphs: [Glyph]) -> CGFloat {
        guard let last = glyphs.last else { return 0 }
        let before = glyphs.dropLast().reduce(0) { $0 + $1.advance }
        return before + (last.ink?.maxX ?? last.advance)
    }

    /// Splits the text into lines, wrapping between words (and inside a word
    /// only when it's too long for a line by itself). Widths are in
    /// capital-letter heights. A paragraph that's mostly Persian is
    /// written right to left; English words in it, Persian words in an
    /// English paragraph, numbers, and the signs and brackets between them
    /// go where the Unicode bidirectional algorithm puts them
    /// (`bidiLevels`), the way typed text shows them.
    private static func layout(_ text: String, maxWidth: CGFloat) -> [TextLine] {
        var lines: [TextLine] = []
        // A line of only numbers or signs goes the way the rest does.
        let whole = isRightToLeft(text)
        for paragraph in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let characters = Array(paragraph)
            let base = (direction(of: paragraph) ?? whole) ? 1 : 0
            let levels = bidiLevels(characters, base: base)
            // The line so far, as read.
            var segments: [Segment] = []
            var cursor: CGFloat = 0
            var spaces: [Segment] = []
            var word: [(text: String, level: Int)] = []
            var startOfParagraph = true

            func finishLine() {
                lines.append(.laidOut(segments, rightToLeft: base == 1))
                segments.removeAll()
                cursor = 0
            }

            func placeWord() {
                guard !word.isEmpty else { return }
                let parts = word.map { Segment(glyphs: glyphs(forPart: $0.text, rightToLeft: $0.level % 2 == 1), level: $0.level) }
                word.removeAll()
                let all = parts.flatMap(\.glyphs)
                // Spaces at the start of a paragraph indent it; at a wrap they're dropped.
                let keepSpaces = !segments.isEmpty || startOfParagraph
                let spaceWidth = keepSpaces ? spaces.reduce(0) { $0 + $1.advance } : 0
                if !segments.isEmpty && cursor + spaceWidth + reach(of: all) > maxWidth {
                    finishLine()
                } else if keepSpaces {
                    segments += spaces
                    cursor += spaceWidth
                }
                for part in parts {
                    var piece = Segment(glyphs: [], level: part.level)
                    for glyph in part.glyphs {
                        // A word too long for a line by itself breaks between its letters.
                        if !(segments.isEmpty && piece.glyphs.isEmpty) && cursor + reach(of: [glyph]) > maxWidth {
                            if !piece.glyphs.isEmpty { segments.append(piece) }
                            piece.glyphs.removeAll()
                            finishLine()
                        }
                        piece.glyphs.append(glyph)
                        cursor += glyph.advance
                    }
                    if !piece.glyphs.isEmpty { segments.append(piece) }
                }
                spaces.removeAll(keepingCapacity: true)
                startOfParagraph = false
            }

            for (character, level) in zip(characters, levels) {
                if character == "\t" {
                    placeWord()
                    spaces += Array(repeating: Segment(glyphs: [wordSpace], level: base), count: 4)
                } else if endsWord(character) {
                    placeWord()
                    spaces.append(Segment(glyphs: [wordSpace], level: level))
                } else if let last = word.last, last.level == level {
                    word[word.count - 1].text.append(character)
                } else {
                    word.append((String(character), level))
                }
            }
            placeWord()
            finishLine()
        }
        return lines
    }

    /// What ends a word in `layout`: a space or a tab, but not a no-break
    /// space.
    private static func endsWord(_ character: Character) -> Bool {
        character == "\t" || (character.isWhitespace && character != "\u{00A0}")
    }

    // MARK: Direction

    /// A character's part in the Unicode bidirectional algorithm (UAX #9):
    /// strong left-to-right (`l`), right-to-left (`r`) or Arabic-script
    /// (`al`) letters; European and Arabic numbers (`en`, `an`) and the
    /// signs that go with them (`es` + −, `et` % ° $, `cs` , . : /); marks
    /// that go with the letter before (`nsm`); spaces (`ws`); and other
    /// neutrals (`on`): brackets, ! ? = → and the like.
    private enum BidiClass {
        case l, r, al, en, an, es, et, cs, nsm, ws, on
    }

    private static func bidiClass(of character: Character) -> BidiClass {
        guard let scalar = character.unicodeScalars.first else { return .on }
        switch scalar.value {
        case 0x09, 0x0B, 0x0C, 0x20, 0x1680, 0x2000...0x200A, 0x2028, 0x205F, 0x3000: return .ws
        case 0x200E: return .l
        case 0x200F: return .r
        case 0x061C: return .al
        case 0x30...0x39, 0xB2, 0xB3, 0xB9, 0x06F0...0x06F9, 0x2070, 0x2074...0x2079, 0x2080...0x2089, 0xFF10...0xFF19: return .en
        case 0x0600...0x0605, 0x0660...0x0669, 0x066B, 0x066C, 0x06DD, 0x08E2: return .an
        case 0x2B, 0x2D, 0x207A, 0x207B, 0x208A, 0x208B, 0x2212, 0xFE62, 0xFE63, 0xFF0B, 0xFF0D: return .es
        case 0x23...0x25, 0xA2...0xA5, 0xB0, 0xB1, 0x0609, 0x060A, 0x066A, 0x2030...0x2034, 0x20A0...0x20CF, 0x2213, 0xFF03...0xFF05: return .et
        case 0x2C, 0x2E, 0x2F, 0x3A, 0xA0, 0x060C, 0x202F, 0x2044, 0xFF0C, 0xFF0E, 0xFF0F, 0xFF1A: return .cs
        case 0x0590...0x05FF, 0x07C0...0x085F, 0xFB1D...0xFB4F: return .r
        default: break
        }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: return .nsm
        default: break
        }
        if isArabicScript(character) { return .al }
        if character.isLetter || character.isNumber { return .l }
        return .on
    }

    /// The bidi level of each character of a paragraph (UAX #9, without
    /// explicit embeddings): `base` (0 left to right, 1 right to left) for
    /// text going the paragraph's way, one more for text going the other
    /// way, two more for numbers inside it. Even levels read left to right.
    private static func bidiLevels(_ characters: [Character], base: Int) -> [Int] {
        let count = characters.count
        guard count > 0 else { return [] }
        var types = characters.map(bidiClass(of:))
        let edge: BidiClass = base == 1 ? .r : .l
        // W1: marks go with what they're on.
        for index in types.indices where types[index] == .nsm {
            types[index] = index == 0 ? edge : types[index - 1]
        }
        // W2, W3: numbers after Arabic letters are Arabic numbers; Arabic
        // letters are right to left.
        var strong = edge
        for index in types.indices {
            switch types[index] {
            case .l, .r, .al: strong = types[index]
            case .en where strong == .al: types[index] = .an
            default: break
            }
        }
        for index in types.indices where types[index] == .al { types[index] = .r }
        // W4: one separator between two numbers belongs to them (1,000 2.5 3+4).
        if count >= 3 {
            for index in 1..<(count - 1) {
                let before = types[index - 1], after = types[index + 1]
                if before == .en, after == .en, types[index] == .es || types[index] == .cs {
                    types[index] = .en
                } else if before == .an, after == .an, types[index] == .cs {
                    types[index] = .an
                }
            }
        }
        // W5: % ° $ next to a European number belong to it.
        var index = 0
        while index < count {
            guard types[index] == .et else { index += 1; continue }
            var end = index
            while end < count, types[end] == .et { end += 1 }
            if (index > 0 && types[index - 1] == .en) || (end < count && types[end] == .en) {
                for at in index..<end { types[at] = .en }
            }
            index = end
        }
        // W6, W7: other signs are neutral; numbers in left-to-right text
        // are left to right.
        strong = edge
        for index in types.indices {
            switch types[index] {
            case .es, .et, .cs: types[index] = .on
            case .l, .r: strong = types[index]
            case .en where strong == .l: types[index] = .l
            default: break
            }
        }
        // N1, N2: neutrals between two things going the same way go that
        // way (numbers count as right to left); otherwise the paragraph's.
        func way(_ type: BidiClass) -> BidiClass? {
            switch type {
            case .l: .l
            case .r, .en, .an: .r
            default: nil
            }
        }
        index = 0
        while index < count {
            guard way(types[index]) == nil else { index += 1; continue }
            var end = index
            while end < count, way(types[end]) == nil { end += 1 }
            let before = index > 0 ? way(types[index - 1]) ?? edge : edge
            let after = end < count ? way(types[end]) ?? edge : edge
            let resolved = before == after ? before : edge
            for at in index..<end { types[at] = resolved }
            index = end
        }
        // I1, I2.
        return types.map { type in
            if base % 2 == 0 {
                switch type {
                case .r: base + 1
                case .en, .an: base + 2
                default: base
                }
            } else {
                switch type {
                case .l, .en, .an: base + 1
                default: base
                }
            }
        }
    }

    /// The order things at these bidi levels are seen in, left to right
    /// (UAX #9 rule L2): from the highest level down to the lowest odd one,
    /// each stretch at that level or above is turned round.
    private static func visualOrder(_ levels: [Int]) -> [Int] {
        var order = Array(levels.indices)
        guard let highest = levels.max(), let lowestOdd = levels.filter({ $0 % 2 == 1 }).min() else { return order }
        var level = highest
        while level >= lowestOdd {
            var index = 0
            while index < order.count {
                guard levels[order[index]] >= level else { index += 1; continue }
                var end = index
                while end < order.count, levels[order[end]] >= level { end += 1 }
                order[index..<end].reverse()
                index = end
            }
            level -= 1
        }
        return order
    }

    /// Brackets and the like, as they're seen in right-to-left text: an
    /// opening bracket there opens to the left.
    private static let mirrors: [Character: Character] = [
        "(": ")", ")": "(", "[": "]", "]": "[", "{": "}", "}": "{", "<": ">", ">": "<",
        "«": "»", "»": "«", "‹": "›", "›": "‹", "≤": "≥", "≥": "≤",
    ]

    // MARK: Persian

    /// Whether a character is Persian (or other Arabic-script) writing:
    /// letters, Persian digits and marks like ، and ؟.
    static func isArabicScript(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF: true
            default: false
            }
        }
    }

    /// Whether some writing reads right to left: it's mostly Persian
    /// (`direction(of:)`).
    static func isRightToLeft<S: Sequence>(_ text: S) -> Bool where S.Element == Character {
        direction(of: text) ?? false
    }

    /// Which way some writing reads: right to left (true) when more of its
    /// words are Persian than English, so "ATP در میتوکندری ساخته می‌شود"
    /// is a Persian sentence and starts on the right, and left to right
    /// when fewer; with as many of each, the way its first word goes. Nil
    /// when it has no words, only numbers and signs.
    static func direction<S: Sequence>(of text: S) -> Bool? where S.Element == Character {
        var persian = 0, other = 0
        var first: Bool?
        // The script of the word being read, or nil between words.
        var word: Bool?
        for character in text {
            guard character.isLetter else {
                // A joiner or non-joiner (می‌شود) stays inside its word.
                if !character.unicodeScalars.allSatisfy({ $0.value == 0x200C || $0.value == 0x200D }) { word = nil }
                continue
            }
            let isPersian = isArabicScript(character)
            if word != isPersian {
                if isPersian { persian += 1 } else { other += 1 }
                if first == nil { first = isPersian }
            }
            word = isPersian
        }
        return persian == other ? first : persian > other
    }

    /// The shapes for part of a word at one bidi level. Persian is traced
    /// whole (its letters join, and change shape with their neighbours),
    /// the rest letter by letter. Right to left, the part becomes one
    /// piece, turned round inside with its brackets mirrored, so it can be
    /// placed without turning its letters round.
    private static func glyphs(forPart text: String, rightToLeft: Bool) -> [Glyph] {
        if text.contains(where: isArabicScript) {
            if let whole = tracedWord(text, rightToLeft: rightToLeft) { return [whole] }
            return text.map { _ in gap }
        }
        guard rightToLeft else { return text.flatMap { glyphs(for: $0) } }
        let letters = text.reversed().flatMap { glyphs(for: mirrors[$0] ?? $0) }
        return [joined(letters, rightToLeft: true)]
    }

    /// Letters made into one piece, with each one's lean written into its
    /// strokes. Right to left, the one on the right is written first.
    private static func joined(_ letters: [Glyph], rightToLeft: Bool = false) -> Glyph {
        guard letters.count > 1 else { return letters.first ?? gap }
        var strokes: [[CGPoint]] = []
        var x: CGFloat = 0
        for letter in letters {
            let leaning = letter.strokes.map { stroke in stroke.map { CGPoint(x: x + $0.x + $0.y * letter.slant, y: $0.y) } }
            strokes = rightToLeft ? leaning + strokes : strokes + leaning
            x += letter.advance
        }
        return Glyph(advance: x, slant: 0, strokes: strokes)
    }

    /// The Persian font words are traced from: Damascus (a clear naskh
    /// with the feel of a careful hand, and dots that stay apart once
    /// traced to a single pen line), or else Geeza Pro. Both come with
    /// iPadOS.
    private static let persianFont = PalGlyphTracer.scriptFont(named: ["Damascus", "DamascusMedium", "GeezaPro"])

    /// Words already traced, shared by every writer (nil: it didn't trace).
    private static let tracedWords = OSAllocatedUnfairLock<[String: Glyph?]>(initialState: [:])

    /// Persian traced whole, the first time it's needed, read `rightToLeft`
    /// or (digits) left to right. Nil when there's no Persian font or it
    /// didn't trace.
    private static func tracedWord(_ word: String, rightToLeft: Bool) -> Glyph? {
        guard let persianFont else { return nil }
        let key = (rightToLeft ? "r" : "l") + word
        if let known = tracedWords.withLock({ $0[key] }) { return known }
        let glyph = PalGlyphTracer.traceWord(word, in: persianFont, rightToLeft: rightToLeft).map { traced in
            Glyph(advance: traced.advance, slant: 0, strokes: traced.strokes)
        }
        tracedWords.withLock { $0[key] = .some(glyph) }
        return glyph
    }

    /// The letter shapes for one character: a small raised or lowered copy
    /// (², ₂), traced from the handwriting font, drawn (for what the font
    /// lacks, like arrows and Greek), a stand-in (æ → ae), an accented
    /// letter built from its plain one, or a small gap.
    private static func glyphs(for character: Character) -> [Glyph] {
        if character == " " { return [wordSpace] }
        if let small = smallForms[character], let plain = glyphs(for: small.plain).first, !plain.strokes.isEmpty {
            return [shrunk(plain, lift: small.lift)]
        }
        if let glyph = tracedGlyph(for: character) { return [glyph] }
        if let glyph = glyphTable[character] { return [glyph] }
        if let standIn = standIns[character] { return standIn.flatMap { glyphs(for: $0) } }
        if let glyph = accented(character) { return [glyph] }
        return [gap]
    }

    // MARK: The pen

    /// The point size that makes PencilKit's pen draw a line `width` wide.
    /// Its pen (and monoline) draws a point of size s as a line 2s − 4
    /// wide, and nothing at all at 2 or under, on every device and at every
    /// zoom; its own pen tool stores width / 2 + 2. So a size of 1.5, meant
    /// as a fine line, drew nothing, and small writing came out faint.
    static func pointSize(drawing width: CGFloat) -> CGFloat {
        max(width, 0.1) / 2 + 2
    }

    /// How wide a line a stroke point of `size` draws in `ink`, measured
    /// from PencilKit: what someone's own pen draws.
    static func drawnWidth(ofPointSize size: CGFloat, ink: PKInk.InkType) -> CGFloat {
        switch ink {
        case .fountainPen: max(size * 0.5 - 1, 0)
        case .pencil: size * 1.75
        case .crayon: size * 1.1
        case .watercolor: size * 1.6
        case .marker: size * 0.48
        default: max(size * 2 - 4, 0)
        }
    }

    /// Turns lists of page points into PencilKit strokes, moving at a natural
    /// speed (slower at the ends and round the bends, a touch lighter at the
    /// ends, a touch heavier going down than up, like a real pen) and keeping
    /// track of the area the ink covers.
    private struct Pen {
        /// Changed between strokes for a sketch's colors, weights and paint.
        var ink: PKInk
        var width: CGFloat
        /// Points per second.
        let speed: CGFloat
        let start = Date()
        private(set) var strokes: [PKStroke] = []
        private(set) var bounds: CGRect?
        private var clock: TimeInterval = 0

        init(color: UIColor, width: CGFloat, speed: CGFloat) {
            ink = PKInk(.pen, color: color)
            self.width = width
            self.speed = max(speed, 1)
        }

        mutating func pause(_ seconds: TimeInterval) {
            clock += seconds
        }

        mutating func draw(_ points: [CGPoint]) {
            guard let first = points.first else { return }
            // A dot (a full stop, the dot on an i) is a tap that moves a
            // little: a pen that stays on one point leaves a speck thinner
            // than its line.
            var points = points
            if points.allSatisfy({ hypot($0.x - first.x, $0.y - first.y) < width * 0.2 }) {
                points = [first, CGPoint(x: first.x + width * 0.3, y: first.y - width * 0.2)]
            }
            var previous = first
            var lengths: [CGFloat] = [0]
            lengths.reserveCapacity(points.count)
            for point in points.dropFirst() {
                lengths.append(lengths[lengths.count - 1] + hypot(point.x - previous.x, point.y - previous.y))
                previous = point
            }
            let total = lengths[lengths.count - 1]
            // Pen ink takes point sizes, not widths (`pointSize(drawing:)`).
            let takesPointSizes = ink.inkType == .pen || ink.inkType == .monoline
            // Dots (on i, j, !, :) stay round and full, a little wider than
            // the line, as a pen pressed down for a moment leaves them.
            let isDot = total < width * 1.5
            let ramp = min(total * 0.35, max(width * 2.5, 5))
            let (slowing, weight) = Self.feel(of: points, lengths: lengths, reach: speed / 25)

            var controlPoints: [PKStrokePoint] = []
            controlPoints.reserveCapacity(points.count + 1)
            var time: TimeInterval = 0
            var minX = CGFloat.infinity, minY = CGFloat.infinity
            var maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
            for index in points.indices {
                let s = lengths[index]
                let pressure = isDot ? 1 : PalInk.smoothstep(min(s, total - s) / ramp)
                if index > 0 {
                    let bend = (slowing[index - 1] + slowing[index]) / 2
                    let moved = TimeInterval((s - lengths[index - 1]) / (speed * (0.45 + 0.55 * pressure) * bend))
                    time += max(moved, 0.001)
                }
                let size = width * (isDot ? 1.45 : (0.78 + 0.22 * pressure) * weight[index])
                let point = takesPointSizes ? PalInk.pointSize(drawing: size) : size
                let location = points[index]
                controlPoints.append(PKStrokePoint(
                    location: location,
                    timeOffset: time,
                    size: CGSize(width: point, height: point),
                    opacity: 1,
                    force: 0.5 + 0.45 * pressure,
                    azimuth: 0,
                    altitude: .pi / 2
                ))
                minX = min(minX, location.x - size / 2)
                minY = min(minY, location.y - size / 2)
                maxX = max(maxX, location.x + size / 2)
                maxY = max(maxY, location.y + size / 2)
            }

            let path = PKStrokePath(controlPoints: controlPoints, creationDate: start.addingTimeInterval(clock))
            strokes.append(PKStroke(ink: ink, path: path, transform: .identity, mask: nil))
            clock += time
            let box = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            bounds = bounds?.union(box) ?? box
        }

        /// How a hand moves along a line, point by point: how much it slows
        /// for the bends (1 on a straight, down to about a third at a sharp
        /// corner), and how much ink it lays (1 going down, a little less
        /// going up or across). `reach`: how big a bend has to be to slow it
        /// down, in page points (about a letter's bowl for writing).
        static func feel(of points: [CGPoint], lengths: [CGFloat], reach: CGFloat) -> (slowing: [CGFloat], weight: [CGFloat]) {
            let count = points.count
            var slowing = [CGFloat](repeating: 1, count: count)
            var weight = [CGFloat](repeating: 1, count: count)
            guard count > 2 else { return (slowing, weight) }
            var turn = [CGFloat](repeating: 0, count: count)
            for index in 1..<(count - 1) {
                let before = CGPoint(x: points[index].x - points[index - 1].x, y: points[index].y - points[index - 1].y)
                let after = CGPoint(x: points[index + 1].x - points[index].x, y: points[index + 1].y - points[index].y)
                let a = hypot(before.x, before.y), b = hypot(after.x, after.y)
                guard a > 0.0001, b > 0.0001 else { continue }
                let cosine = min(max((before.x * after.x + before.y * after.y) / (a * b), -1), 1)
                // How sharply it turns here, for its size.
                turn[index] = min(acos(cosine) / max((a + b) / 2, 0.0001) * max(reach, 1), 3)
                // Going down (y grows down) lays a little more ink.
                let dy = points[index + 1].y - points[index - 1].y
                let span = hypot(points[index + 1].x - points[index - 1].x, dy)
                weight[index] = span > 0.0001 ? 0.9 + 0.1 * max(dy / span, 0) : 1
            }
            weight[0] = weight[1]
            weight[count - 1] = weight[count - 2]
            // Eased over a few points either side, so the pen eases into a
            // bend and out of it.
            for index in 0..<count {
                let low = max(index - 2, 0), high = min(index + 2, count - 1)
                let near = turn[low...high].reduce(0, +) / CGFloat(high - low + 1)
                slowing[index] = 1 / (1 + 0.6 * near)
            }
            return (slowing, weight)
        }
    }

    /// A gentle, repeatable wave (two slow sines mixed), for wobble that
    /// looks like a hand rather than noise.
    private struct Wave {
        let amplitude: CGFloat
        let slow: CGFloat
        let fast: CGFloat
        let slowPhase: CGFloat
        let fastPhase: CGFloat

        init(_ random: inout SplitMix64, amplitude: CGFloat, wavelength: CGFloat) {
            let wavelength = max(wavelength, 0.0001)
            self.amplitude = amplitude
            slow = 2 * .pi / (wavelength * (0.85 + 0.3 * random.unit()))
            fast = 2 * .pi / (wavelength * (0.38 + 0.12 * random.unit()))
            slowPhase = random.unit() * 2 * .pi
            fastPhase = random.unit() * 2 * .pi
        }

        func offset(at x: CGFloat) -> CGFloat {
            amplitude * (0.7 * sin(slow * x + slowPhase) + 0.3 * sin(fast * x + fastPhase))
        }
    }

    /// A tiny seeded random number generator (SplitMix64), so the same seed
    /// always gives the same wobble.
    private struct SplitMix64 {
        private var state: UInt64

        init(seed: UInt64) {
            state = seed
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        /// A number from 0 up to 1.
        mutating func unit() -> CGFloat {
            CGFloat(next() >> 11) * 0x1p-53
        }

        /// A number from -1 to 1.
        mutating func signed() -> CGFloat {
            unit() * 2 - 1
        }
    }

    // MARK: Geometry helpers

    /// A point along a path, and how far along the path it is.
    private struct Sample {
        let point: CGPoint
        let s: CGFloat
    }

    /// Adds points so none are more than `step` apart, keeping every corner.
    private static func resample(_ path: [CGPoint], step: CGFloat) -> [Sample] {
        guard let first = path.first else { return [] }
        var samples = [Sample(point: first, s: 0)]
        samples.reserveCapacity(path.count * 2)
        var travelled: CGFloat = 0
        for index in path.indices.dropFirst() {
            let a = path[index - 1], b = path[index]
            let length = distance(a, b)
            guard length > 0.000_001 else { continue }
            let count = max(1, Int((length / step).rounded(.up)))
            for k in 1...count {
                let t = CGFloat(k) / CGFloat(count)
                samples.append(Sample(point: mix(a, b, t), s: travelled + length * t))
            }
            travelled += length
        }
        if samples.count == 1 { samples.append(Sample(point: first, s: 0)) }
        return samples
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(b.x - a.x, b.y - a.y)
    }

    private static func mix(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    private static func smoothstep(_ x: CGFloat) -> CGFloat {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Points along a quadratic curve, after `a` and ending at `b`.
    private static func quadratic(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, spacing: CGFloat) -> [CGPoint] {
        let count = max(3, Int(((distance(a, c) + distance(c, b)) / spacing).rounded(.up)))
        return (1...count).map { index in
            let t = CGFloat(index) / CGFloat(count), u = 1 - t
            return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x,
                           y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
        }
    }

    /// Points along a cubic curve, after `a` and ending at `b`.
    private static func cubic(_ a: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ b: CGPoint, spacing: CGFloat) -> [CGPoint] {
        let count = max(4, Int(((distance(a, c1) + distance(c1, c2) + distance(c2, b)) / spacing).rounded(.up)))
        return (1...count).map { index in
            let t = CGFloat(index) / CGFloat(count), u = 1 - t
            let w0 = u * u * u, w1 = 3 * u * u * t, w2 = 3 * u * t * t, w3 = t * t * t
            return CGPoint(x: w0 * a.x + w1 * c1.x + w2 * c2.x + w3 * b.x,
                           y: w0 * a.y + w1 * c1.y + w2 * c2.y + w3 * b.y)
        }
    }

    /// Points along part of an ellipse, start included. Angles are in degrees,
    /// counterclockwise with y pointing up (as in the font).
    private static func ellipse(center: CGPoint, radii: CGSize, from start: CGFloat, sweep: CGFloat, spacing: CGFloat) -> [CGPoint] {
        let first = start * .pi / 180
        let turn = sweep * .pi / 180
        let length = abs(turn) * (radii.width + radii.height) / 2
        let count = max(8, Int((length / spacing).rounded(.up)))
        return (0...count).map { index in
            let angle = first + turn * CGFloat(index) / CGFloat(count)
            return CGPoint(x: center.x + radii.width * cos(angle), y: center.y + radii.height * sin(angle))
        }
    }

    // MARK: Marks

    /// A hand-drawn mark: `circle` is a loose ellipse around `rect` (slightly overshooting its start, like a real pen), `underline` sits just under it, `strike` through its middle, `box` a hand-drawn rectangle, `bracket` a curly brace on its left, `check`/`cross` small marks at its right side, `arrow` from `rect`'s center to `to` (or pointing at `rect` from its upper-left when `to` is nil) with a head.
    /// The arrow leaves from the edge of `rect`, so it doesn't cover what's inside.
    /// `baseline` (page y) is where the letters in `rect` sit, when it's known: underlines then go just under it, crossing the tails of g and y the way a pen does, instead of under the lowest tail. With `rightToLeft` (Persian), `check` and `cross` go at its left, where the text ends.
    static func mark(_ kind: Mark, around rect: CGRect, baseline: CGFloat? = nil, rightToLeft: Bool = false, to: CGPoint?, color: UIColor, penWidth: CGFloat, seed: UInt64 = 1) -> [PKStroke] {
        let rect = rect.standardized
        guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else { return [] }
        if let to, !(to.x.isFinite && to.y.isFinite) { return [] }
        let penWidth = max(penWidth, 0.1)
        var random = SplitMix64(seed: seed)
        let baseline = baseline.flatMap { $0.isFinite && $0 > rect.minY && $0 <= rect.maxY ? $0 : nil }
        let paths = shape(of: kind, around: rect, baseline: baseline, rightToLeft: rightToLeft, to: to, penWidth: penWidth, random: &random)
        let pen = byHand(paths, color: color, penWidth: penWidth, size: max(rect.width, rect.height, 10), random: &random)
        return pen.strokes
    }

    /// Inks paths in page points with a hand's slow wander, which fades out
    /// at each end so lines still meet where they should (an arrowhead its
    /// tip, a box its corner). `size` sets how far the hand wanders; nil
    /// goes by each path's own size.
    private static func byHand(_ paths: [[CGPoint]], color: UIColor, penWidth: CGFloat, size: CGFloat?, random: inout SplitMix64) -> Pen {
        var pen = Pen(color: color, width: penWidth, speed: 650)
        for path in paths {
            handLine(path, size: size, pen: &pen, random: &random)
            pen.pause(0.15)
        }
        return pen
    }

    /// One path, inked with the pen as it is, with a hand's slow wander.
    private static func handLine(_ path: [CGPoint], size: CGFloat?, pen: inout Pen, random: inout SplitMix64) {
        let reach = size ?? extent(of: path)
        let wanderX = Wave(&random, amplitude: min(max(reach * 0.005, 0.3), 1.2), wavelength: max(reach * 0.4, 30))
        let wanderY = Wave(&random, amplitude: min(max(reach * 0.005, 0.3), 1.2), wavelength: max(reach * 0.45, 34))
        let samples = resample(path, step: max(pen.width * 0.5, 0.5))
        let total = samples.last?.s ?? 0
        let points = samples.map { sample -> CGPoint in
            let fade = min(1, min(sample.s, total - sample.s) / max(total * 0.12, 1))
            return CGPoint(x: sample.point.x + wanderX.offset(at: sample.s) * fade,
                           y: sample.point.y + wanderY.offset(at: sample.s) * fade)
        }
        pen.draw(points)
    }

    /// The longer side of the area a path covers, at least 10 points.
    private static func extent(of path: [CGPoint]) -> CGFloat {
        guard let first = path.first else { return 10 }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in path {
            minX = min(minX, point.x)
            maxX = max(maxX, point.x)
            minY = min(minY, point.y)
            maxY = max(maxY, point.y)
        }
        return max(maxX - minX, maxY - minY, 10)
    }

    // MARK: Drawing

    /// A sketch drawn by hand: its strokes in page points, the area they
    /// cover, and where the drawing's own coordinates landed on the page.
    struct Sketch: Sendable {
        let strokes: [PKStroke]
        let bounds: CGRect
        /// Where the drawing's (0, 0) is on the page.
        let origin: CGPoint
        /// How many page points one of the drawing's units is.
        let scale: CGFloat
        /// It ran out of its box, so it was shrunk to fit.
        let wasShrunk: Bool

        /// Where it went, and how to find a spot of the drawing on the page
        /// (to label it), for her.
        var summary: String {
            func number(_ value: CGFloat) -> String { String(format: "%.1f", Double(value)) }
            var text = "Drew it at x \(Int(bounds.minX.rounded())), y \(Int(bounds.minY.rounded())), width \(Int(bounds.width.rounded())), height \(Int(bounds.height.rounded()))."
            if wasShrunk { text += " It ran outside the box, so it was shrunk to fit." }
            text += " A point (u, v) of the drawing is at x = \(number(origin.x)) + \(number(scale)) × u, y = \(number(origin.y)) + \(number(scale)) × v on the page."
            return text
        }

        /// The drawing with `labels` written on it by hand after its own
        /// strokes, each beside its point (with a line to the part it names,
        /// if it has one). A label that would run into the drawing's lines,
        /// another label or what's on the page already (`clearance`) moves
        /// to the nearest clear place. `letterHeight` (page points) for
        /// labels that don't give their size; `penWidth` for writing that
        /// tall.
        /// `smallest`: the smallest a label may be, even one given a size
        /// (the size that reads easily on screen).
        func labelled(_ labels: [SketchLabel], letterHeight: CGFloat, smallest: CGFloat = 5, color: UIColor, penWidth: (CGFloat) -> CGFloat, clearance: PalClearance) -> Sketch {
            var strokes = self.strokes
            var bounds = self.strokes.isEmpty ? CGRect.null : self.bounds
            var clearance = clearance
            clearance.add(self.strokes)
            var random = SplitMix64(seed: UInt64.random(in: 1...UInt64.max))
            for label in labels {
                let text = label.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, label.point.x.isFinite, label.point.y.isFinite else { continue }
                var height = letterHeight
                if let size = label.size, size.isFinite, size > 0 { height = min(max(size * scale, smallest, 5), 200) }
                let size = PalInk.measure(text, letterHeight: height, maxWidth: nil)
                guard size.width > 0 else { continue }
                let point = page(label.point)
                let gap = height * 0.3
                let corner: CGPoint = switch label.side {
                case .right: CGPoint(x: point.x + gap, y: point.y - size.height / 2)
                case .left: CGPoint(x: point.x - gap - size.width, y: point.y - size.height / 2)
                case .above: CGPoint(x: point.x - size.width / 2, y: point.y - gap - size.height)
                case .below: CGPoint(x: point.x - size.width / 2, y: point.y + gap)
                case .center: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
                }
                // Clear of everything, a little room kept around it; one with
                // a line to its part can go further.
                let wanted = CGRect(origin: corner, size: size)
                let target = label.target.flatMap { $0.x.isFinite && $0.y.isFinite ? page($0) : nil }
                let placed = clearance.clearSpot(for: wanted, step: height * 0.3, rings: target == nil ? 8 : 14, margin: height * 0.12)
                let writing = PalInk.handwriting(text, origin: placed.origin, letterHeight: height, maxWidth: nil, color: label.color ?? color,
                                                 penWidth: penWidth(height), seed: UInt64.random(in: 1...UInt64.max))
                strokes += writing.strokes
                bounds = bounds.union(writing.bounds)
                clearance.add(placed)
                // Its line, from beside the label to the part.
                if let target {
                    let start = PalInk.edge(of: placed.insetBy(dx: -gap, dy: -gap * 0.6), toward: target)
                    if let start, PalInk.distance(start, target) > height * 0.5 {
                        let pen = PalInk.byHand([[start, target]], color: label.color ?? color, penWidth: max(penWidth(height) * 0.75, 0.8), size: nil, random: &random)
                        strokes += pen.strokes
                        if let line = pen.bounds { bounds = bounds.union(line) }
                        clearance.add(pen.strokes)
                    }
                }
            }
            guard !bounds.isNull else { return self }
            return Sketch(strokes: strokes, bounds: bounds, origin: origin, scale: scale, wasShrunk: wasShrunk)
        }

        /// A point of the drawing (its own units) on the page.
        private func page(_ point: CGPoint) -> CGPoint {
            CGPoint(x: origin.x + point.x * scale, y: origin.y + point.y * scale)
        }
    }

    /// A label on a drawing, written by hand beside one of its points: a
    /// number on an axis, the name of a part, a value.
    struct SketchLabel {
        /// Which side of its point it goes on: `right` starts just right of
        /// it and `left` ends just left of it (both centered on it up and
        /// down), `above` and `below` are centered over or under it, and
        /// `center` sits on it.
        enum Side: String, CaseIterable {
            case right, left, above, below, center
        }

        var text: String
        /// The point it labels, in the drawing's own units.
        var point: CGPoint
        var side: Side = .right
        /// The height of its capital letters, in the drawing's own units;
        /// nil for the usual size.
        var size: CGFloat?
        /// Nil for the drawing's color.
        var color: UIColor?
        /// The part it names, in the drawing's own units, for a line from
        /// the label to it (a label set off to the side, as in a textbook
        /// figure). Nil for none.
        var target: CGPoint?
    }

    /// Where a line from the middle of `rect` toward `point` leaves it. Nil
    /// if `point` is inside it.
    static func edge(of rect: CGRect, toward point: CGPoint) -> CGPoint? {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let dx = point.x - center.x, dy = point.y - center.y
        let reachX = dx == 0 ? CGFloat.infinity : rect.width / 2 / abs(dx)
        let reachY = dy == 0 ? CGFloat.infinity : rect.height / 2 / abs(dy)
        let reach = min(reachX, reachY)
        guard reach < 1 else { return nil }
        return CGPoint(x: center.x + dx * reach, y: center.y + dy * reach)
    }

    /// Sketches by hand inside `box` (page points): a diagram, a graph, a simple picture.
    /// Each of `strokes` is one pen line in the box's own coordinates, where the box's longer side runs 0–100 and the other in proportion (a 300 × 150 box runs x 0–100, y 0–50), with y growing down. A stroke is pen commands (`M x y` moves the pen, `L x y` draws a line, `H x` and `V y` straight across or down to there, `Q cx cy x y` and `C c1x c1y c2x c2y x y` curves, `A cx cy rx ry start sweep` part of an ellipse in degrees with 0 at the right and 90 at the bottom, `Z` back to the start), or plain numbers `x y x y …` for a smooth freehand line through those points.
    /// A drawing that runs well outside its box is shrunk to fit it, keeping its shape. The pen wobbles like a hand, as in `mark`.
    static func sketch(_ strokes: [String], in box: CGRect, color: UIColor, penWidth: CGFloat, seed: UInt64 = 1) -> Sketch {
        let box = box.standardized
        let nothing = Sketch(strokes: [], bounds: CGRect(origin: box.origin, size: .zero), origin: box.origin, scale: 1, wasShrunk: false)
        guard box.minX.isFinite, box.minY.isFinite, box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else { return nothing }
        let styled = strokes.map { text -> (style: SketchStyle, paths: [[CGPoint]]) in
            let (style, path) = SketchStyle.read(text)
            return (style, sketchPaths(path).filter { !$0.isEmpty })
        }.filter { !$0.paths.isEmpty }
        let paths = styled.flatMap { $0.paths }
        guard !paths.isEmpty else {
            // No lines (only labels, say): the box's own units.
            return Sketch(strokes: [], bounds: nothing.bounds, origin: box.origin, scale: max(box.width, box.height) / 100, wasShrunk: false)
        }

        var minX = CGFloat.infinity, minY = CGFloat.infinity
        var maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        for point in paths.joined() {
            minX = min(minX, point.x)
            maxX = max(maxX, point.x)
            minY = min(minY, point.y)
            maxY = max(maxY, point.y)
        }
        guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite else { return nothing }
        var scale = max(box.width, box.height) / 100
        var origin = box.origin
        // Well outside the box: shrink it to fit (never grow it), in the middle.
        let slack = max(box.width, box.height) * 0.05
        let left = origin.x + minX * scale, right = origin.x + maxX * scale
        let upper = origin.y + minY * scale, lower = origin.y + maxY * scale
        let outside = left < box.minX - slack || right > box.maxX + slack || upper < box.minY - slack || lower > box.maxY + slack
        if outside {
            let fit = min(box.width / max(right - left, 0.001), box.height / max(lower - upper, 0.001), 1)
            scale *= fit
            origin = CGPoint(x: box.midX - (minX + maxX) / 2 * scale, y: box.midY - (minY + maxY) / 2 * scale)
        }
        let placed = styled.map { item in
            (style: item.style, paths: item.paths.map { path in
                path.map { CGPoint(x: origin.x + $0.x * scale, y: origin.y + $0.y * scale) }
            })
        }
        var random = SplitMix64(seed: seed)
        let pen = paint(placed, color: color, penWidth: max(penWidth, 0.1), random: &random)
        return Sketch(strokes: pen.strokes, bounds: pen.bounds ?? nothing.bounds, origin: origin, scale: scale, wasShrunk: outside)
    }

    /// How one sketch stroke looks, from the words in brackets at its start
    /// (`[red bold fill=#E53935 shade=bottom-right] M …`): its line's color
    /// and weight, a dashed line or none, and color inside it, with its
    /// shadow side. A stroke with no brackets is a plain line.
    struct SketchStyle {
        var color: UIColor?
        /// Times the pen's width: bold for outlines, fine for details.
        var weight: CGFloat = 1
        var isDashed = false
        var hasLine = true
        var fill: UIColor?
        /// `fill` with no color: the line's own color.
        var fillsWithLineColor = false
        /// The fill as a soft see-through watercolor wash (`wash`), not
        /// the flat marker color of a lecture whiteboard.
        var isWash = false
        /// Toward its shadow side, on the page (y grows down).
        var shade: CGVector?

        /// The style at the start of `text`, and the rest of it.
        static func read(_ text: String) -> (style: SketchStyle, path: String) {
            var style = SketchStyle()
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") else { return (style, text) }
            let words = trimmed[trimmed.index(after: trimmed.startIndex)..<close]
                .split { $0.isWhitespace || $0 == "," || $0 == ";" }
            for word in words {
                let parts = word.lowercased().split(separator: "=", maxSplits: 1).map(String.init)
                guard let key = parts.first else { continue }
                let value = parts.count > 1 ? parts[1] : nil
                switch key {
                case "bold", "thick": style.weight = 1.6
                case "fine", "thin": style.weight = 0.6
                case "dashed": style.isDashed = true
                case "noline", "no-line", "no_line": style.hasLine = false
                case "wash", "watercolor", "watercolour":
                    // `wash=#CDEAC0` is a fill too.
                    style.isWash = true
                    if let color = PalColor.parse(value) { style.fill = color }
                case "fill", "paint", "color-in", "colour-in":
                    if let color = PalColor.parse(value) { style.fill = color } else { style.fillsWithLineColor = true }
                case "shade", "shadow":
                    style.shade = value.flatMap(direction) ?? CGVector(dx: 0.6, dy: 0.8)
                case "color": style.color = PalColor.parse(value) ?? style.color
                default: if let color = PalColor.parse(key) { style.color = color }
                }
            }
            return (style, String(trimmed[trimmed.index(after: close)...]))
        }

        /// "bottom-right" and the like, as a direction on the page.
        private static func direction(_ name: String) -> CGVector? {
            let dx: CGFloat = name.contains("left") ? -1 : name.contains("right") ? 1 : 0
            let dy: CGFloat = ["top", "up", "upper", "above"].contains { name.contains($0) } ? -1
                : ["bottom", "down", "lower", "below"].contains { name.contains($0) } ? 1 : 0
            guard dx != 0 || dy != 0 else { return nil }
            let length = hypot(dx, dy)
            return CGVector(dx: dx / length, dy: dy / length)
        }
    }

    /// Inks a sketch's strokes in order, each in its own style, the way a
    /// lecturer draws on a whiteboard: a stroke's color first (flat, bright
    /// marker color laid in back-and-forth strokes, with a deeper marker on
    /// its shadow side), and its line over it, crisp. A `wash` stroke is
    /// painted in see-through watercolor instead, with a softer shadow.
    private static func paint(_ items: [(style: SketchStyle, paths: [[CGPoint]])], color: UIColor, penWidth: CGFloat, random: inout SplitMix64) -> Pen {
        var pen = Pen(color: color, width: penWidth, speed: 650)
        for item in items {
            let style = item.style
            // Lines as easy to see as her writing: a pale one goes deeper.
            let lineColor = PalInkReading.readable(style.color ?? color)
            let closed = item.paths.filter { $0.count > 2 }
            let wanted = style.fill ?? (style.fillsWithLineColor || style.isWash ? lineColor : nil)
            if let wanted, !closed.isEmpty, let paint = style.isWash ? pigment(wanted) : markerColor(wanted) {
                let size = closed.flatMap { $0 }.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
                let brush = min(max(min(size.width, size.height) / 5, penWidth * 3, 3), 22)
                // A hand's slant, a little different each time.
                let slant = (-20 + 8 * random.signed()) * .pi / 180
                let across = CGVector(dx: -sin(slant), dy: cos(slant))
                // Marker color is opaque, like the pen: flat and even where
                // its strokes overlap. Watercolor goes on see-through.
                let ink: PKInk.InkType = style.isWash ? .watercolor : .pen
                pen.ink = PKInk(ink, color: paint)
                pen.width = brush
                for line in brushLines(closed, width: brush, across: across) {
                    handLine(line, size: brush * 6, pen: &pen, random: &random)
                    pen.pause(0.03)
                }
                if let shade = style.shade {
                    // Toward the shadow side, for a sense of its roundness:
                    // a band of deeper marker over the far part, or two
                    // soft layers of wash, the deeper one at the edge.
                    pen.ink = PKInk(ink, color: deeper(paint))
                    pen.width = brush * 0.8
                    let layers: [CGFloat] = style.isWash ? [0.5, 0.78] : [0.62]
                    for from in layers {
                        for line in brushLines(closed, width: brush * 0.8, across: shade, from: from) {
                            handLine(line, size: brush * 6, pen: &pen, random: &random)
                            pen.pause(0.03)
                        }
                    }
                }
                pen.pause(0.12)
            }
            guard style.hasLine else { continue }
            pen.ink = PKInk(.pen, color: lineColor)
            pen.width = penWidth * style.weight
            let lines = style.isDashed
                ? item.paths.flatMap { dashes(of: $0, dash: max(pen.width * 4, 5), gap: max(pen.width * 3, 4)) }
                : item.paths
            for line in lines {
                handLine(line, size: nil, pen: &pen, random: &random)
                pen.pause(style.isDashed ? 0.04 : 0.15)
            }
        }
        return pen
    }

    /// Back-and-forth brush lines painting the inside of `shapes` (closed
    /// outlines in page points; a shape inside another is a hole in it), a
    /// brush `width` wide, kept just inside the outline. The lines run
    /// across `across` and the brush moves along it, row by row. `from`
    /// (0 to 1): start this far along the shape in that direction, to
    /// paint only its far side (its shadow).
    private static func brushLines(_ shapes: [[CGPoint]], width: CGFloat, across: CGVector, from: CGFloat = 0) -> [[CGPoint]] {
        let length = hypot(across.dx, across.dy)
        guard length > 0.0001, width > 0 else { return [] }
        // Turned so the rows run across: y along `across`, x along the rows.
        let a = CGVector(dx: across.dx / length, dy: across.dy / length)
        let u = CGVector(dx: a.dy, dy: -a.dx)
        let turned = shapes.map { shape in shape.map { CGPoint(x: $0.x * u.dx + $0.y * u.dy, y: $0.x * a.dx + $0.y * a.dy) } }
        let ys = turned.joined().map(\.y)
        guard let low = ys.min(), let high = ys.max(), high > low else { return [] }
        let spacing = width * 0.62
        var rows: [CGFloat] = []
        let start = low + (high - low) * min(max(from, 0), 1)
        if high - start < width {
            rows = [(start + high) / 2]
        } else {
            var y = start + width * 0.45
            while y <= high - width * 0.35 {
                rows.append(y)
                y += spacing
            }
        }
        // Each row's stretches inside the shapes (even-odd), chained into
        // zigzags: a stretch carries on the stretch above it it overlaps.
        var open: [(points: [CGPoint], span: (CGFloat, CGFloat), forward: Bool)] = []
        var done: [[CGPoint]] = []
        for y in rows {
            var xs: [CGFloat] = []
            for shape in turned where shape.count > 2 {
                for index in shape.indices {
                    let p = shape[index], q = shape[(index + 1) % shape.count]
                    guard (p.y <= y && y < q.y) || (q.y <= y && y < p.y) else { continue }
                    xs.append(p.x + (y - p.y) * (q.x - p.x) / (q.y - p.y))
                }
            }
            xs.sort()
            var next: [(points: [CGPoint], span: (CGFloat, CGFloat), forward: Bool)] = []
            var pair = 0
            while pair + 1 < xs.count {
                let inset = width * 0.42
                var left = xs[pair] + inset, right = xs[pair + 1] - inset
                pair += 2
                if right - left < width * 0.15 {
                    // Narrower than the brush: a dab in the middle.
                    guard xs[pair - 1] - xs[pair - 2] > width * 0.5 else { continue }
                    let middle = (xs[pair - 2] + xs[pair - 1]) / 2
                    left = middle - width * 0.08
                    right = middle + width * 0.08
                }
                if let index = open.firstIndex(where: { $0.span.0 < right && left < $0.span.1 }) {
                    var chain = open.remove(at: index)
                    chain.forward.toggle()
                    chain.points += chain.forward ? [CGPoint(x: left, y: y), CGPoint(x: right, y: y)] : [CGPoint(x: right, y: y), CGPoint(x: left, y: y)]
                    chain.span = (left, right)
                    next.append(chain)
                } else {
                    next.append(([CGPoint(x: left, y: y), CGPoint(x: right, y: y)], (left, right), true))
                }
            }
            done += open.map { $0.points }
            open = next
        }
        done += open.map { $0.points }
        // Back onto the page.
        return done.map { line in line.map { CGPoint(x: $0.x * u.dx + $0.y * a.dx, y: $0.x * u.dy + $0.y * a.dy) } }
    }

    /// A path as dashes, `dash` long with `gap` between them.
    private static func dashes(of path: [CGPoint], dash: CGFloat, gap: CGFloat) -> [[CGPoint]] {
        let period = dash + gap
        var result: [[CGPoint]] = []
        var current: [CGPoint] = []
        for sample in resample(path, step: max(dash / 6, 0.5)) {
            if sample.s.truncatingRemainder(dividingBy: period) < dash {
                current.append(sample.point)
            } else if !current.isEmpty {
                result.append(current)
                current = []
            }
        }
        if !current.isEmpty { result.append(current) }
        return result.filter { $0.count > 1 }
    }

    /// The paint for a wash meant to show as `color`. Watercolor goes on
    /// see-through, so a pale color (the soft tints she's asked for) is
    /// mixed richer and deeper, in the same hue, or it hardly shows on white
    /// paper: her brush moved, and nothing seemed to be there. Nil for
    /// near-white, which would show as nothing at all: no wash.
    private static func pigment(_ color: UIColor) -> UIColor? {
        guard PalInkReading.lightness(of: color) > 0.6 else { return color }
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        guard color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else { return color }
        // Near white: nothing to see. A pale gray: a soft gray wash.
        guard saturation > 0.08 else { return brightness > 0.93 ? nil : UIColor(white: 0.6, alpha: 1) }
        let richer = max(saturation, 0.42)
        var level = min(brightness, 0.9)
        var mixed = UIColor(hue: hue, saturation: richer, brightness: level, alpha: 1)
        while PalInkReading.lightness(of: mixed) > 0.6, level > 0.4 {
            level -= 0.03
            mixed = UIColor(hue: hue, saturation: richer, brightness: level, alpha: 1)
        }
        return mixed
    }

    /// The marker for a fill meant to show as `color`: the bright,
    /// saturated color of a whiteboard marker. A pale tint is drawn in a
    /// bolder marker of the same hue, so the part stands out from the
    /// white page and from its neighbors, the way lecture drawings color
    /// each structure in. Nil for near-white, which would show as nothing.
    private static func markerColor(_ color: UIColor) -> UIColor? {
        guard PalInkReading.lightness(of: color) > 0.72 else { return color }
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        guard color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else { return color }
        // Near white: nothing to see. A pale gray: a mid-gray marker.
        guard saturation > 0.08 else { return brightness > 0.93 ? nil : UIColor(white: 0.62, alpha: 1) }
        // Bolder first, keeping it bright (a pale pink becomes a pink
        // marker); then only a touch deeper if it's still too light to see,
        // which only a yellow is: deeper still, it would turn olive.
        let bolder = max(saturation, 0.6)
        var level = min(brightness, 0.97)
        var marker = UIColor(hue: hue, saturation: bolder, brightness: level, alpha: 1)
        while PalInkReading.lightness(of: marker) > 0.85, level > 0.45 {
            level -= 0.03
            marker = UIColor(hue: hue, saturation: bolder, brightness: level, alpha: 1)
        }
        return marker
    }

    /// A deeper shade of a paint color, for its shadow side.
    private static func deeper(_ color: UIColor) -> UIColor {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        guard color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else { return color }
        return UIColor(hue: hue, saturation: min(saturation * 1.15 + 0.05, 1), brightness: brightness * 0.78, alpha: alpha)
    }


    /// One sketch stroke's pen lines, in the drawing's own units.
    private static func sketchPaths(_ text: String) -> [[CGPoint]] {
        // Commands and numbers however they're spaced: "M10,20L30 40" → M 10 20 L 30 40.
        var spaced = ""
        var previous: Character = " "
        for character in text {
            if character.isLetter {
                spaced += " \(character.uppercased()) "
            } else if character == "," || character.isWhitespace {
                spaced += " "
            } else if character == "-" && (previous.isNumber || previous == ".") {
                spaced += " -"
            } else {
                spaced.append(character)
            }
            previous = character
        }
        let tokens = spaced.split(separator: " ")
        guard let first = tokens.first else { return [] }
        guard isNumber(first) else { return parsePath(tokens[...], spacing: 1, repeatsCommands: true) }
        // Plain numbers: a smooth line through the points.
        let values = tokens.compactMap { Double($0) }.filter(\.isFinite).map { CGFloat($0) }
        var points: [CGPoint] = []
        var index = 0
        while index + 1 < values.count {
            points.append(CGPoint(x: values[index], y: values[index + 1]))
            index += 2
        }
        return points.isEmpty ? [] : [smoothLine(through: points, spacing: 1)]
    }

    /// A token that starts a number, like "12", "-.5" or "+3".
    private static func isNumber(_ token: Substring) -> Bool {
        guard let first = token.first else { return false }
        return first.isNumber || first == "-" || first == "+" || first == "."
    }

    /// A smooth line through the points (Catmull–Rom), going all the way
    /// round when it ends where it began.
    private static func smoothLine(through points: [CGPoint], spacing: CGFloat) -> [CGPoint] {
        guard points.count > 2, let first = points.first, let last = points.last else { return points }
        let closed = points.count > 3 && distance(first, last) < spacing * 0.5
        let knots = closed ? Array(points.dropLast()) : points
        let count = knots.count
        func knot(_ index: Int) -> CGPoint {
            closed ? knots[(index % count + count) % count] : knots[min(max(index, 0), count - 1)]
        }
        func blend(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ t: CGFloat) -> CGFloat {
            let linear = c - a
            let square = 2 * a - 5 * b + 4 * c - d
            let cube = 3 * (b - c) + d - a
            return 0.5 * (2 * b + linear * t + square * t * t + cube * t * t * t)
        }
        var line = [knots[0]]
        for index in 0..<(closed ? count : count - 1) {
            let a = knot(index - 1), b = knot(index), c = knot(index + 1), d = knot(index + 2)
            let steps = max(2, Int((distance(b, c) / spacing).rounded(.up)))
            for step in 1...steps {
                let t = CGFloat(step) / CGFloat(steps)
                line.append(CGPoint(x: blend(a.x, b.x, c.x, d.x, t), y: blend(a.y, b.y, c.y, d.y, t)))
            }
        }
        return line
    }

    /// The mark's strokes in page points, before the hand's wander.
    private static func shape(of kind: Mark, around rect: CGRect, baseline: CGFloat?, rightToLeft: Bool, to target: CGPoint?, penWidth: CGFloat, random: inout SplitMix64) -> [[CGPoint]] {
        let pad = min(max(penWidth * 2, min(rect.width, rect.height) * 0.15, 5), 16)
        // Under the letters: just under their baseline (through the tails),
        // or else just under the whole rect.
        let line: CGFloat
        if let baseline {
            line = baseline + max(penWidth * 1.1, (baseline - rect.minY) * 0.16)
        } else {
            line = rect.maxY + max(penWidth * 1.5, rect.height * 0.08 + 1.5)
        }
        switch kind {
        case .circle:
            return [loop(around: rect, pad: pad, random: &random)]
        case .underline:
            return [underline(rect, at: line, inset: 0, pad: pad, random: &random)]
        case .doubleUnderline:
            let first = underline(rect, at: line, inset: 0, pad: pad, random: &random)
            let second = underline(rect, at: line + max(penWidth * 2.6, 4), inset: rect.width * 0.04, pad: pad, random: &random)
            return [first, second]
        case .strike:
            let y = rect.midY + random.signed() * rect.height * 0.05
            let tilt = random.signed() * min(rect.height * 0.08, 3)
            let bow = random.signed() * 1.5
            return [straight(CGPoint(x: rect.minX - pad * 0.25, y: y - tilt), CGPoint(x: rect.maxX + pad * 0.25, y: y + tilt), bow: bow)]
        case .box:
            return [box(around: rect, pad: pad, random: &random)]
        case .bracket:
            return [brace(beside: rect, pad: pad)]
        case .check:
            let size = min(max(rect.height * 0.9, 12), 44)
            let x = rightToLeft ? rect.minX - pad * 0.8 - size * 0.92 : rect.maxX + pad * 0.8, y = rect.midY
            let corner = CGPoint(x: x + size * 0.32, y: y + size * 0.38)
            let end = CGPoint(x: x + size * (0.92 + random.signed() * 0.05), y: y - size * 0.6)
            var path = straight(CGPoint(x: x, y: y - size * 0.04), corner, bow: size * 0.02)
            path += quadratic(corner, CGPoint(x: x + size * 0.52, y: y - size * 0.04), end, spacing: 4)
            return [path]
        case .cross:
            let size = min(max(rect.height * 0.75, 10), 36)
            let x = rightToLeft ? rect.minX - pad * 0.8 - size : rect.maxX + pad * 0.8, y = rect.midY
            let firstBow = random.signed() * size * 0.03
            let secondBow = random.signed() * size * 0.03
            return [
                straight(CGPoint(x: x, y: y - size / 2), CGPoint(x: x + size, y: y + size / 2), bow: firstBow),
                straight(CGPoint(x: x + size * 0.96, y: y - size * 0.52), CGPoint(x: x + size * 0.04, y: y + size * 0.5), bow: secondBow),
            ]
        case .arrow:
            return arrow(from: rect, to: target, pad: pad, penWidth: penWidth, random: &random)
        }
    }

    /// A straight-ish line from `a` to `b`, bowed sideways by `bow` points in the middle.
    private static func straight(_ a: CGPoint, _ b: CGPoint, bow: CGFloat = 0) -> [CGPoint] {
        let length = distance(a, b)
        guard length > 0.001, abs(bow) > 0.01 else { return [a, b] }
        let normalX = -(b.y - a.y) / length, normalY = (b.x - a.x) / length
        let count = max(4, Int(length / 5))
        return (0...count).map { index in
            let t = CGFloat(index) / CGFloat(count)
            let lift = bow * sin(.pi * t)
            let point = mix(a, b, t)
            return CGPoint(x: point.x + normalX * lift, y: point.y + normalY * lift)
        }
    }

    /// One loose loop around the rect that ends a little past where it began.
    private static func loop(around rect: CGRect, pad: CGFloat, random: inout SplitMix64) -> [CGPoint] {
        let radiusX = rect.width * 0.56 + pad, radiusY = rect.height * 0.6 + pad
        let tilt = random.signed() * 0.05
        let start = (100 + random.signed() * 25) * .pi / 180
        let sweep = 2 * .pi + 0.3 + random.unit() * 0.25
        let lumpPhase = random.unit() * 2 * .pi, ripplePhase = random.unit() * 2 * .pi
        let count = max(48, Int(2 * .pi * ((radiusX * radiusX + radiusY * radiusY) / 2).squareRoot() / 4))
        let cosTilt = cos(tilt), sinTilt = sin(tilt)
        return (0...count).map { index in
            let t = CGFloat(index) / CGFloat(count)
            let angle = start + sweep * t
            // Starts just inside and ends just outside, so the overshoot shows.
            let reach = (0.98 + 0.07 * t) * (1 + 0.025 * sin(2 * angle + lumpPhase) + 0.015 * sin(3 * angle + ripplePhase))
            let x = radiusX * reach * cos(angle), y = -radiusY * reach * sin(angle)
            return CGPoint(x: rect.midX + x * cosTilt - y * sinTilt, y: rect.midY + x * sinTilt + y * cosTilt)
        }
    }

    /// A line under `rect`'s width, at page y `y`.
    private static func underline(_ rect: CGRect, at y: CGFloat, inset: CGFloat, pad: CGFloat, random: inout SplitMix64) -> [CGPoint] {
        // The hand's slip, kept small next to small print.
        let slip = min(max(rect.height * 0.1, 0.4), 1.5)
        let start = CGPoint(x: rect.minX - pad * 0.3 + inset + random.signed() * 2, y: y + random.signed() * slip * 0.7)
        let end = CGPoint(x: rect.maxX + pad * 0.3 - inset + random.signed() * 2, y: y + random.signed() * slip)
        return straight(start, end, bow: random.signed() * min(3, slip * 1.5, max(rect.width * 0.01, 0.5)))
    }

    /// A rectangle in one stroke, running on a little past its first corner.
    private static func box(around rect: CGRect, pad: CGFloat, random: inout SplitMix64) -> [CGPoint] {
        let frame = rect.insetBy(dx: -pad, dy: -pad)
        let jitter = min(pad * 0.3, 3)
        var corners: [CGPoint] = []
        for (x, y) in [(frame.minX, frame.minY), (frame.maxX, frame.minY), (frame.maxX, frame.maxY), (frame.minX, frame.maxY)] {
            corners.append(CGPoint(x: x + random.signed() * jitter, y: y + random.signed() * jitter))
        }
        let begin = mix(corners[0], corners[1], 0.05)
        let over = mix(corners[0], corners[1], 0.16 + random.unit() * 0.06)
        let bow = min(max(frame.width, frame.height) * 0.01, 2.5)
        var path = [begin]
        for (a, b) in [(begin, corners[1]), (corners[1], corners[2]), (corners[2], corners[3]), (corners[3], corners[0])] {
            path += straight(a, b, bow: random.signed() * bow).dropFirst()
        }
        path += straight(corners[0], CGPoint(x: over.x, y: over.y + 1.5)).dropFirst()
        return path
    }

    /// A curly brace just left of the rect, as tall as it.
    private static func brace(beside rect: CGRect, pad: CGFloat) -> [CGPoint] {
        let top = rect.minY - pad * 0.4, bottom = rect.maxY + pad * 0.4
        let height = bottom - top
        let width = min(max(height * 0.12, 6), 18)
        let right = rect.minX - pad * 0.6
        let spine = right - width * 0.5
        let tip = right - width
        let middle = (top + bottom) / 2
        let curl = min(width * 0.9, height * 0.2)
        var path = [CGPoint(x: right, y: top)]
        path += quadratic(path[0], CGPoint(x: spine, y: top), CGPoint(x: spine, y: top + curl), spacing: 3)
        path.append(CGPoint(x: spine, y: middle - curl))
        path += quadratic(CGPoint(x: spine, y: middle - curl), CGPoint(x: spine, y: middle), CGPoint(x: tip, y: middle), spacing: 3)
        path += quadratic(CGPoint(x: tip, y: middle), CGPoint(x: spine, y: middle), CGPoint(x: spine, y: middle + curl), spacing: 3)
        path.append(CGPoint(x: spine, y: bottom - curl))
        path += quadratic(CGPoint(x: spine, y: bottom - curl), CGPoint(x: spine, y: bottom), CGPoint(x: right, y: bottom), spacing: 3)
        return path
    }

    /// A shaft and two head strokes. With `target`, it runs from the rect
    /// (its edge, or its middle when the target is inside) to the target;
    /// without one, it comes in from the upper-left and points at the rect.
    private static func arrow(from rect: CGRect, to target: CGPoint?, pad: CGFloat, penWidth: CGFloat, random: inout SplitMix64) -> [[CGPoint]] {
        let frame = rect.insetBy(dx: -pad * 0.6, dy: -pad * 0.6)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let tip: CGPoint
        var tail: CGPoint
        if let target {
            tip = target
            tail = frame.contains(target) ? center : exitPoint(of: frame, from: center, toward: target)
        } else {
            let reach = min(max(rect.height * 1.8, 40), 110)
            tail = CGPoint(x: rect.minX - reach * 0.8, y: rect.minY - reach * 0.6)
            tip = exitPoint(of: frame, from: center, toward: tail)
        }
        if distance(tail, tip) < 8 {
            tail = CGPoint(x: tip.x - 24, y: tip.y - 18)
        }
        let length = distance(tail, tip)
        let shaft = straight(tail, tip, bow: random.signed() * length * 0.05)
        // Which way the shaft runs into the tip, pointing back along it.
        let back = shaft[max(0, shaft.count - 3)]
        let backLength = max(distance(back, tip), 0.001)
        let backX = (back.x - tip.x) / backLength, backY = (back.y - tip.y) / backLength
        let head = min(max(length * 0.2, 8 + penWidth * 2), 24)
        let spread = (26 + random.signed() * 4) * .pi / 180
        func barb(_ angle: CGFloat) -> CGPoint {
            CGPoint(x: tip.x + head * (backX * cos(angle) - backY * sin(angle)),
                    y: tip.y + head * (backX * sin(angle) + backY * cos(angle)))
        }
        return [shaft, straight(barb(spread), tip), straight(barb(-spread), tip)]
    }

    /// Where a line from `center` toward `target` leaves `rect` (or `target`
    /// itself, if that comes first).
    private static func exitPoint(of rect: CGRect, from center: CGPoint, toward target: CGPoint) -> CGPoint {
        let dx = target.x - center.x, dy = target.y - center.y
        var t = CGFloat.infinity
        if dx > 0 { t = min(t, (rect.maxX - center.x) / dx) } else if dx < 0 { t = min(t, (rect.minX - center.x) / dx) }
        if dy > 0 { t = min(t, (rect.maxY - center.y) / dy) } else if dy < 0 { t = min(t, (rect.minY - center.y) / dy) }
        guard t.isFinite else { return center }
        t = min(max(t, 0), 1)
        return CGPoint(x: center.x + dx * t, y: center.y + dy * t)
    }

    // MARK: The letters

    /// One character's shape, in capital-letter heights, with the baseline
    /// at y = 0 and y pointing up.
    private struct Glyph: Sendable {
        /// How far on the next letter starts (its width and the space after it).
        let advance: CGFloat
        /// How much it leans forward as it's written (tan of the angle).
        let slant: CGFloat
        /// Its pen strokes, in the order they're written.
        let strokes: [[CGPoint]]
        /// Where its ink lies, leaning as written. Nil for a space.
        let ink: Extent?
        /// The middle of its ink, side to side, before the lean.
        let middle: CGFloat

        init(advance: CGFloat, slant: CGFloat, strokes: [[CGPoint]]) {
            self.advance = advance
            self.slant = slant
            self.strokes = strokes
            var box: Extent?
            var left = CGFloat.infinity, right = -CGFloat.infinity
            for point in strokes.joined() {
                let x = point.x + point.y * slant
                let here = Extent(minX: x, maxX: x, minY: point.y, maxY: point.y)
                box = box?.union(here) ?? here
                left = min(left, point.x)
                right = max(right, point.x)
            }
            ink = box
            middle = left <= right ? (left + right) / 2 : advance / 2
        }
    }

    /// The handwriting font her letters are traced from: Bradley Hand, which
    /// looks like quick, tidy handwriting with a felt-tip pen, or else
    /// Noteworthy. Both come with iPadOS; with neither, she writes with the
    /// drawn letters below.
    private struct HandFont: Sendable {
        let font: PalGlyphTracer.Font
        /// How thick its line is, in capital-letter heights.
        let thickness: CGFloat
        /// The space between words, in capital-letter heights.
        let space: CGFloat
    }

    private static let handFont: HandFont? = {
        guard let font = PalGlyphTracer.font(named: ["BradleyHandITCTT-Bold", "Noteworthy-Light"]) else { return nil }
        // Its line, from a few plain letters.
        let samples: [Character] = ["n", "o", "l", "e", "H"]
        let widths = samples.compactMap { PalGlyphTracer.trace($0, in: font)?.thickness }.sorted()
        guard !widths.isEmpty else { return nil }
        return HandFont(
            font: font,
            thickness: min(max(widths[widths.count / 2], 0.04), 0.25),
            space: PalGlyphTracer.advance(of: " ", in: font) ?? 0.3
        )
    }()

    /// Letters already traced, shared by every writer (nil: the font doesn't
    /// have it, or it didn't trace well).
    private static let tracedLetters = OSAllocatedUnfairLock<[Character: Glyph?]>(initialState: [:])

    /// A character's shape traced from the handwriting font, the first time
    /// it's needed. Nil when there's no font or it doesn't have the character.
    private static func tracedGlyph(for character: Character) -> Glyph? {
        guard let handFont else { return nil }
        if let known = tracedLetters.withLock({ $0[character] }) { return known }
        let glyph = PalGlyphTracer.trace(character, in: handFont.font).map { letter in
            Glyph(advance: letter.advance, slant: 0, strokes: letter.strokes)
        }
        tracedLetters.withLock { $0[character] = .some(glyph) }
        return glyph
    }

    /// The space between words: the font's own, a touch wider (writing by
    /// hand spreads out), or the drawn letters' one.
    private static let wordSpace = Glyph(
        advance: handFont.map { max($0.space, 0.25) * 1.15 } ?? (0.2 + letterGap),
        slant: 0,
        strokes: []
    )
    /// The drawn letters' space.
    private static let space = Glyph(advance: 0.2 + letterGap, slant: slant, strokes: [])
    /// What a character no font knows becomes: a small gap.
    private static let gap = Glyph(advance: 0.3 + letterGap, slant: slant, strokes: [])
    /// How finely curves are cut into straight bits, in capital-letter heights.
    private static let flatness: CGFloat = 0.025

    /// Every drawn character's shape, read from `glyphSource` once.
    private static let glyphTable: [Character: Glyph] = makeGlyphTable()

    /// The drawn letters: neat, slightly rounded print, one pen line per
    /// stroke, for what the handwriting font lacks (arrows, Greek, math
    /// signs) or when there's no such font.
    ///
    /// Each line is a character, its width, then its strokes in the order a
    /// person writes them. Units are capital-letter heights: the baseline is
    /// at 0, capitals and ascenders reach 1, lowercase letters 0.62 and
    /// descenders -0.32. `M x y` puts the pen down, `L x y` draws a line,
    /// `Q cx cy x y` and `C c1x c1y c2x c2y x y` draw curves,
    /// `A cx cy rx ry start sweep` draws part of an ellipse (degrees,
    /// counterclockwise from the right) and `|` lifts the pen.
    private static let glyphSource = #"""
        ! 0.2 M .1 1 L .1 .3 M .09 .04 L .11 0
        " 0.32 M .08 1 L .08 .74 M .24 1 L .24 .74
        # 0.6 M .24 .9 L .16 .1 M .48 .9 L .4 .1 M .04 .64 L .58 .64 M .02 .36 L .56 .36
        $ 0.58 M .5 .76 C .45 .84 .37 .87 .29 .87 C .17 .87 .08 .8 .08 .69 C .08 .58 .18 .54 .29 .5 C .42 .46 .52 .41 .52 .29 C .52 .18 .42 .12 .29 .12 C .19 .12 .1 .16 .06 .23 M .3 1 L .3 -.02
        % 0.64 A .14 .82 .12 .16 90 365 M .56 1 L .08 0 | A .5 .18 .12 .16 90 365
        & 0.7 M .66 0 L .24 .58 C .14 .7 .12 .78 .12 .84 C .12 .94 .2 1 .3 1 C .4 1 .47 .94 .47 .85 C .47 .74 .38 .67 .26 .6 C .12 .52 .04 .42 .04 .27 C .04 .1 .16 0 .32 0 C .46 0 .56 .08 .66 .3
        ' 0.2 M .1 1 L .1 .74
        ( 0.28 M .26 1.04 C .1 .86 .04 .64 .04 .4 C .04 .16 .1 -.06 .26 -.22
        ) 0.28 M .02 1.04 C .18 .86 .24 .64 .24 .4 C .24 .16 .18 -.06 .02 -.22
        * 0.5 M .25 .96 L .25 .5 M .05 .86 L .45 .6 M .45 .86 L .05 .6
        + 0.6 M .04 .38 L .56 .38 M .3 .66 L .3 .1
        , 0.16 M .1 .05 Q .1 -.06 .03 -.16
        - 0.4 M .04 .38 L .36 .38
        . 0.14 M .06 .03 L .09 0
        / 0.48 M .44 1 L .04 -.1
        0 0.54 A .27 .5 .25 .5 95 365
        1 0.36 M .08 .8 L .28 1 L .28 0
        2 0.66 M .06 .78 C .1 .93 .22 1 .34 1 C .5 1 .6 .9 .6 .76 C .6 .6 .48 .48 .3 .3 L .04 0 L .62 0
        3 0.68 M .06 .88 C .14 .97 .24 1 .34 1 C .5 1 .6 .91 .6 .77 C .6 .62 .48 .54 .3 .54 C .52 .54 .64 .44 .64 .27 C .64 .1 .5 0 .32 0 C .2 0 .1 .04 .03 .13
        4 0.68 M .5 1 L .04 .32 L .66 .32 M .5 1 L .5 0
        5 0.68 M .14 1 L .1 .56 C .18 .62 .27 .64 .35 .64 C .52 .64 .64 .52 .64 .33 C .64 .13 .51 0 .33 0 C .2 0 .1 .05 .03 .14 M .14 1 L .58 1
        6 0.66 M .55 .93 C .49 .98 .42 1 .35 1 C .16 1 .05 .8 .05 .5 C .05 .2 .15 0 .34 0 C .51 0 .62 .12 .62 .3 C .62 .48 .5 .6 .34 .6 C .2 .6 .1 .52 .06 .4
        7 0.64 M .04 1 L .62 1 L .24 0
        8 0.68 M .56 .82 C .56 .93 .46 1 .33 1 C .2 1 .1 .93 .1 .8 C .1 .66 .22 .6 .34 .55 C .5 .49 .62 .4 .62 .25 C .62 .1 .5 0 .34 0 C .18 0 .06 .1 .06 .25 C .06 .4 .18 .49 .34 .55 C .46 .6 .56 .68 .56 .82
        9 0.62 A .32 .7 .26 .3 0 360 L .58 0
        : 0.14 M .06 .5 L .09 .47 M .06 .03 L .09 0
        ; 0.16 M .07 .5 L .1 .47 M .1 .05 Q .1 -.06 .03 -.16
        < 0.6 M .54 .7 L .06 .38 L .54 .06
        = 0.56 M .04 .5 L .52 .5 M .04 .26 L .52 .26
        > 0.6 M .06 .7 L .54 .38 L .06 .06
        ? 0.6 M .06 .78 C .1 .92 .2 1 .32 1 C .47 1 .56 .9 .56 .77 C .56 .62 .44 .55 .34 .48 C .3 .45 .3 .38 .3 .3 M .29 .04 L .31 0
        @ 0.88 A .44 .42 .14 .18 20 340 M .58 .6 L .58 .32 C .58 .22 .62 .2 .68 .2 C .78 .2 .84 .32 .84 .46 C .84 .74 .66 .9 .44 .9 C .2 .9 .04 .72 .04 .46 C .04 .2 .22 .02 .44 .02 C .54 .02 .62 .05 .7 .1
        A 0.68 M .02 0 L .34 1 L .66 0 M .14 .36 L .54 .36
        B 0.68 M .06 1 L .06 0 M .06 1 L .34 1 C .5 1 .58 .92 .58 .78 C .58 .62 .48 .55 .34 .55 L .06 .55 M .34 .55 C .54 .55 .64 .46 .64 .28 C .64 .1 .52 0 .34 0 L .06 0
        C 0.74 A .44 .5 .42 .5 50 260
        D 0.76 M .06 1 L .06 0 M .06 1 L .3 1 C .58 1 .72 .8 .72 .5 C .72 .2 .58 0 .3 0 L .06 0
        E 0.62 M .58 1 L .06 1 L .06 0 L .6 0 M .06 .52 L .48 .52
        F 0.6 M .58 1 L .06 1 L .06 0 M .06 .54 L .48 .54
        G 0.9 A .46 .5 .44 .5 48 272 L .8 .44 L .52 .44
        H 0.72 M .06 1 L .06 0 M .66 1 L .66 0 M .06 .52 L .66 .52
        I 0.4 M .02 1 L .38 1 M .2 1 L .2 0 M .02 0 L .38 0
        J 0.62 M .56 1 L .56 .3 C .56 .1 .46 0 .3 0 C .14 0 .04 .1 .02 .26
        K 0.68 M .06 1 L .06 0 M .62 1 L .06 .4 M .27 .62 L .66 0
        L 0.58 M .06 1 L .06 0 L .54 0
        M 0.84 M .04 0 L .1 1 L .42 .3 L .74 1 L .8 0
        N 0.72 M .06 0 L .06 1 L .66 0 L .66 1
        O 0.9 A .45 .5 .43 .5 95 368
        P 0.66 M .06 0 L .06 1 L .34 1 C .52 1 .62 .9 .62 .74 C .62 .58 .52 .48 .34 .48 L .06 .48
        Q 0.9 A .45 .5 .43 .5 95 368 M .56 .24 L .84 -.06
        R 0.7 M .06 0 L .06 1 L .34 1 C .52 1 .62 .9 .62 .75 C .62 .6 .52 .5 .34 .5 L .06 .5 M .3 .5 L .66 0
        S 0.7 M .62 .86 C .56 .96 .46 1 .34 1 C .18 1 .06 .92 .06 .76 C .06 .6 .2 .55 .34 .5 C .52 .44 .66 .38 .66 .22 C .66 .07 .52 0 .34 0 C .2 0 .09 .05 .03 .16
        T 0.68 M .02 1 L .66 1 M .34 1 L .34 0
        U 0.72 M .06 1 L .06 .32 C .06 .12 .18 0 .36 0 C .54 0 .66 .12 .66 .32 L .66 1
        V 0.68 M .02 1 L .34 0 L .66 1
        W 0.88 M .02 1 L .22 0 L .44 .72 L .66 0 L .86 1
        X 0.66 M .04 1 L .62 0 M .62 1 L .04 0
        Y 0.64 M .02 1 L .32 .5 M .62 1 L .32 .5 L .32 0
        Z 0.68 M .04 1 L .62 1 L .04 0 L .64 0
        [ 0.3 M .26 1.04 L .06 1.04 L .06 -.2 L .26 -.2
        \ 0.48 M .04 1 L .44 -.1
        ] 0.3 M .04 1.04 L .24 1.04 L .24 -.2 L .04 -.2
        ^ 0.52 M .06 .7 L .26 1 L .46 .7
        _ 0.56 M 0 -.12 L .56 -.12
        ` 0.22 M .06 1 L .16 .84
        a 0.54 A .26 .31 .25 .31 20 340 M .52 .62 L .52 0
        b 0.52 M .04 1 L .04 0 | A .28 .31 .24 .31 160 -340
        c 0.5 A .26 .31 .26 .31 45 270
        d 0.54 A .26 .31 .25 .31 20 340 M .52 1 L .52 0
        e 0.54 M .04 .33 L .52 .34 A .27 .31 .25 .31 5 310
        f 0.44 M .44 .93 C .4 .99 .34 1 .29 1 C .21 1 .16 .94 .16 .84 L .16 0 M .02 .62 L .36 .62
        g 0.54 A .26 .33 .25 .29 20 340 M .52 .62 L .52 -.14 C .52 -.28 .43 -.33 .3 -.33 C .18 -.33 .09 -.28 .05 -.2
        h 0.52 M .04 1 L .04 0 M .04 .4 C .1 .56 .2 .62 .29 .62 C .42 .62 .48 .54 .48 .4 L .48 0
        i 0.12 M .06 .62 L .06 0 M .05 .84 L .07 .87
        j 0.3 M .24 .62 L .24 -.16 C .24 -.28 .18 -.33 .11 -.33 C .06 -.33 .02 -.31 0 -.27 M .23 .84 L .25 .87
        k 0.48 M .04 1 L .04 0 M .42 .62 L .06 .26 M .17 .37 L .46 0
        l 0.18 M .06 1 L .06 .1 C .06 .03 .1 0 .16 .01
        m 0.74 M .04 .62 L .04 0 M .04 .42 C .08 .56 .15 .62 .23 .62 C .33 .62 .37 .54 .37 .42 L .37 0 M .37 .42 C .41 .56 .48 .62 .56 .62 C .66 .62 .7 .54 .7 .42 L .7 0
        n 0.5 M .04 .62 L .04 0 M .04 .42 C .08 .56 .16 .62 .26 .62 C .39 .62 .46 .54 .46 .4 L .46 0
        o 0.54 A .27 .31 .27 .31 80 365
        p 0.52 M .04 .62 L .04 -.32 | A .28 .31 .24 .31 160 -340
        q 0.58 A .26 .31 .25 .31 20 340 M .52 .62 L .52 -.3 Q .53 -.34 .6 -.28
        r 0.42 M .04 .62 L .04 0 M .04 .38 C .09 .54 .18 .62 .3 .62 C .35 .62 .39 .61 .42 .58
        s 0.48 M .43 .55 C .38 .61 .31 .62 .24 .62 C .13 .62 .05 .57 .05 .47 C .05 .37 .14 .34 .24 .31 C .36 .28 .45 .24 .45 .14 C .45 .04 .36 0 .24 0 C .15 0 .07 .03 .03 .09
        t 0.4 M .18 .9 L .18 .1 C .18 .03 .22 0 .28 0 C .32 0 .35 .01 .38 .03 M .02 .62 L .36 .62
        u 0.5 M .04 .62 L .04 .22 C .04 .08 .12 0 .24 0 C .36 0 .45 .08 .46 .22 M .46 .62 L .46 0
        v 0.48 M .02 .62 L .24 0 L .46 .62
        w 0.66 M .02 .62 L .17 0 L .33 .5 L .49 0 L .64 .62
        x 0.48 M .04 .62 L .44 0 M .44 .62 L .04 0
        y 0.5 M .03 .62 L .25 .02 M .47 .62 L .14 -.26 Q .11 -.32 .04 -.32
        z 0.5 M .04 .62 L .44 .62 L .04 0 L .46 0
        { 0.34 M .3 1.04 C .2 1.04 .16 1 .16 .9 L .16 .52 C .16 .45 .12 .42 .04 .41 C .12 .4 .16 .37 .16 .3 L .16 -.1 C .16 -.18 .2 -.2 .3 -.2
        | 0.2 M .1 1.04 L .1 -.2
        } 0.34 M .04 1.04 C .14 1.04 .18 1 .18 .9 L .18 .52 C .18 .45 .22 .42 .3 .41 C .22 .4 .18 .37 .18 .3 L .18 -.1 C .18 -.18 .14 -.2 .04 -.2
        ~ 0.54 M .04 .34 C .1 .44 .18 .46 .26 .4 C .34 .34 .42 .36 .5 .46
        \#u{00D7} 0.54 M .08 .62 L .46 .16 M .46 .62 L .08 .16
        \#u{00F7} 0.56 M .04 .38 L .52 .38 M .27 .62 L .29 .6 M .27 .16 L .29 .14
        \#u{00B1} 0.6 M .04 .5 L .56 .5 M .3 .76 L .3 .24 M .04 .06 L .56 .06
        \#u{2264} 0.58 M .52 .8 L .06 .56 L .52 .32 M .06 .14 L .52 .14
        \#u{2265} 0.58 M .06 .8 L .52 .56 L .06 .32 M .06 .14 L .52 .14
        \#u{2260} 0.56 M .04 .5 L .52 .5 M .04 .26 L .52 .26 M .42 .7 L .14 .06
        \#u{2248} 0.54 M .04 .46 C .1 .56 .18 .58 .26 .52 C .34 .46 .42 .48 .5 .58 M .04 .2 C .1 .3 .18 .32 .26 .26 C .34 .2 .42 .22 .5 .32
        \#u{2192} 0.86 M .04 .38 L .8 .38 M .62 .54 L .82 .38 L .62 .22
        \#u{2190} 0.86 M .82 .38 L .06 .38 M .24 .54 L .04 .38 L .24 .22
        \#u{2191} 0.52 M .26 0 L .26 .96 M .08 .78 L .26 .98 L .44 .78
        \#u{2193} 0.52 M .26 1 L .26 .04 M .08 .22 L .26 .02 L .44 .22
        \#u{00B0} 0.28 A .14 .86 .1 .12 90 365
        \#u{221A} 0.88 M .02 .46 L .12 .52 L .28 0 L .52 1.06 L .86 1.06
        \#u{03C0} 0.62 M .02 .62 L .6 .62 M .18 .62 L .14 0 M .44 .62 L .44 .08 Q .45 0 .54 .02
        \#u{221E} 0.88 M .44 .34 C .36 .46 .28 .52 .2 .52 C .1 .52 .04 .44 .04 .34 C .04 .24 .1 .16 .2 .16 C .28 .16 .36 .22 .44 .34 C .52 .46 .6 .52 .68 .52 C .78 .52 .84 .44 .84 .34 C .84 .24 .78 .16 .68 .16 C .6 .16 .52 .22 .44 .34
        \#u{2211} 0.66 M .6 1 L .04 1 L .38 .5 L .04 0 L .62 0
        \#u{0394} 0.7 M .34 1 L .02 0 L .68 0 L .34 1
        \#u{03B1} 0.64 M .56 .62 C .5 .3 .42 0 .24 0 C .1 0 .04 .14 .04 .3 C .04 .48 .14 .62 .26 .62 C .4 .62 .46 .4 .5 .22 C .53 .1 .56 0 .62 0
        \#u{03B2} 0.62 M .08 -.32 L .08 .72 C .08 .9 .18 1 .3 1 C .44 1 .52 .92 .52 .8 C .52 .66 .42 .58 .26 .58 C .46 .58 .58 .46 .58 .3 C .58 .12 .46 0 .3 0 C .2 0 .12 .04 .08 .1
        \#u{03B3} 0.54 M .02 .56 C .08 .64 .14 .6 .18 .5 L .3 .1 L .3 -.32 M .52 .62 L .3 .1
        \#u{03B4} 0.54 M .4 .94 C .34 .99 .26 1 .2 1 C .1 1 .06 .94 .06 .88 C .06 .78 .18 .72 .3 .64 C .44 .55 .5 .44 .5 .3 C .5 .12 .4 0 .27 0 C .14 0 .04 .12 .04 .28 C .04 .46 .16 .58 .3 .64
        \#u{03B5} 0.46 M .42 .56 C .36 .61 .3 .62 .24 .62 C .12 .62 .06 .56 .06 .48 C .06 .38 .14 .34 .26 .34 C .12 .34 .04 .28 .04 .17 C .04 .06 .12 0 .25 0 C .33 0 .39 .02 .44 .07
        \#u{03B7} 0.5 M .04 .62 L .04 0 M .04 .42 C .08 .56 .16 .62 .26 .62 C .39 .62 .46 .54 .46 .4 L .46 -.32
        \#u{03B8} 0.56 A .28 .5 .24 .5 95 365 M .06 .5 L .5 .5
        \#u{03BB} 0.58 M .06 1 Q .16 1 .22 .86 L .54 0 M .32 .56 L .04 0
        \#u{03BC} 0.58 M .06 .62 L .06 -.32 M .06 .22 C .06 .08 .14 0 .26 0 C .38 0 .46 .08 .46 .22 M .46 .62 L .46 .06 Q .47 0 .54 .02
        \#u{03C1} 0.52 M .06 -.32 L .06 .3 C .06 .5 .16 .62 .28 .62 C .42 .62 .5 .5 .5 .31 C .5 .12 .4 0 .27 0 C .16 0 .09 .06 .06 .14
        \#u{03C3} 0.64 M .62 .62 L .3 .6 C .14 .6 .04 .46 .04 .3 C .04 .12 .14 0 .28 0 C .42 0 .5 .12 .5 .28 C .5 .46 .42 .58 .3 .6
        \#u{03C4} 0.5 M .02 .56 Q .06 .62 .14 .62 L .48 .62 M .26 .62 L .26 .1 Q .26 0 .36 .02
        \#u{03C6} 0.66 A .33 .31 .29 .3 90 360 M .33 .98 L .33 -.32
        \#u{03C9} 0.72 M .14 .6 C .06 .48 .04 .36 .04 .26 C .04 .1 .1 0 .2 0 C .3 0 .34 .1 .36 .28 C .38 .1 .42 0 .52 0 C .62 0 .68 .1 .68 .26 C .68 .36 .66 .48 .58 .6
        \#u{03A9} 0.8 M .04 0 L .26 0 L .26 .1 C .12 .2 .06 .36 .06 .54 C .06 .82 .22 1 .4 1 C .58 1 .74 .82 .74 .54 C .74 .36 .68 .2 .54 .1 L .54 0 L .76 0
        \#u{201C} 0.34 M .16 1 Q .08 .9 .1 .76 M .32 1 Q .24 .9 .26 .76
        \#u{201D} 0.34 M .1 1 Q .16 .9 .06 .76 M .26 1 Q .32 .9 .22 .76
        \#u{2018} 0.2 M .14 1 Q .06 .9 .08 .76
        \#u{2019} 0.2 M .08 1 Q .14 .9 .04 .76
        \#u{2013} 0.54 M .04 .38 L .5 .38
        \#u{2014} 0.9 M .04 .38 L .86 .38
        \#u{2026} 0.56 M .06 .03 L .09 0 M .26 .03 L .29 0 M .46 .03 L .49 0
        \#u{0131} 0.12 M .06 .62 L .06 0
        \#u{0237} 0.3 M .24 .62 L .24 -.16 C .24 -.28 .18 -.33 .11 -.33 C .06 -.33 .02 -.31 0 -.27
        \#u{00F8} 0.54 A .27 .31 .27 .31 80 365 M .5 .68 L .04 -.06
        \#u{00D8} 0.9 A .45 .5 .43 .5 95 368 M .84 1.04 L .06 -.04
        \#u{20AC} 0.76 A .48 .5 .4 .5 50 260 M .02 .6 L .5 .6 M .02 .4 L .46 .4
        \#u{00A3} 0.64 M .54 .86 C .5 .96 .44 1 .36 1 C .24 1 .18 .9 .18 .78 L .18 .3 C .18 .14 .12 .04 .04 0 L .62 0 M .04 .5 L .42 .5
        \#u{2022} 0.24 A .12 .4 .07 .07 0 360 | A .12 .4 .03 .03 0 360
        \#u{00B7} 0.14 M .06 .4 L .09 .37
        \#u{222B} 0.4 M .36 1 C .3 1.06 .2 1.04 .2 .9 L .18 -.1 C .18 -.24 .08 -.26 .02 -.2
        \#u{2713} 0.62 M .04 .36 L .2 .04 Q .32 .44 .6 .78
        \#u{2717} 0.56 M .06 .7 L .5 .04 M .5 .7 L .06 .04
        """#

    /// Characters drawn with other ones: ligatures, look-alikes and letters
    /// the font spells out (æ → ae).
    private static let standIns: [Character: String] = [
        "\u{00A0}": " ", "\u{2007}": " ", "\u{202F}": " ",
        "\u{2010}": "-", "\u{2011}": "-", "\u{2012}": "\u{2013}", "\u{2015}": "\u{2014}", "\u{2212}": "-",
        "\u{2032}": "'", "\u{2033}": "\"", "\u{00B4}": "'", "\u{201A}": ",", "\u{201B}": "\u{2018}",
        "\u{201E}": "\u{201D}", "\u{201F}": "\u{201C}",
        "\u{00AB}": "<<", "\u{00BB}": ">>", "\u{2039}": "<", "\u{203A}": ">",
        "\u{00A1}": "!", "\u{00BF}": "?", "\u{02C6}": "^", "\u{02DC}": "~",
        "\u{00E6}": "ae", "\u{00C6}": "AE", "\u{0153}": "oe", "\u{0152}": "OE", "\u{00DF}": "ss", "\u{1E9E}": "SS",
        "\u{0142}": "l", "\u{0141}": "L", "\u{0111}": "d", "\u{0110}": "D", "\u{00F0}": "d", "\u{00D0}": "D",
        "\u{00FE}": "p", "\u{00DE}": "P", "\u{0127}": "h", "\u{0126}": "H",
        "\u{FB00}": "ff", "\u{FB01}": "fi", "\u{FB02}": "fl",
        "\u{00BC}": "1/4", "\u{00BD}": "1/2", "\u{00BE}": "3/4", "\u{2153}": "1/3", "\u{2154}": "2/3",
        "\u{00A9}": "(c)", "\u{00AE}": "(R)", "\u{2122}": "TM",
        "\u{2206}": "\u{0394}", "\u{03A3}": "\u{2211}", "\u{00B5}": "\u{03BC}", "\u{03D5}": "\u{03C6}",
        "\u{21D2}": "\u{2192}", "\u{21D0}": "\u{2190}", "\u{27F6}": "\u{2192}", "\u{27F5}": "\u{2190}",
        "\u{2794}": "\u{2192}", "\u{279C}": "\u{2192}",
        "\u{22C5}": "\u{00B7}", "\u{2219}": "\u{00B7}", "\u{2027}": "\u{00B7}",
        "\u{2A7D}": "\u{2264}", "\u{2A7E}": "\u{2265}",
        "\u{2714}": "\u{2713}", "\u{2718}": "\u{2717}", "\u{2716}": "\u{00D7}",
    ]

    /// Reads `glyphSource` into the drawn letters.
    private static func makeGlyphTable() -> [Character: Glyph] {
        var table: [Character: Glyph] = [" ": space]
        for line in glyphSource.split(whereSeparator: \.isNewline) {
            guard let key = line.first, !key.isWhitespace else { continue }
            let tokens = line.dropFirst().split(separator: " ")
            guard let width = tokens.first else { continue }
            table[key] = Glyph(advance: number(width) + letterGap, slant: slant, strokes: parsePath(tokens.dropFirst()))
        }
        return table
    }

    /// Small raised and lowered copies of the digits and a few signs (x²,
    /// H₂O): which character each is a copy of, and how far it's lifted.
    private static let smallForms: [Character: (plain: Character, lift: CGFloat)] = {
        let raised: [UInt32] = [0x2070, 0x00B9, 0x00B2, 0x00B3, 0x2074, 0x2075, 0x2076, 0x2077, 0x2078, 0x2079]
        var small: [(up: UInt32, down: UInt32, plain: Character)] = (0...9).map { digit in
            (up: raised[digit], down: 0x2080 + UInt32(digit), plain: Character(String(digit)))
        }
        small += [(0x207A, 0x208A, "+"), (0x207B, 0x208B, "-"), (0x207C, 0x208C, "="), (0x207D, 0x208D, "("),
                  (0x207E, 0x208E, ")"), (0x207F, 0x2099, "n"), (0x2071, 0x1D62, "i"), (0x02E3, 0x2093, "x")]
        var forms: [Character: (plain: Character, lift: CGFloat)] = [:]
        for entry in small {
            if let up = Unicode.Scalar(entry.up) { forms[Character(up)] = (plain: entry.plain, lift: 0.44) }
            if let down = Unicode.Scalar(entry.down) { forms[Character(down)] = (plain: entry.plain, lift: -0.16) }
        }
        return forms
    }()

    private static func shrunk(_ glyph: Glyph, lift: CGFloat) -> Glyph {
        let scale: CGFloat = 0.58
        return Glyph(advance: glyph.advance * scale, slant: glyph.slant, strokes: glyph.strokes.map { stroke in
            stroke.map { CGPoint(x: $0.x * scale, y: $0.y * scale + lift) }
        })
    }

    /// Turns path commands into strokes, with curves cut into straight bits
    /// `spacing` long. With `repeatsCommands`, more numbers after a command
    /// repeat it (after `M`, as lines), as in SVG; `H x` and `V y` draw
    /// straight across or down to there, and `Z` goes back to the start.
    private static func parsePath(_ tokens: ArraySlice<Substring>, spacing: CGFloat = flatness, repeatsCommands: Bool = false) -> [[CGPoint]] {
        let tokens = Array(tokens)
        let repeatable: Set<Substring> = ["M", "L", "H", "V", "Q", "C", "A"]
        var index = 0
        var strokes: [[CGPoint]] = []
        var current: [CGPoint] = []
        var last: Substring = ""

        func value() -> CGFloat {
            defer { index += 1 }
            return index < tokens.count ? number(tokens[index]) : 0
        }
        func point() -> CGPoint {
            let x = value()
            return CGPoint(x: x, y: value())
        }
        func lift() {
            if current.count == 1 { current.append(current[0]) }
            if !current.isEmpty { strokes.append(current) }
            current.removeAll()
        }

        while index < tokens.count {
            var command = tokens[index]
            if repeatsCommands && isNumber(command) {
                guard repeatable.contains(last) else {
                    index += 1
                    continue
                }
                command = last == "M" ? "L" : last
            } else {
                index += 1
            }
            switch command {
            case "M":
                lift()
                current.append(point())
            case "L":
                current.append(point())
            case "H":
                let x = value()
                current.append(CGPoint(x: x, y: current.last?.y ?? 0))
            case "V":
                let y = value()
                current.append(CGPoint(x: current.last?.x ?? 0, y: y))
            case "Q":
                let control = point()
                let end = point()
                current += quadratic(current.last ?? control, control, end, spacing: spacing)
            case "C":
                let first = point()
                let second = point()
                let end = point()
                current += cubic(current.last ?? first, first, second, end, spacing: spacing)
            case "A":
                let center = point()
                let radiusX = value()
                let radiusY = value()
                let start = value()
                let sweep = value()
                let arc = ellipse(center: center, radii: CGSize(width: radiusX, height: radiusY), from: start, sweep: sweep, spacing: spacing)
                if abs(sweep) >= 360 {
                    // A whole ellipse is a shape of its own: no line to it
                    // from where the pen was ("M cx cy A cx cy …" would draw
                    // a radius). Part of one carries on from the pen, as
                    // in a pie slice ("M cx cy L … A … Z").
                    if current.count == 1 { current.removeAll() }
                    lift()
                    current = arc
                } else {
                    current += arc
                }
            case "Z":
                if let start = current.first, current.count > 1 { current.append(start) }
            case "|":
                lift()
            default:
                break
            }
            last = command
        }
        lift()
        return strokes
    }

    /// Reads a number like "-.32" or "1.04".
    private static func number(_ text: Substring) -> CGFloat {
        var sign: CGFloat = 1, total: CGFloat = 0, place: CGFloat = 0
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "-"):
                sign = -1
            case UInt8(ascii: "."):
                place = 1
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                let digit = CGFloat(byte - UInt8(ascii: "0"))
                if place == 0 {
                    total = total * 10 + digit
                } else {
                    place /= 10
                    total += digit * place
                }
            default:
                break
            }
        }
        return sign * total
    }

    // MARK: Accents

    /// A letter with accents (é, ñ, ü, ç…): its plain letter plus small
    /// accent strokes, or nil when there's no plain letter to build on.
    private static func accented(_ character: Character) -> Glyph? {
        let scalars = Array(String(character).decomposedStringWithCanonicalMapping.unicodeScalars)
        guard scalars.count > 1 else { return nil }
        var base = Character(scalars[0])
        // An accent replaces the dot on i and j.
        if base == "i" { base = "\u{0131}" } else if base == "j" { base = "\u{0237}" }
        guard let plain = glyphs(for: base).first, !plain.strokes.isEmpty else { return nil }
        // Accents sit over the middle of the letter, just above its top.
        let points = plain.strokes.joined()
        var height = (points.map(\.y).max() ?? 0.62) + 0.1
        var strokes = plain.strokes
        for mark in scalars.dropFirst() {
            let (marks, used) = accent(mark.value, middle: plain.middle, height: height)
            strokes += marks
            height += used
        }
        return Glyph(advance: plain.advance, slant: plain.slant, strokes: strokes)
    }

    /// One accent's strokes, centered on `middle` and sitting at `height`
    /// (cedillas and ogoneks hang below the line instead), and how much
    /// height it uses up.
    private static func accent(_ code: UInt32, middle x: CGFloat, height y: CGFloat) -> ([[CGPoint]], CGFloat) {
        func at(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: x + dx, y: y + dy) }
        switch code {
        case 0x301: // acute
            return ([[at(-0.04, 0), at(0.07, 0.14)]], 0.18)
        case 0x300: // grave
            return ([[at(-0.07, 0.14), at(0.04, 0)]], 0.18)
        case 0x302: // circumflex
            return ([[at(-0.1, 0), at(0, 0.12), at(0.1, 0)]], 0.16)
        case 0x30C: // caron
            return ([[at(-0.1, 0.12), at(0, 0), at(0.1, 0.12)]], 0.16)
        case 0x303: // tilde
            let start = at(-0.12, 0.02)
            return ([[start] + cubic(start, at(-0.06, 0.15), at(0.06, -0.05), at(0.12, 0.09), spacing: flatness)], 0.15)
        case 0x304: // macron
            return ([[at(-0.12, 0.05), at(0.12, 0.05)]], 0.1)
        case 0x306: // breve
            let start = at(-0.1, 0.12)
            return ([[start] + quadratic(start, at(0, -0.04), at(0.1, 0.12), spacing: flatness)], 0.16)
        case 0x307: // dot above
            return ([[at(-0.01, 0.03), at(0.01, 0.06)]], 0.1)
        case 0x308: // diaeresis
            return ([[at(-0.1, 0.03), at(-0.08, 0.06)], [at(0.08, 0.03), at(0.1, 0.06)]], 0.1)
        case 0x30A: // ring
            return ([ellipse(center: at(0, 0.08), radii: CGSize(width: 0.06, height: 0.07), from: 90, sweep: 365, spacing: flatness)], 0.18)
        case 0x30B: // double acute
            return ([[at(-0.1, 0), at(-0.02, 0.14)], [at(0.04, 0), at(0.12, 0.14)]], 0.18)
        case 0x327: // cedilla
            let turn = CGPoint(x: x + 0.01, y: -0.08)
            return ([[CGPoint(x: x, y: 0), turn] + quadratic(turn, CGPoint(x: x + 0.12, y: -0.1), CGPoint(x: x - 0.05, y: -0.19), spacing: flatness)], 0)
        case 0x328: // ogonek
            let start = CGPoint(x: x + 0.1, y: 0)
            return ([[start] + quadratic(start, CGPoint(x: x, y: -0.12), CGPoint(x: x + 0.14, y: -0.17), spacing: flatness)], 0)
        default:
            return ([], 0)
        }
    }
}
