import AppKit
import CoreText
import PencilKit

// Sheets of the study pal's handwriting, saved as PNGs (see render.sh).
// Page points, y down, drawn at 2× like the iPad's screen.

let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "/tmp/ink-render", isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

let blue = NSColor(srgbRed: 0.13, green: 0.25, blue: 0.62, alpha: 1)
/// The student's handwriting, as `PalInkReading.style` reads it from a page.
let student = PalInkReading.Style(letterHeight: 14, color: blue, penWidth: 2.2)
let captionAttributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.gray]

let english = "Photosynthesis turns light, water and carbon dioxide into glucose and oxygen. It happens in the chloroplasts of leaf cells."
let persian = "فتوسنتز فرایندی است که گیاهان با آن از نور خورشید، آب و دی‌اکسید کربن، گلوکز و اکسیژن می‌سازند. این کار در کلروپلاست‌های برگ انجام می‌شود."

final class Sheet {
    let width: CGFloat
    var y: CGFloat = 16
    var strokes: [PKStroke] = []
    var texts: [(text: NSAttributedString, rect: CGRect)] = []
    var guides: [CGRect] = []
    var paths: [(path: CGPath, width: CGFloat)] = []

    init(width: CGFloat = 900) {
        self.width = width
    }

    func caption(_ text: String) {
        texts.append((NSAttributedString(string: text, attributes: captionAttributes), CGRect(x: 16, y: y, width: width - 32, height: 14)))
        y += 16
    }

    /// Writes it the way the app does, with her pen for the size; a dashed
    /// box shows `maxWidth`.
    @discardableResult
    func write(_ text: String, letterHeight: CGFloat, maxWidth: CGFloat?, bold: Bool = false, x: CGFloat = 16, seed: UInt64 = 7) -> PalInk.Writing {
        let pen = PalInkReading.penWidth(student, letterHeight: letterHeight, bold: bold)
        let writing = PalInk.handwriting(text, origin: CGPoint(x: x, y: y), letterHeight: letterHeight, maxWidth: maxWidth,
                                         color: blue, penWidth: pen, seed: seed)
        if let maxWidth { guides.append(CGRect(x: x, y: y - 2, width: maxWidth, height: writing.bounds.height + 4)) }
        strokes += writing.strokes
        y = max(y + letterHeight, writing.bounds.maxY) + 10
        return writing
    }

    /// Typed, for comparing with her writing.
    func typed(_ text: String, font: NSFont, maxWidth: CGFloat? = nil, x: CGFloat = 16) {
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = PalInk.isRightToLeft(text) ? .rightToLeft : .leftToRight
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.darkGray, .paragraphStyle: style])
        let room = maxWidth ?? width - x - 16
        let box = string.boundingRect(with: CGSize(width: room, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        texts.append((string, CGRect(x: x, y: y, width: room, height: ceil(box.height) + 4)))
        y += ceil(box.height) + 12
    }

    func gap(_ height: CGFloat = 14) {
        y += height
    }

    func save(_ name: String) throws {
        let height = ceil(y + 16)
        let size = CGSize(width: width, height: height)
        let scale: CGFloat = 2
        var inkImage: NSImage?
        if !strokes.isEmpty {
            NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
                inkImage = PKDrawing(strokes: strokes).image(from: CGRect(origin: .zero, size: size), scale: scale)
            }
        }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        // Points, at 2× (set before the context is made, so it draws at 2×).
        rep.size = size
        guard let plain = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        let cg = plain.cgContext
        // y down, like a page.
        cg.translateBy(x: 0, y: height)
        cg.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        NSColor.white.setFill()
        CGRect(origin: .zero, size: size).fill()
        NSColor(white: 0.82, alpha: 1).setStroke()
        for rect in guides {
            let path = NSBezierPath(rect: rect)
            path.lineWidth = 0.5
            path.setLineDash([3, 3], count: 2, phase: 0)
            path.stroke()
        }
        for (text, rect) in texts {
            text.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
        cg.setStrokeColor(blue.cgColor)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        for (path, lineWidth) in paths {
            cg.addPath(path)
            cg.setLineWidth(lineWidth)
            cg.strokePath()
        }
        inkImage?.draw(in: CGRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        try png.write(to: output.appendingPathComponent(name + ".png"))
        print("  \(name).png")
    }
}

/// How thick a line her pen drew, from the strokes' widest points (stored
/// as PencilKit point sizes).
func pen(of writing: PalInk.Writing) -> CGFloat {
    let sizes = writing.strokes.flatMap { stroke in stroke.path.map(\.size.width) }.sorted()
    return sizes.isEmpty ? 0 : PalInk.drawnWidth(ofPointSize: sizes[sizes.count * 9 / 10], ink: .pen)
}

let sizes: [CGFloat] = [5, 6.5, 8, 11, 16, 24]

// 1. English at the sizes she writes, from tucked between a book's lines to a heading.
do {
    let sheet = Sheet()
    for size in sizes {
        sheet.caption(String(format: "capital letters %.1f pt", size))
        let writing = sheet.write(english, letterHeight: size, maxWidth: min(size * 40, 860))
        sheet.caption(String(format: "pen %.2f pt (%.0f%% of the letters)", pen(of: writing), pen(of: writing) / size * 100))
        sheet.gap(6)
    }
    try sheet.save("1-english")
}

// 2. Persian at the same sizes, with the same text typed in Damascus (the font it's traced from) under it.
do {
    let sheet = Sheet()
    for size in sizes {
        sheet.caption(String(format: "capital letters (alef) %.1f pt", size))
        let writing = sheet.write(persian, letterHeight: size, maxWidth: min(size * 40, 860))
        sheet.caption(String(format: "pen %.2f pt (%.0f%% of the letters)", pen(of: writing), pen(of: writing) / size * 100))
        if size >= 11, let damascus = NSFont(name: "Damascus", size: size * 1.45) {
            sheet.typed(persian, font: damascus, maxWidth: min(size * 40, 860))
        }
        sheet.gap(6)
    }
    try sheet.save("2-persian")
}

// 3. English and Persian together, with the order typed text gives under each.
do {
    let sheet = Sheet()
    let lines = [
        "آنزیم ATP synthase در غشای داخلی میتوکندری ATP می‌سازد.",
        "The word فتوسنتز means photosynthesis.",
        "معادله E = mc² را در صفحه ۱۲ ببینید (فصل 3).",
        "سلام! حالت چطوره؟ امروز درس ۳ را می‌خوانیم.",
        "DNA → RNA → پروتئین",
        "«یاخته» یعنی cell، و «بافت» یعنی tissue.",
        "Remember: گلوکز = glucose, اکسیژن = oxygen.",
        "ATP در میتوکندری ساخته می‌شود و انرژی سلول را تأمین می‌کند.",
        "DNA پلیمرازها رشته جدید را از ۵′ به ۳′ می‌سازند.",
    ]
    for line in lines {
        sheet.write(line, letterHeight: 16, maxWidth: 860)
        sheet.typed(line, font: NSFont.systemFont(ofSize: 16))
        sheet.gap(8)
    }
    try sheet.save("3-mixed")
}

// 4. Every Persian letter alone, and words that are easy to get wrong.
do {
    let sheet = Sheet()
    let letters = "ا آ ب پ ت ث ج چ ح خ د ذ ر ز ژ س ش ص ض ط ظ ع غ ف ق ک گ ل م ن و ه ی ء"
    let words = "می‌خواهم دانش‌آموز پژوهش گلوکز ظرفیت استفاده بیست‌وچهار کتاب‌ها لاله مسئله تأثیر ۱۴۰۳ ۲۵٪"
    for text in [letters, words] {
        sheet.write(text, letterHeight: 20, maxWidth: 860)
        if let damascus = NSFont(name: "Damascus", size: 29) { sheet.typed(text, font: damascus) }
        sheet.gap(10)
    }
    try sheet.save("4-persian-letters")
}

// 5. The Persian fonts she could trace from (each on the iPad), traced
// plainly (no wobble), with the font typed under it.
do {
    let sheet = Sheet()
    let words = ["فتوسنتز", "می‌خواهم", "دانش‌آموز", "پژوهش", "گلوکز", "ظرفیت", "کتاب‌ها", "تثبیت", "چشم", "بیست‌وچهار"]
    func named(_ name: String) -> CTFont? {
        let font = CTFontCreateWithName(name as CFString, 100, nil)
        return (CTFontCopyPostScriptName(font) as String) == name ? font : nil
    }
    func system(_ weight: NSFont.Weight, rounded: Bool) -> CTFont {
        var font = NSFont.systemFont(ofSize: 100, weight: weight)
        if rounded, let descriptor = font.fontDescriptor.withDesign(.rounded), let round = NSFont(descriptor: descriptor, size: 100) {
            font = round
        }
        return CTFontCreateForString(font as CTFont, "بسم" as CFString, CFRange(location: 0, length: 3))
    }
    var fonts: [(label: String, font: CTFont)] = []
    for name in ["GeezaPro", "Damascus"] {
        if let font = named(name) { fonts.append((name, font)) }
    }
    fonts.append(("system regular", system(.regular, rounded: false)))
    fonts.append(("system rounded regular", system(.regular, rounded: true)))
    let height: CGFloat = 34
    for (label, font) in fonts {
        var alef = CGGlyph(0)
        var character: UniChar = 0x0627
        CTFontGetGlyphsForCharacters(font, &character, &alef, 1)
        let unit = CTFontCreatePathForGlyph(font, alef, nil)?.boundingBoxOfPath.maxY ?? 70
        sheet.caption("\(label): \(CTFontCopyPostScriptName(font) as String), alef \(Int(unit)) of 100")
        let baseline = sheet.y + height * 1.5
        var x = sheet.width - 16
        let path = CGMutablePath()
        var traced = 0
        for word in words {
            guard let letter = PalGlyphTracer.traceWord(word, in: font, unit: unit) else {
                x -= height * 3
                continue
            }
            traced += 1
            x -= letter.advance * height
            for stroke in letter.strokes {
                let points = stroke.map { CGPoint(x: x + $0.x * height, y: baseline - $0.y * height) }
                if points.count == 1 {
                    let dot = height * 0.05
                    path.addEllipse(in: CGRect(x: points[0].x - dot, y: points[0].y - dot, width: dot * 2, height: dot * 2))
                } else {
                    path.addLines(between: points)
                }
            }
            x -= height * 0.6
        }
        sheet.paths.append((path: path as CGPath, width: height * 0.1))
        sheet.y = baseline + height * 1.1
        let typed = CTFontCreateCopyWithAttributes(font, 100 * height / unit, nil, nil) as NSFont
        sheet.typed(words.reversed().joined(separator: " ") + (traced < words.count ? "   (\(words.count - traced) didn't trace)" : ""), font: typed)
        sheet.gap(6)
    }
    try sheet.save("5-persian-fonts")
}

// 6. How wide her notes come out when she picks no width
// (`PalWritingWidth`): across the room there is, on a PDF page and on a
// notebook page on screen.
do {
    let sheet = Sheet(width: 1200)
    let answer = "Light reactions make ATP and NADPH in the thylakoids. The Calvin cycle then uses them in the stroma to fix carbon dioxide into sugar. Both happen in the chloroplast."
    let answerPersian = "واکنش‌های نوری در تیلاکوئیدها ATP و NADPH می‌سازند. سپس چرخه کالوین در استروما از آن‌ها برای تثبیت کربن دی‌اکسید و ساختن قند استفاده می‌کند. هر دو در کلروپلاست انجام می‌شوند."
    // A PDF page 612 points wide (less 24-point margins), writing 8.5 points tall.
    let paper = CGRect(x: 24, y: 0, width: 612 - 48, height: 792)
    let pdf = PalWritingWidth.width(asked: nil, letterHeight: 8.5, across: paper.width, limit: paper.width)
    sheet.caption(String(format: "PDF page (612 pt wide): %.0f pt", pdf))
    sheet.write(answer, letterHeight: 8.5, maxWidth: pdf)
    sheet.write(answerPersian, letterHeight: 8.5, maxWidth: pdf)
    // A notebook page 1180 points across on screen, writing 16 points tall.
    let view = CGRect(x: 32, y: 0, width: 1180 - 64, height: 800)
    let notebook = PalWritingWidth.width(asked: nil, letterHeight: 16, across: view.width, limit: view.width)
    sheet.caption(String(format: "notebook page (1180 pt on screen): %.0f pt", notebook))
    sheet.write(answer, letterHeight: 16, maxWidth: notebook)
    sheet.write(answerPersian, letterHeight: 16, maxWidth: notebook)
    try sheet.save("6-widths")
}

// 6b. Where her notes go when nobody says where (`PalFlow`): on a page
// with some of their notes (gray boxes), one note after another, the way
// a teacher goes on down the page; English from the left margin of their
// notes, Persian from the right.
do {
    let width: CGFloat = 1000
    for (name, rightToLeft, notes) in [
        ("6b-flow-english", false, ["Photosynthesis: light energy is stored as chemical energy in glucose.",
                                     "Light reactions (thylakoid membrane): water is split, O₂ is released, and ATP and NADPH are made.",
                                     "Calvin cycle (stroma): CO₂ is fixed by RuBisCO and reduced to sugar using that ATP and NADPH."]),
        ("6b-flow-persian", true, ["فتوسنتز: انرژی نور به‌صورت انرژی شیمیایی در گلوکز ذخیره می‌شود.",
                                    "واکنش‌های نوری (غشای تیلاکوئید): آب شکسته می‌شود، O₂ آزاد می‌شود و ATP و NADPH ساخته می‌شوند.",
                                    "چرخه کالوین (استروما): CO₂ با آنزیم RuBisCO تثبیت و با همان ATP و NADPH به قند تبدیل می‌شود."]),
    ] as [(String, Bool, [String])] {
        let sheet = Sheet(width: width)
        let room = CGRect(x: 32, y: 40, width: width - 64, height: 900)
        // Their notes: a heading and a few lines, from their margin.
        var taken = rightToLeft
            ? [CGRect(x: width - 80 - 300, y: 60, width: 300, height: 34), CGRect(x: width - 80 - 520, y: 110, width: 520, height: 70)]
            : [CGRect(x: 80, y: 60, width: 300, height: 34), CGRect(x: 80, y: 110, width: 520, height: 70)]
        sheet.guides += taken
        for note in notes {
            let height: CGFloat = 16
            let column = PalFlow.column(content: taken, room: room, rightToLeft: rightToLeft)
            let maxWidth = PalWritingWidth.width(asked: nil, letterHeight: height, across: column.width, limit: room.width)
            let size = PalInk.measure(note, letterHeight: height, maxWidth: maxWidth)
            let area = CGSize(width: size.width + 8, height: size.height + 8)
            let top = PalFlow.top(for: area.height, in: column, content: taken, gap: height * 0.9 + 8)
            let x = rightToLeft ? column.maxX - area.width : column.minX
            sheet.y = top
            let writing = sheet.write(note, letterHeight: height, maxWidth: maxWidth, x: x)
            taken.append(writing.bounds)
        }
        sheet.y = 940
        try sheet.save(name)
    }
}

// 7. What makes PencilKit's pen draw faint: the same line with one thing
// changed at a time (point size, force, speed, how many points).
do {
    let sheet = Sheet()
    func line(y: CGFloat, size: CGFloat, force: CGFloat, seconds: Double, points count: Int, ink: PKInk.InkType = .pen, label: String) {
        sheet.texts.append((NSAttributedString(string: label, attributes: captionAttributes), CGRect(x: 16, y: y - 6, width: 300, height: 14)))
        var points: [PKStrokePoint] = []
        for index in 0..<count {
            let t = CGFloat(index) / CGFloat(count - 1)
            points.append(PKStrokePoint(location: CGPoint(x: 330 + t * 520, y: y + sin(t * 12) * 4), timeOffset: seconds * Double(t),
                                        size: CGSize(width: size, height: size), opacity: 1, force: force, azimuth: 0, altitude: .pi / 2))
        }
        sheet.strokes.append(PKStroke(ink: PKInk(ink, color: blue), path: PKStrokePath(controlPoints: points, creationDate: Date()), transform: .identity, mask: nil))
    }
    var y: CGFloat = 30
    for size in [1.0, 1.5, 2.0, 2.5, 3.0, 4.0] as [CGFloat] {
        line(y: y, size: size, force: 0.95, seconds: 0.5, points: 60, label: "size \(size), force 0.95, 0.5 s, 60 points")
        y += 22
    }
    for force in [0.1, 0.5, 1.0, 2.0, 4.0] as [CGFloat] {
        line(y: y, size: 2, force: force, seconds: 0.5, points: 60, label: "size 2, force \(force)")
        y += 22
    }
    for seconds in [0.05, 0.5, 2.0, 8.0] {
        line(y: y, size: 2, force: 0.95, seconds: seconds, points: 60, label: "size 2, \(seconds) s")
        y += 22
    }
    for count in [8, 60, 400] {
        line(y: y, size: 2, force: 0.95, seconds: 0.5, points: count, label: "size 2, \(count) points")
        y += 22
    }
    line(y: y, size: 2, force: 0.95, seconds: 0.5, points: 60, ink: .monoline, label: "size 2, monoline ink")
    y += 22
    line(y: y, size: 2, force: 0.95, seconds: 0.5, points: 60, ink: .fountainPen, label: "size 2, fountain pen ink")
    y += 22
    sheet.y = y + 10
    try sheet.save("7-pen-test")
}
