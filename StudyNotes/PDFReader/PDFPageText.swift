import PDFKit

extension PDFPage {
    /// Whether the page has text of its own (it uses fonts), not only
    /// pictures, like a scanned page.
    ///
    /// Asking PDFKit for a scanned page's text (`string`, `findString`)
    /// runs text recognition on it, which takes a moment and a lot of
    /// memory per page: over a whole library, or a long scan on the main
    /// thread, that's minutes and gigabytes. This only looks at the page's
    /// resources, so it's instant. When it can't tell, it says yes.
    var hasTextLayer: Bool {
        guard let page = pageRef?.dictionary else { return true }
        guard let resources = Self.resources(of: page) else { return true }
        return Self.usesFonts(resources, depth: 0)
    }

    /// The page's resources, or its parent's when it inherits them.
    private static func resources(of page: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        var node: CGPDFDictionaryRef? = page
        for _ in 0..<16 {
            guard let current = node else { return nil }
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(current, "Resources", &resources), let resources { return resources }
            var parent: CGPDFDictionaryRef?
            node = CGPDFDictionaryGetDictionary(current, "Parent", &parent) ? parent : nil
        }
        return nil
    }

    /// Fonts in these resources, or in a form (a piece of page drawn as
    /// one) they use, a few levels down.
    private static func usesFonts(_ resources: CGPDFDictionaryRef, depth: Int) -> Bool {
        var fonts: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts, CGPDFDictionaryGetCount(fonts) > 0 {
            return true
        }
        guard depth < 3 else { return false }
        var objects: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else { return false }
        var found = false
        CGPDFDictionaryApplyBlock(objects, { _, object, _ in
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let info = CGPDFStreamGetDictionary(stream) else { return true }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(info, "Subtype", &subtype), let subtype, String(cString: subtype) == "Form" else { return true }
            var inner: CGPDFDictionaryRef?
            // A form with no resources of its own uses the page's.
            guard CGPDFDictionaryGetDictionary(info, "Resources", &inner), let inner else { return true }
            if usesFonts(inner, depth: depth + 1) {
                found = true
                return false
            }
            return true
        }, nil)
        return found
    }
}

extension PDFPage {
    /// How many quarter turns clockwise the PDF shows the page at: 0 to 3.
    var quarterTurns: Int {
        (rotation % 360 + 360) % 360 / 90
    }

    /// The crop box's size as the page is shown: turned when the PDF turns
    /// the page (a scan saved on its side, say).
    var shownSize: CGSize {
        let size = bounds(for: .cropBox).size
        return quarterTurns % 2 == 1 ? CGSize(width: size.height, height: size.width) : size
    }

    /// From PDF space (y up, from the media box's corner) to page points as
    /// the page is shown: from its top-left corner, y down, turned as the
    /// PDF turns it. The ink, notes and pictures on a page are in these,
    /// so the PDF's own text, and the study pal, go by them too. For a page
    /// that isn't turned, it only flips y and moves to the crop box's
    /// corner.
    var shownTransform: CGAffineTransform {
        let box = bounds(for: .cropBox)
        // To the top-left of the page as it is in the file, y down.
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -box.minX, ty: box.maxY)
        let turn: CGAffineTransform
        switch quarterTurns {
        // (x, y) to (h - y, x): its left side is now its top.
        case 1: turn = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: box.height, ty: 0)
        // (x, y) to (w - x, h - y): upside down.
        case 2: turn = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: box.width, ty: box.height)
        // (x, y) to (y, w - x): its right side is now its top.
        case 3: turn = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: box.width)
        default: turn = .identity
        }
        return flip.concatenating(turn)
    }
}
