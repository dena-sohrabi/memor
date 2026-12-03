import PDFKit
import SwiftData
import UIKit

/// Pictures on a PDF's pages (the study pal's, so far): showing them on
/// each page as it scrolls into view, selecting one with a finger tap,
/// moving and resizing it by dragging, locking and deleting, all with undo.
///
/// Each picture is a `CanvasImage` with the PDF and its `pageIndex`. Its
/// view lives in that page's `PageOverlayView.imageLayer`, under the ink,
/// so its frame is in the page's points from the top-left. PDFKit makes
/// and drops page overlays as you scroll, so views come and go with them.
/// The Pencil always writes; editing pictures is fingers only, as on
/// notebook pages.
@MainActor
final class PDFImageCoordinator: NSObject {
    struct Hooks {
        var undoManager: @MainActor () -> UndoManager?
        var contentChanged: @MainActor () -> Void
        /// A page's overlay, when it's on screen.
        var overlay: @MainActor (Int) -> PageOverlayView?
    }

    private enum DragMode {
        case move
        case resize(corner: Int)
    }

    private struct Drag {
        let id: UUID
        let mode: DragMode
        let startFrame: CGRect
    }

    private static let minimumSide: CGFloat = 24

    private let pdf: PDFItem
    private let modelContext: ModelContext
    private let hooks: Hooks
    private weak var pdfView: PDFView?
    private let selection: ImageSelectionOverlay
    private var views: [UUID: CanvasImageView] = [:]
    private(set) var selectedID: UUID?
    private var pendingMode: DragMode?
    private var drag: Drag?
    private let selectTap = UITapGestureRecognizer()
    private let editPan = UIPanGestureRecognizer()
    private var scrollObservation: NSKeyValueObservation?

    /// Off while the Text tool is on.
    var isEnabled = true {
        didSet {
            selectTap.isEnabled = isEnabled
            editPan.isEnabled = isEnabled
            if !isEnabled { deselect() }
        }
    }

    init(pdf: PDFItem, modelContext: ModelContext, pdfView: PDFView, selection: ImageSelectionOverlay, hooks: Hooks) {
        self.pdf = pdf
        self.modelContext = modelContext
        self.pdfView = pdfView
        self.selection = selection
        self.hooks = hooks
        super.init()

        selection.onToggleLock = { [weak self] in self?.toggleLockOfSelection() }
        selection.onDelete = { [weak self] in self?.deleteSelection() }

        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        selectTap.allowedTouchTypes = fingers
        selectTap.delegate = self
        selectTap.addTarget(self, action: #selector(handleTap(_:)))
        editPan.allowedTouchTypes = fingers
        editPan.maximumNumberOfTouches = 1
        editPan.delegate = self
        editPan.addTarget(self, action: #selector(handlePan(_:)))
        pdfView.addGestureRecognizer(selectTap)
        pdfView.addGestureRecognizer(editPan)
    }

    /// Once PDFView has made its scroll view: dragging a selected picture
    /// moves it instead of scrolling, and the selection follows the page.
    func attachToScrolling() {
        guard scrollObservation == nil, let scrollView = pdfView?.firstSubview(ofType: UIScrollView.self) else { return }
        scrollView.panGestureRecognizer.require(toFail: editPan)
        scrollObservation = scrollView.observe(\.contentOffset) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateOverlay() }
        }
    }

    // MARK: The pictures

    private var models: [CanvasImage] {
        (pdf.images ?? []).filter { !$0.isDeleted && $0.pageIndex != nil }
    }

    private func model(_ id: UUID) -> CanvasImage? {
        pdf.images?.first { $0.id == id && !$0.isDeleted }
    }

    private func models(on pageIndex: Int) -> [CanvasImage] {
        models.filter { $0.pageIndex == pageIndex }
            .sorted { ($0.zIndex, $0.createdAt) < ($1.zIndex, $1.createdAt) }
    }

    /// Frames of the pictures on a page, in its points.
    func frames(on pageIndex: Int) -> [CGRect] {
        models(on: pageIndex).map(\.frame)
    }

    /// The pictures on a page in stacking order, for drawing it.
    func pictures(on pageIndex: Int) -> [(frame: CGRect, image: UIImage)] {
        models(on: pageIndex).compactMap { model in
            guard let image = views[model.id]?.image ?? model.imageData.flatMap(UIImage.init(data:)) else { return nil }
            return (frame: model.frame, image: image)
        }
    }

    // MARK: Showing

    /// Puts a page's pictures on its overlay, when PDFKit makes it.
    func showImages(on overlay: PageOverlayView) {
        for model in models(on: overlay.pageIndex) {
            addView(for: model, in: overlay)
        }
    }

    /// Lets go of the views on an overlay PDFKit is dropping.
    func forgetViews(on overlay: PageOverlayView) {
        for (id, view) in views where view.superview === overlay.imageLayer {
            view.removeFromSuperview()
            views[id] = nil
            if selectedID == id { deselect() }
        }
    }

    @discardableResult
    private func addView(for model: CanvasImage, in overlay: PageOverlayView? = nil) -> CanvasImageView? {
        if let existing = views[model.id] { return existing }
        guard let pageIndex = model.pageIndex, let overlay = overlay ?? hooks.overlay(pageIndex),
              let data = model.imageData, let image = UIImage(data: data) else { return nil }
        let view = CanvasImageView(imageID: model.id, image: image)
        view.frame = model.frame
        overlay.imageLayer.addSubview(view)
        views[model.id] = view
        return view
    }

    private func sortViews(on pageIndex: Int) {
        for model in models(on: pageIndex) {
            if let view = views[model.id] { view.superview?.bringSubviewToFront(view) }
        }
    }

    /// The picture under a point in the PDF view, top one first.
    private func hitImage(at point: CGPoint) -> CanvasImageView? {
        guard let pdfView, let page = pdfView.page(for: point, nearest: false),
              let document = pdfView.document,
              let overlay = hooks.overlay(document.index(for: page)) else { return nil }
        let local = pdfView.convert(point, to: overlay.imageLayer)
        return overlay.imageLayer.subviews.reversed()
            .compactMap { $0 as? CanvasImageView }
            .first { $0.frame.contains(local) }
    }

    /// Whether there's a picture at a point in the PDF view.
    func hasImage(at point: CGPoint) -> Bool {
        hitImage(at: point) != nil
    }

    // MARK: Selection

    func select(_ id: UUID) {
        selectedID = id
        updateOverlay()
    }

    func deselect() {
        selectedID = nil
        drag = nil
        selection.hide()
    }

    /// Moves the selection to follow the picture. Call after scrolling or
    /// zooming.
    func updateOverlay() {
        guard let id = selectedID, let view = views[id], let layer = view.superview,
              view.window != nil, let model = model(id) else {
            selection.hide()
            return
        }
        selection.show(frame: layer.convert(view.frame, to: selection), locked: model.isLocked)
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, let pdfView else { return }
        let location = gesture.location(in: pdfView)
        // Taps on a typed note or a button belong to them.
        let hit = pdfView.hitTest(location, with: nil)
        if hit?.enclosingTextBox != nil || hit is UIControl { return }
        if let image = hitImage(at: location) {
            select(image.imageID)
        } else {
            deselect()
        }
    }

    // MARK: Moving and resizing

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard let id = selectedID, let view = views[id], let mode = pendingMode else { return }
            drag = Drag(id: id, mode: mode, startFrame: view.frame)
        case .changed:
            guard let drag, let view = views[drag.id], let layer = view.superview else { return }
            // In the page's points, whatever the zoom.
            let translation = gesture.translation(in: layer)
            view.frame = Self.frame(for: drag, delta: translation)
            updateOverlay()
        case .ended:
            guard let drag, let view = views[drag.id], let layer = view.superview else { return }
            self.drag = nil
            // Dragged off the page: it slides back onto it.
            let frame = Self.kept(view.frame, within: layer.bounds)
            if frame != view.frame {
                UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut]) { view.frame = frame }
            }
            if frame != drag.startFrame {
                setFrame(frame, of: drag.id, previous: drag.startFrame)
            } else {
                updateOverlay()
            }
        case .cancelled, .failed:
            if let drag, let view = views[drag.id] {
                view.frame = drag.startFrame
                updateOverlay()
            }
            drag = nil
        default:
            break
        }
    }

    private static func frame(for drag: Drag, delta: CGPoint) -> CGRect {
        let start = drag.startFrame
        switch drag.mode {
        case .move:
            return start.offsetBy(dx: delta.x, dy: delta.y)
        case .resize(let corner):
            // Keep the aspect ratio, and keep the opposite corner in place.
            let signX: CGFloat = corner % 2 == 0 ? -1 : 1
            let signY: CGFloat = corner < 2 ? -1 : 1
            let scaleX = (start.width + signX * delta.x) / start.width
            let scaleY = (start.height + signY * delta.y) / start.height
            let minimumScale = minimumSide / max(min(start.width, start.height), 1)
            let scale = max(max(scaleX, scaleY), minimumScale)
            let size = CGSize(width: start.width * scale, height: start.height * scale)
            let x = signX > 0 ? start.minX : start.maxX - size.width
            let y = signY > 0 ? start.minY : start.maxY - size.height
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }

    /// A frame moved (and if need be shrunk) to lie on the page.
    static func kept(_ frame: CGRect, within page: CGRect) -> CGRect {
        guard page.width > 0, page.height > 0 else { return frame }
        let scale = min(1, page.width / max(frame.width, 1), page.height / max(frame.height, 1))
        let size = CGSize(width: frame.width * scale, height: frame.height * scale)
        let x = min(max(frame.minX, page.minX), page.maxX - size.width)
        let y = min(max(frame.minY, page.minY), page.maxY - size.height)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    private func setFrame(_ frame: CGRect, of id: UUID, previous: CGRect) {
        guard let model = model(id) else { return }
        model.frame = frame
        views[id]?.frame = frame
        if selectedID == id { updateOverlay() }
        hooks.undoManager()?.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.setFrame(previous, of: id, previous: frame) }
        }
        hooks.contentChanged()
    }

    // MARK: Adding, deleting and locking

    /// Puts a prepared picture on a page in `frame` (its points), selected
    /// when the page is on screen, with undo.
    @discardableResult
    func add(_ prepared: PreparedImage, frame: CGRect, pageIndex: Int) -> UUID {
        let image = CanvasImage(frame: frame, imageData: prepared.data)
        image.pageIndex = pageIndex
        image.zIndex = (models(on: pageIndex).map(\.zIndex).max() ?? -1) + 1
        modelContext.insert(image)
        image.pdf = pdf
        if addView(for: image) != nil { select(image.id) }
        let id = image.id
        hooks.undoManager()?.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.remove(id) }
        }
        hooks.contentChanged()
        return id
    }

    /// Every picture on a page, for the study pal: id, frame and whether
    /// it's locked.
    func describeImages(on pageIndex: Int) -> [[String: Any]] {
        models(on: pageIndex).map { image in
            [
                "id": image.id.uuidString,
                "kind": "image",
                "x": image.x.rounded(),
                "y": image.y.rounded(),
                "width": image.width.rounded(),
                "height": image.height.rounded(),
                "locked": image.isLocked,
            ] as [String: Any]
        }
    }

    func hasImage(_ id: UUID) -> Bool {
        model(id) != nil
    }

    /// Which page a picture is on.
    func pageIndex(of id: UUID) -> Int? {
        model(id)?.pageIndex
    }

    /// Moves and/or resizes a picture (keeping its shape) within `page`,
    /// with undo. Returns nil, or why it couldn't.
    func changeImage(_ id: UUID, origin: CGPoint? = nil, width: CGFloat? = nil, page: CGRect) -> String? {
        guard let model = model(id) else { return "No picture with that id." }
        guard !model.isLocked else { return "That picture is locked. The student can unlock it from its toolbar." }
        let previous = model.frame
        let newWidth = max(width ?? previous.width, Self.minimumSide)
        let newHeight = previous.height * newWidth / max(previous.width, 1)
        let wanted = CGRect(x: origin?.x ?? previous.minX, y: origin?.y ?? previous.minY, width: newWidth, height: newHeight)
        let frame = Self.kept(wanted, within: page)
        if let view = views[id] {
            UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseInOut]) { view.frame = frame }
        }
        setFrame(frame, of: id, previous: previous)
        return nil
    }

    /// Deletes a picture, with undo. Returns nil, or why it couldn't.
    func deleteImage(_ id: UUID) -> String? {
        guard let model = model(id) else { return "No picture with that id." }
        guard !model.isLocked else { return "That picture is locked. The student can unlock it from its toolbar." }
        remove(id)
        return nil
    }

    private func remove(_ id: UUID) {
        guard let model = model(id) else { return }
        let snapshot = CanvasImageSnapshot(model)
        if selectedID == id { deselect() }
        views.removeValue(forKey: id)?.removeFromSuperview()
        modelContext.delete(model)
        hooks.undoManager()?.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.restore(snapshot) }
        }
        hooks.contentChanged()
    }

    private func restore(_ snapshot: CanvasImageSnapshot) {
        let image = snapshot.makeModel()
        modelContext.insert(image)
        image.pdf = pdf
        addView(for: image)
        if let pageIndex = snapshot.pageIndex { sortViews(on: pageIndex) }
        let id = snapshot.id
        hooks.undoManager()?.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.remove(id) }
        }
        hooks.contentChanged()
    }

    private func deleteSelection() {
        guard let id = selectedID, let model = model(id), !model.isLocked else { return }
        remove(id)
    }

    private func toggleLockOfSelection() {
        guard let id = selectedID, let model = model(id) else { return }
        setLocked(!model.isLocked, for: id)
    }

    private func setLocked(_ locked: Bool, for id: UUID) {
        guard let model = model(id) else { return }
        model.isLocked = locked
        if selectedID == id { updateOverlay() }
        hooks.undoManager()?.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.setLocked(!locked, for: id) }
        }
        hooks.contentChanged()
    }
}

extension PDFImageCoordinator: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === editPan else { return true }
        pendingMode = nil
        guard let id = selectedID, let view = views[id], let layer = view.superview,
              let model = model(id), !model.isLocked else { return false }
        // Where the finger went down, not where it is now.
        let location = editPan.location(in: selection)
        let translation = editPan.translation(in: selection)
        let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
        let frame = layer.convert(view.frame, to: selection)
        if let corner = ImageSelectionOverlay.corner(of: frame, near: start) {
            pendingMode = .resize(corner: corner)
        } else if frame.contains(start) {
            pendingMode = .move
        }
        return pendingMode != nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // A tap to select shouldn't stop anything else.
        gestureRecognizer === selectTap
    }
}
