import PDFKit
import PencilKit
import SwiftData
import UIKit

/// The PDF reader: continuous scrolling, resume where you left off,
/// highlights, Pencil ink, typed notes and pictures.
///
/// The PDF file is never written to. Highlights become `PDFAnnotation`s
/// that are rebuilt from the database each time the PDF opens. Pictures,
/// ink and text notes live in a per-page overlay (`PageOverlayView`).
final class PDFReaderController: UIViewController {
    let document: PDFDocument
    let item: PDFItem
    let editor: PDFEditor
    let modelContext: ModelContext

    private let pdfView = StudyPDFView()
    private let thumbnailView = PDFThumbnailView()
    private var thumbnailWidth: NSLayoutConstraint?
    private let toolPicker = PKToolPicker()
    private lazy var editMenu = UIEditMenuInteraction(delegate: self)
    private lazy var highlightPan = UIPanGestureRecognizer(target: self, action: #selector(handleHighlightPan(_:)))
    private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))

    private var tool: PDFTool = .select
    private var overlays: [Int: PageOverlayView] = [:]
    private var dirtyInkPages: Set<Int> = []
    private var highlightAnnotations: [UUID: [PDFAnnotation]] = [:]
    private var menuHighlightID: UUID?
    private var panStart: (page: PDFPage, point: CGPoint)?
    private var defaultScrollTouchTypes: [NSNumber]?
    private var didRestorePosition = false
    private let saveDebouncer = Debouncer()
    private let positionDebouncer = Debouncer()
    private var eraserReturn: EraserAutoReturn?
    private var pencilFocus: PencilFocusKeeper?
    private var undoTaps: UndoTapGestures?
    /// This open PDF, for the study pal.
    let palPageID = UUID()
    /// Circle something for the study pal.
    private let askLasso = AskLassoView()
    /// Where things the study pal added beside the same circled area went,
    /// so the next one goes somewhere else.
    private var palPlaced: [(pageIndex: Int, frame: CGRect)] = []
    private var palPlacedNear: CGRect?
    /// The handwritten words she was last shown on each page, so she can
    /// erase or move them.
    private var palHandwriting: [Int: PalHandwriting] = [:]

    /// The selection around a picture, above the pages.
    private let imageSelection = ImageSelectionOverlay()
    private lazy var images = PDFImageCoordinator(
        pdf: item,
        modelContext: modelContext,
        pdfView: pdfView,
        selection: imageSelection,
        hooks: .init(
            undoManager: { [weak self] in self?.undoManager },
            contentChanged: { [weak self] in self?.scheduleSave() },
            overlay: { [weak self] index in self?.overlays[index] }
        )
    )

    private lazy var textBoxes = TextBoxCoordinator(modelContext: modelContext, hooks: .init(
        undoManager: { [weak self] in self?.undoManager },
        attach: { [weak self] box in box.pdf = self?.item },
        lookup: { [weak self] id in self?.item.textBoxes?.first { $0.id == id && !$0.isDeleted } },
        container: { [weak self] box in
            guard let pageIndex = box.pageIndex else { return nil }
            return self?.overlays[pageIndex]?.textLayer
        },
        contentChanged: { [weak self] in self?.scheduleSave() },
        editingEnded: { [weak self] in self?.restoreFocusSoon() }
    ))

    init(document: PDFDocument, item: PDFItem, editor: PDFEditor, modelContext: ModelContext) {
        self.document = document
        self.item = item
        self.editor = editor
        self.modelContext = modelContext
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var canBecomeFirstResponder: Bool { true }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground

        // The overlay provider has to be set before the document.
        pdfView.pageOverlayViewProvider = self
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.autoScales = true
        pdfView.pageShadowsEnabled = true
        pdfView.backgroundColor = .secondarySystemBackground
        pdfView.document = document
        pdfView.onHighlightSelection = { [weak self] in self?.highlightCurrentSelection() }
        pdfView.translatesAutoresizingMaskIntoConstraints = false

        thumbnailView.pdfView = pdfView
        thumbnailView.layoutMode = .vertical
        thumbnailView.thumbnailSize = CGSize(width: 64, height: 84)
        thumbnailView.backgroundColor = .secondarySystemBackground
        thumbnailView.isHidden = true
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(thumbnailView)
        view.addSubview(pdfView)
        let width = thumbnailView.widthAnchor.constraint(equalToConstant: 0)
        thumbnailWidth = width
        NSLayoutConstraint.activate([
            thumbnailView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            thumbnailView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            thumbnailView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            width,
            pdfView.leadingAnchor.constraint(equalTo: thumbnailView.trailingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pdfView.topAnchor.constraint(equalTo: view.topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        for highlight in item.highlights ?? [] {
            addAnnotations(for: highlight)
        }

        // Highlighter: swipe the Pencil across text. Fingers keep scrolling.
        highlightPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        highlightPan.isEnabled = false
        highlightPan.delegate = self
        pdfView.addGestureRecognizer(highlightPan)

        tap.delegate = self
        pdfView.addGestureRecognizer(tap)
        pdfView.addInteraction(editMenu)

        eraserReturn = EraserAutoReturn(toolPicker: toolPicker)
        // With the pen on, the Pencil's palette, double-tap and squeeze come
        // back when the study pal's chat took the focus.
        pencilFocus = PencilFocusKeeper(
            on: pdfView,
            toolPicker: toolPicker,
            isHandledByPalette: { [weak self] in
                guard let self, self.tool == .ink else { return true }
                return self.isFirstResponder && self.toolPicker.isVisible
            },
            reclaim: { [weak self] in self?.reclaimFocus() ?? false },
            showToolbars: {}
        )
        undoTaps = UndoTapGestures(
            on: pdfView,
            toastHost: view,
            undo: { [weak self] in self?.undo() ?? false },
            redo: { [weak self] in self?.redo() ?? false }
        )

        imageSelection.frame = view.bounds
        imageSelection.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(imageSelection)
        _ = images

        askLasso.frame = view.bounds
        askLasso.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        askLasso.onSelection = { [weak self] rect in self?.finishCircle(in: rect) }
        view.addSubview(askLasso)

        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: pdfView)
        NotificationCenter.default.addObserver(self, selector: #selector(scaleChanged), name: .PDFViewScaleChanged, object: pdfView)

        editor.pageCount = document.pageCount
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !didRestorePosition, pdfView.bounds.height > 0 else { return }
        didRestorePosition = true
        images.attachToScrolling()
        // Wait a turn so PDFView has finished its own layout.
        Task { [weak self] in self?.restorePosition() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        PalWorkspace.shared.register(self)
        // Opened by the study pal at a page: go there once the reader has
        // put you back where you were.
        if let request = PalNavigator.shared.pending(for: item.id), let index = request.pageIndex {
            PalNavigator.shared.done(request)
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                self?.goToPage(index)
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // What the study pal is still writing goes on its page, to be saved.
        for overlay in overlays.values { PalHand.shared.finish(on: overlay.canvasView) }
        saveNow()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if askLasso.isActive { Pal.shared.stopCircling() }
        PalWorkspace.shared.unregister(self)
    }

    // MARK: Toolbar actions

    func apply(tool newTool: PDFTool) {
        tool = newTool
        let inking = newTool == .ink
        pdfView.isInMarkupMode = inking
        highlightPan.isEnabled = newTool == .highlight
        tap.isEnabled = !inking
        for overlay in overlays.values {
            overlay.inkEnabled = inking
        }
        // While highlighting, the Pencil highlights and only fingers scroll.
        if let scrollView = pdfView.firstSubview(ofType: UIScrollView.self) {
            if defaultScrollTouchTypes == nil {
                defaultScrollTouchTypes = scrollView.panGestureRecognizer.allowedTouchTypes
            }
            if newTool == .highlight {
                scrollView.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            } else if let defaultScrollTouchTypes {
                scrollView.panGestureRecognizer.allowedTouchTypes = defaultScrollTouchTypes
            }
        }
        if newTool != .select { pdfView.clearSelection() }
        if newTool != .text { view.endEditing(true) }
        // With the Text tool, a tap on a picture adds a note there.
        images.isEnabled = newTool != .text
        if inking {
            becomeFirstResponder()
            toolPicker.setVisible(true, forFirstResponder: self)
        } else {
            toolPicker.setVisible(false, forFirstResponder: self)
        }
    }

    /// Circling for the study pal: the next loop drawn on a page goes to her.
    private func setCircling(_ on: Bool) {
        if on { view.endEditing(true) }
        askLasso.isActive = on
    }

    /// A loop was drawn: what's inside it goes to the study pal, with the
    /// page it's on and where on it, in page points.
    private func finishCircle(in rect: CGRect) {
        askLasso.isActive = false
        let center = view.convert(CGPoint(x: rect.midX, y: rect.midY), to: pdfView)
        guard let image = askLasso.snapshot(of: view, rect: rect),
              let jpeg = image.jpegData(compressionQuality: 0.85),
              let page = pdfView.page(for: center, nearest: true) else {
            Pal.shared.stopCircling()
            return
        }
        let pageIndex = document.index(for: page)
        let area: CGRect
        if let overlay = overlays[pageIndex] {
            area = view.convert(rect, to: overlay)
        } else {
            // From PDF space (y grows up) to page points from the top-left.
            area = pdfView.convert(view.convert(rect, to: pdfView), to: page).applying(page.shownTransform)
        }
        let nativeRect = pdfView.convert(view.convert(rect, to: pdfView), to: page)
        let selected = page.selection(for: nativeRect)?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        Pal.shared.circled(PalCircle(pageID: palPageID, pageIndex: pageIndex, rect: area,
                                     image: jpeg, printedText: selected))
    }

    func setPageSidebarVisible(_ visible: Bool) {
        thumbnailView.isHidden = !visible
        thumbnailWidth?.constant = visible ? 96 : 0
        UIView.animate(withDuration: 0.25) { self.view.layoutIfNeeded() }
    }

    func goToPage(_ index: Int) {
        guard document.pageCount > 0,
              let page = document.page(at: min(max(index, 0), document.pageCount - 1)) else { return }
        pdfView.go(to: page)
    }

    /// Returns whether there was anything to undo.
    @discardableResult
    func undo() -> Bool {
        let manager = textBoxes.editingBox?.textView.undoManager ?? undoManager
        guard let manager, manager.canUndo else { return false }
        manager.undo()
        return true
    }

    /// Returns whether there was anything to redo.
    @discardableResult
    func redo() -> Bool {
        let manager = textBoxes.editingBox?.textView.undoManager ?? undoManager
        guard let manager, manager.canRedo else { return false }
        manager.redo()
        return true
    }

    private func restoreFocusSoon() {
        Task { [weak self] in
            guard let self, self.textBoxes.editingBox == nil else { return }
            self.reclaimFocus()
        }
    }

    /// With the pen on, takes the keyboard focus back (and the pen palette
    /// with it), unless a text box is being typed in or a sheet is up.
    /// Returns whether the reader has the focus now.
    @discardableResult
    private func reclaimFocus() -> Bool {
        guard tool == .ink, view.window != nil, presentedViewController == nil,
              textBoxes.editingBox == nil else { return false }
        if !isFirstResponder { becomeFirstResponder() }
        toolPicker.setVisible(true, forFirstResponder: self)
        return isFirstResponder
    }

    // MARK: Reading position

    private func restorePosition() {
        defer {
            updatePageIndicator()
            updateTextSharpness()
        }
        guard let position = item.readingPosition,
              let page = document.page(at: position.pageIndex) else { return }
        if abs(position.scale - pdfView.scaleFactorForSizeToFit) > 0.01 {
            pdfView.scaleFactor = position.scale
        }
        pdfView.go(to: PDFDestination(page: page, at: CGPoint(x: position.x, y: position.y)))
    }

    private func currentPosition() -> ReadingPosition? {
        let topLeft = CGPoint(x: pdfView.bounds.minX + 1, y: pdfView.bounds.minY + pdfView.safeAreaInsets.top + 1)
        guard let page = pdfView.page(for: topLeft, nearest: true) else { return nil }
        let point = pdfView.convert(topLeft, to: page)
        return ReadingPosition(pageIndex: document.index(for: page), x: point.x, y: point.y, scale: pdfView.scaleFactor)
    }

    @objc private func pageChanged() {
        updatePageIndicator()
        schedulePositionSave()
        StudyClock.shared.cameToPage(self)
    }

    @objc private func scaleChanged() {
        updateTextSharpness()
        images.updateOverlay()
        schedulePositionSave()
    }

    private func updateTextSharpness() {
        textBoxes.renderScale = TextBoxCoordinator.scale(forZoom: pdfView.scaleFactor, displayScale: traitCollection.displayScale)
    }

    private func updatePageIndicator() {
        if let page = pdfView.currentPage {
            editor.currentPageIndex = document.index(for: page)
        }
    }

    private func schedulePositionSave() {
        positionDebouncer.schedule(after: .milliseconds(600)) { [weak self] in self?.savePosition() }
    }

    private func savePosition() {
        guard didRestorePosition, isModelAlive, let position = currentPosition() else { return }
        item.readingPosition = position
        try? modelContext.save()
    }

    // MARK: Saving

    private var isModelAlive: Bool {
        item.modelContext != nil && !item.isDeleted
    }

    /// Goes up with every change to the PDF's notes and ink, for `palVersion`.
    private var contentVersion = 0

    private func scheduleSave() {
        contentVersion += 1
        saveDebouncer.schedule { [weak self] in self?.save() }
    }

    private func save() {
        guard isModelAlive else { return }
        for pageIndex in dirtyInkPages {
            if let overlay = overlays[pageIndex] { writeInk(from: overlay) }
        }
        dirtyInkPages.removeAll()
        item.modifiedAt = .now
        try? modelContext.save()
    }

    func saveNow() {
        saveDebouncer.flush()
        positionDebouncer.cancel()
        savePosition()
    }

    // MARK: Ink

    private func inkRecord(for pageIndex: Int) -> PageInk? {
        item.pageInk?.first { $0.pageIndex == pageIndex && !$0.isDeleted }
    }

    private func writeInk(from overlay: PageOverlayView) {
        let drawing = overlay.canvasView.drawing
        if let record = inkRecord(for: overlay.pageIndex) {
            if drawing.strokes.isEmpty {
                modelContext.delete(record)
            } else {
                record.drawingData = drawing.dataRepresentation()
            }
        } else if !drawing.strokes.isEmpty {
            let record = PageInk(pageIndex: overlay.pageIndex, drawingData: drawing.dataRepresentation())
            modelContext.insert(record)
            record.pdf = item
        }
    }

    // MARK: Highlights

    private func highlightCurrentSelection() {
        guard let selection = pdfView.currentSelection else { return }
        addHighlight(from: selection)
        pdfView.clearSelection()
    }

    /// Turns a text selection into one highlight per page, snapped to lines,
    /// in the color picked in the toolbar (or `color`).
    private func addHighlight(from selection: PDFSelection, color: HighlightColor? = nil) {
        var rectsByPage: [Int: [CGRect]] = [:]
        var textByPage: [Int: [String]] = [:]
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let rect = line.bounds(for: page)
                guard rect.width > 0.5, rect.height > 0.5 else { continue }
                let pageIndex = document.index(for: page)
                rectsByPage[pageIndex, default: []].append(rect)
                if let text = line.string { textByPage[pageIndex, default: []].append(text) }
            }
        }
        guard !rectsByPage.isEmpty else { return }

        var createdIDs: [UUID] = []
        for (pageIndex, rects) in rectsByPage.sorted(by: { $0.key < $1.key }) {
            let highlight = Highlight(
                pageIndex: pageIndex,
                color: color ?? editor.highlightColor,
                rects: rects.map(CodableRect.init),
                text: (textByPage[pageIndex] ?? []).joined(separator: " ")
            )
            modelContext.insert(highlight)
            highlight.pdf = item
            addAnnotations(for: highlight)
            createdIDs.append(highlight.id)
        }
        registerUndoRemovingHighlights(createdIDs)
        scheduleSave()
    }

    private func addAnnotations(for highlight: Highlight) {
        guard let page = document.page(at: highlight.pageIndex) else { return }
        let color = highlight.color.uiColor
        let annotations = highlight.rects.map { rect in
            let annotation = PDFAnnotation(bounds: rect.cgRect, forType: .highlight, withProperties: nil)
            annotation.color = color
            annotation.userName = highlight.id.uuidString
            page.addAnnotation(annotation)
            return annotation
        }
        highlightAnnotations[highlight.id] = annotations
    }

    private func highlightModel(id: UUID) -> Highlight? {
        item.highlights?.first { $0.id == id && !$0.isDeleted }
    }

    private func removeHighlights(_ ids: [UUID]) {
        var snapshots: [HighlightSnapshot] = []
        for id in ids {
            guard let highlight = highlightModel(id: id) else { continue }
            snapshots.append(HighlightSnapshot(highlight))
            for annotation in highlightAnnotations.removeValue(forKey: id) ?? [] {
                annotation.page?.removeAnnotation(annotation)
            }
            modelContext.delete(highlight)
        }
        guard !snapshots.isEmpty else { return }
        undoManager?.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.restoreHighlights(snapshots) }
        }
        scheduleSave()
    }

    private func restoreHighlights(_ snapshots: [HighlightSnapshot]) {
        for snapshot in snapshots {
            let highlight = snapshot.makeModel()
            modelContext.insert(highlight)
            highlight.pdf = item
            addAnnotations(for: highlight)
        }
        registerUndoRemovingHighlights(snapshots.map(\.id))
        scheduleSave()
    }

    private func registerUndoRemovingHighlights(_ ids: [UUID]) {
        undoManager?.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.removeHighlights(ids) }
        }
    }

    private func setColor(_ color: HighlightColor, forHighlight id: UUID) {
        guard let highlight = highlightModel(id: id) else { return }
        let previous = highlight.color
        highlight.color = color
        for annotation in highlightAnnotations[id] ?? [] {
            annotation.color = color.uiColor
        }
        undoManager?.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.setColor(previous, forHighlight: id) }
        }
        scheduleSave()
    }

    // MARK: Gestures

    @objc private func handleHighlightPan(_ gesture: UIPanGestureRecognizer) {
        let location = gesture.location(in: pdfView)
        switch gesture.state {
        case .began:
            // The pan starts after a little movement; use where the Pencil first landed.
            let translation = gesture.translation(in: pdfView)
            let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            guard let page = pdfView.page(for: start, nearest: true) else { return }
            panStart = (page, pdfView.convert(start, to: page))
            updateHighlightPreview(to: location)
        case .changed:
            updateHighlightPreview(to: location)
        case .ended:
            let selection = selectionForPan(to: location)
            pdfView.highlightedSelections = nil
            panStart = nil
            if let selection { addHighlight(from: selection) }
        default:
            pdfView.highlightedSelections = nil
            panStart = nil
        }
    }

    private func selectionForPan(to location: CGPoint) -> PDFSelection? {
        guard let start = panStart, let page = pdfView.page(for: location, nearest: true) else { return nil }
        let end = pdfView.convert(location, to: page)
        guard let selection = document.selection(from: start.page, at: start.point, to: page, at: end),
              let text = selection.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return selection
    }

    private func updateHighlightPreview(to location: CGPoint) {
        guard let selection = selectionForPan(to: location) else {
            pdfView.highlightedSelections = nil
            return
        }
        selection.color = editor.highlightColor.uiColor
        pdfView.highlightedSelections = [selection]
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let location = gesture.location(in: pdfView)
        let hit = pdfView.hitTest(location, with: nil)
        if hit?.enclosingTextBox != nil || hit is UIControl { return }
        textBoxes.clearSelection()
        // With any tool, a tap off the note being typed in finishes it first.
        if tool != .text, textBoxes.editingBox != nil {
            view.endEditing(true)
            return
        }
        // A tap on a picture selects it (`PDFImageCoordinator`).
        if tool != .text, images.hasImage(at: location) { return }

        switch tool {
        case .text:
            // First tap on empty space just finishes the note being edited.
            if textBoxes.editingBox != nil {
                view.endEditing(true)
                return
            }
            guard let page = pdfView.page(for: location, nearest: false),
                  let overlay = overlays[document.index(for: page)] else { return }
            let point = pdfView.convert(location, to: overlay.textLayer)
            textBoxes.createBox(at: CGPoint(x: point.x - 8, y: point.y - 22), width: 220, pageIndex: overlay.pageIndex)
        case .select, .highlight:
            guard let page = pdfView.page(for: location, nearest: false) else { return }
            let pagePoint = pdfView.convert(location, to: page)
            guard let annotation = page.annotation(at: pagePoint),
                  let rawID = annotation.userName,
                  let id = UUID(uuidString: rawID),
                  highlightAnnotations[id] != nil else { return }
            menuHighlightID = id
            editMenu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: location))
        case .ink:
            break
        }
    }
}

// MARK: - Page overlays

extension PDFReaderController: @preconcurrency PDFPageOverlayViewProvider {
    func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
        let pageIndex = document.index(for: page)
        if let existing = overlays[pageIndex] { return existing }

        let overlay = PageOverlayView(pageIndex: pageIndex)
        if let data = inkRecord(for: pageIndex)?.drawingData, let drawing = try? PKDrawing(data: data) {
            overlay.canvasView.drawing = drawing
        }
        // Set after loading, so loading doesn't count as an edit.
        overlay.canvasView.delegate = self
        overlay.canvasView.tool = toolPicker.selectedTool
        toolPicker.addObserver(overlay.canvasView)
        overlay.inkEnabled = tool == .ink
        overlays[pageIndex] = overlay
        images.showImages(on: overlay)

        for box in item.textBoxes ?? [] where box.pageIndex == pageIndex && !box.isDeleted {
            textBoxes.showView(for: box)
        }
        return overlay
    }

    func pdfView(_ pdfView: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
        guard let overlay = overlayView as? PageOverlayView else { return }
        PalHand.shared.finish(on: overlay.canvasView)
        if dirtyInkPages.remove(overlay.pageIndex) != nil, isModelAlive {
            writeInk(from: overlay)
            scheduleSave()
        }
        textBoxes.forgetViews(in: overlay.textLayer)
        images.forgetViews(on: overlay)
        toolPicker.removeObserver(overlay.canvasView)
        if overlays[overlay.pageIndex] === overlay {
            overlays[overlay.pageIndex] = nil
        }
    }
}

extension PDFReaderController: PKCanvasViewDelegate {
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard let overlay = canvasView.superview as? PageOverlayView else { return }
        dirtyInkPages.insert(overlay.pageIndex)
        scheduleSave()
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        pencilFocus?.pencilTouchedPage()
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        eraserReturn?.canvasDidEndUsingTool()
    }
}

// MARK: - Menus and gesture rules

extension PDFReaderController: UIEditMenuInteractionDelegate {
    /// The menu for a tapped highlight: color, copy, delete.
    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let id = menuHighlightID, let highlight = highlightModel(id: id) else { return nil }
        let current = highlight.color
        let text = highlight.text
        let colors = HighlightColor.allCases.map { color in
            UIAction(title: color.title, image: color.swatchImage, state: color == current ? .on : .off) { [weak self] _ in
                self?.setColor(color, forHighlight: id)
            }
        }
        let copy = UIAction(title: "Copy Text", image: UIImage(systemName: "doc.on.doc")) { _ in
            UIPasteboard.general.string = text
        }
        let delete = UIAction(title: "Delete Highlight", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            self?.removeHighlights([id])
        }
        return UIMenu(children: [UIMenu(title: "Color", options: .displayInline, children: colors), copy, delete])
    }
}

extension PDFReaderController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Our tap runs alongside PDFView's own taps (deselecting text etc.).
        gestureRecognizer === tap
    }
}

// MARK: - The study pal

/// On a PDF, the study pal reads the pages, sees your ink, notes and
/// pictures on them, and can write, mark, highlight and add pictures. The
/// PDF file itself and your own ink stay as they are.
extension PDFReaderController: PalPage {
    var palStableID: UUID { item.id }
    var palItemID: UUID { item.id }
    var palKind: PalPageKind { .pdf }
    var palItemTitle: String { item.title }
    var palWhere: String { "page \(editor.currentPageIndex + 1) of \(document.pageCount)" }
    /// The page in view counts too: turning to another page is a new page for her.
    var palVersion: Int { contentVersion &* 100_000 &+ editor.currentPageIndex }
    var palContentVersion: Int { contentVersion }
    var palPageInView: Int? { editor.currentPageIndex }
    var palPageNumber: Int { editor.currentPageIndex + 1 }
    var palWindow: UIWindow? { view.window }
    var canAddImages: Bool { true }

    private func pageIndex(_ index: Int?) -> Int {
        min(max(index ?? editor.currentPageIndex, 0), max(document.pageCount - 1, 0))
    }

    /// A page's size as it's shown (turned, when the PDF turns it).
    private func pageSize(_ index: Int) -> CGSize {
        document.page(at: index)?.shownSize ?? .zero
    }

    /// The part of a page on screen, in page points, or nil when too little
    /// of it is.
    private func visibleArea(on index: Int) -> CGRect? {
        guard view.window != nil, let page = document.page(at: index) else { return nil }
        let shown = pdfView.bounds.inset(by: pdfView.safeAreaInsets)
        guard shown.width > 0, shown.height > 0 else { return nil }
        let rect = pdfView.convert(shown, to: page).applying(page.shownTransform)
        let visible = rect.intersection(CGRect(origin: .zero, size: page.shownSize))
        return visible.isNull || visible.width < 40 || visible.height < 40 ? nil : visible
    }

    /// A page's ink, with what she's still writing on it.
    private func palInk(on index: Int) -> [PKStroke] {
        let pending = overlays[index].map { PalHand.shared.pendingStrokes(on: $0.canvasView) } ?? []
        return ink(on: index).strokes + pending
    }

    /// A page's ink: from its overlay when it's on screen, or as saved.
    private func ink(on index: Int) -> PKDrawing {
        if let overlay = overlays[index] { return overlay.canvasView.drawing }
        return inkRecord(for: index)?.drawingData.flatMap { try? PKDrawing(data: $0) } ?? PKDrawing()
    }

    var palSelection: String? { pdfView.currentSelection?.string }
    var palSnapshotArea: CGRect { CGRect(origin: .zero, size: pageSize(pageIndex(nil))) }

    func palSnapshot() -> PalSnapshot {
        let index = pageIndex(nil)
        let size = pageSize(index)
        let picture = render(page: index, area: nil)
        var text = "Page \(index + 1) of \(document.pageCount)."
        if let page = document.page(at: index), page.hasTextLayer, let pageText = page.string?.trimmingCharacters(in: .whitespacesAndNewlines), !pageText.isEmpty {
            text += "\n\n" + pageText
        }
        let notes = palNotes(pageIndex: index)
        if !notes.isEmpty { text += "\n\nTheir typed notes on this page:\n" + notes }
        return PalSnapshot(image: picture?.image, area: CGRect(origin: .zero, size: size), imageSize: picture?.size ?? .zero, text: text)
    }

    /// The title, the page in view and the two on each side of it, and the
    /// typed notes on the page in view.
    func palVocabularyText() -> String {
        let index = pageIndex(nil)
        let last = document.pageCount - 1
        var parts = [item.title]
        if last >= 0 {
            for page in max(index - 2, 0)...min(index + 2, last) {
                if let text = document.page(at: page)?.string { parts.append(String(text.prefix(12_000))) }
            }
        }
        parts.append(palNotes(pageIndex: index))
        return parts.joined(separator: "\n")
    }

    func palLook(at area: CGRect?, pageIndex index: Int?, labelHandwriting: Bool) -> (image: Data, area: CGRect)? {
        let index = pageIndex(index)
        let full = CGRect(origin: .zero, size: pageSize(index))
        let area = (area ?? full).intersection(full)
        guard !area.isNull else { return nil }
        let labels = labelHandwriting ? handwriting(on: index).list(ink(on: index), within: area) : []
        guard let picture = render(page: index, area: area, labels: labels) else { return nil }
        return (picture.image, area)
    }

    private func handwriting(on index: Int) -> PalHandwriting {
        if let existing = palHandwriting[index] { return existing }
        let made = PalHandwriting()
        palHandwriting[index] = made
        return made
    }

    func palEraseHandwriting(ids: [String], region: CGRect?, pageIndex index: Int?) -> (result: String, isError: Bool) {
        let index = pageIndex(index)
        guard let overlay = overlays[index] else { return ("Page \(index + 1) isn't on screen. Go to it first (go_to_page).", true) }
        return handwriting(on: index).erase(ids: ids, region: region, on: overlay.canvasView)
    }

    func palMoveHandwriting(ids: [String], to origin: CGPoint, pageIndex index: Int?) -> (result: String, isError: Bool) {
        let index = pageIndex(index)
        guard let overlay = overlays[index] else { return ("Page \(index + 1) isn't on screen. Go to it first (go_to_page).", true) }
        return handwriting(on: index).move(ids: ids, to: origin, on: overlay.canvasView)
    }

    func palShowArea(_ area: CGRect?, pageIndex index: Int?) -> String? {
        let index = pageIndex(index)
        guard let page = document.page(at: index) else { return "There's no page \(index + 1)." }
        if let area {
            // From page points (top-left) to PDF space (y grows up).
            pdfView.go(to: area.applying(page.shownTransform.inverted()), on: page)
        } else {
            goToPage(index)
        }
        return nil
    }

    func palUndo() -> Bool { undo() }
    func palRedo() -> Bool { redo() }

    func palRemoveHighlights(_ text: String, pageIndex index: Int?) -> String? {
        let index = pageIndex(index)
        let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = (item.highlights ?? []).filter { highlight in
            !highlight.isDeleted && highlight.pageIndex == index
                && (wanted.isEmpty || highlight.text.range(of: wanted, options: [.caseInsensitive, .diacriticInsensitive]) != nil)
        }
        guard !matches.isEmpty else { return "No highlight with that text on page \(index + 1)." }
        removeHighlights(matches.map(\.id))
        return nil
    }

    /// A picture of an area of a page (page points from its top-left; nil
    /// for all of it) with the PDF, your highlights, pictures, your ink and
    /// your typed notes, as sharp as she can read it, and numbered boxes on
    /// `labels`.
    private func render(page index: Int, area: CGRect?, labels: [PalInkGroup] = []) -> (image: Data, size: CGSize)? {
        guard let page = document.page(at: index) else { return nil }
        // The page as it's shown: drawing it turns it, when the PDF turns it.
        let box = page.shownSize
        let area = area ?? CGRect(origin: .zero, size: box)
        guard area.width > 0, area.height > 0 else { return nil }
        let scale = min(PalRender.maxPixels / max(area.width, area.height), 6)
        let size = CGSize(width: (area.width * scale).rounded(), height: (area.height * scale).rounded())
        let drawing = ink(on: index)
        var inkImage: UIImage?
        if drawing.strokes.contains(where: { $0.renderBounds.intersects(area) }) {
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                inkImage = drawing.image(from: area, scale: scale)
            }
        }
        let notes = (item.textBoxes ?? []).filter { !$0.isDeleted && $0.pageIndex == index && !$0.plainText.isEmpty }
        let pictures = images.pictures(on: index).filter { $0.frame.intersects(area) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let picture = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let cg = context.cgContext
            // PDF space has y growing up, from the page's bottom-left.
            cg.saveGState()
            cg.translateBy(x: -area.minX * scale, y: (box.height - area.minY) * scale)
            cg.scaleBy(x: scale, y: -scale)
            page.draw(with: .cropBox, to: cg)
            cg.restoreGState()
            // Pictures, ink and notes are in page points from the top-left.
            cg.saveGState()
            cg.scaleBy(x: scale, y: scale)
            cg.translateBy(x: -area.minX, y: -area.minY)
            for shown in pictures { shown.image.draw(in: shown.frame) }
            inkImage?.draw(in: area)
            for note in notes {
                let frame = CGRect(x: note.x, y: note.y, width: note.width, height: textBoxes.height(of: note.id))
                guard frame.intersects(area) else { continue }
                let text = note.richText.flatMap(RichText.decode) ?? NSAttributedString(string: note.plainText, attributes: [.font: TextBoxView.defaultFont])
                text.draw(with: frame.insetBy(dx: 6, dy: 8), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            }
            cg.restoreGState()
            PalRender.drawLabels(labels, area: area, scale: scale, in: cg)
        }
        guard let data = picture.jpegData(compressionQuality: 0.8) else { return nil }
        return (data, size)
    }

    /// The lines of the PDF's own text on a page, in page points from the
    /// top-left, so nothing she adds covers them.
    private func textLines(on index: Int) -> [CGRect] {
        textLineItems(on: index).map(\.rect)
    }

    /// The lines of the PDF's own text on a page, in page points, with ids
    /// t1, t2… in the order the PDF keeps them.
    private func textLineItems(on index: Int) -> [(id: String, rect: CGRect, text: String)] {
        guard let page = document.page(at: index), let all = page.selection(for: page.bounds(for: .cropBox)) else { return [] }
        return all.selectionsByLine()
            .map { (rect: pageRect($0.bounds(for: page), on: page), text: $0.string ?? "") }
            .filter { $0.rect.width > 0 && $0.rect.height > 0 }
            .enumerated()
            .map { (id: "t\($0.offset + 1)", rect: $0.element.rect, text: $0.element.text) }
    }

    /// A rect in PDF coordinates (y up, from the crop box's corner) as page
    /// points from the top-left of the page as it's shown (turned), y down.
    private func pageRect(_ rect: CGRect, on page: PDFPage) -> CGRect {
        rect.applying(page.shownTransform)
    }

    /// How big the book's own letters are on a page, as a capital-letter
    /// height (about 0.58 of a line of its text). Nil when it has no text.
    private func bodyLetterHeight(on index: Int) -> CGFloat? {
        let heights = textLines(on: index).map(\.height).filter { $0 > 3 && $0 < 80 }.sorted()
        guard !heights.isEmpty else { return nil }
        return heights[heights.count / 2] * 0.58
    }

    /// Where some of the PDF's own text is on a page, in page points: the
    /// first place it's found. `exact` is false when only its line was
    /// found and where it sits on the line is worked out from where it
    /// comes in the line's text (Persian PDFs often keep their letters in
    /// forms that typed text doesn't match until it's normalized).
    private func findText(_ words: String, on index: Int) -> (rect: CGRect, exact: Bool)? {
        guard let found = findTextByLine(words, on: index), let first = found.lines.first else { return nil }
        return (found.lines.dropFirst().reduce(first) { $0.union($1) }, found.exact)
    }

    /// Like `findText`, but a piece for each line the words run over.
    private func findTextByLine(_ words: String, on index: Int) -> (lines: [CGRect], exact: Bool)? {
        guard let page = document.page(at: index) else { return nil }
        let query = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        if let content = page.string {
            let range = (content as NSString).range(of: query, options: options)
            if range.location != NSNotFound, let selection = page.selection(for: range) {
                let lines = selection.selectionsByLine()
                    .map { pageRect($0.bounds(for: page), on: page) }
                    .filter { $0.width > 0 && $0.height > 0 }
                if !lines.isEmpty { return (lines, true) }
            }
        }
        let wanted = searchable(query)
        guard !wanted.isEmpty else { return nil }
        for line in textLineItems(on: index) {
            let text = searchable(line.text)
            // Some PDFs keep Persian lines back to front.
            let forward = text.range(of: wanted, options: options)
            guard let found = forward ?? text.range(of: String(wanted.reversed()), options: options) else { continue }
            let total = CGFloat(max(text.count, 1))
            let start = CGFloat(text.distance(from: text.startIndex, to: found.lowerBound)) / total
            let end = CGFloat(text.distance(from: text.startIndex, to: found.upperBound)) / total
            let rect = line.rect
            // A Persian line kept in reading order starts on the right; one
            // kept back to front is in the order it's shown, from the left.
            let fromRight = PalInk.isRightToLeft(line.text) && forward != nil
            let minX = fromRight ? rect.maxX - end * rect.width : rect.minX + start * rect.width
            return ([CGRect(x: minX, y: rect.minY, width: max((end - start) * rect.width, 4), height: rect.height)], false)
        }
        return nil
    }

    /// Where the PDF's own print really is in an area of a page: the box
    /// around its ink, the top of its small letters' bodies (a, e, o) and
    /// the baseline they sit on, in page points. PDFKit's box for a line
    /// runs from the font's highest reach to its lowest, often with some
    /// leading too, so it's taller than the letters and its bottom is well
    /// under them; marks and writing between the lines go by this instead.
    private struct Print {
        let box: CGRect
        let bodyTop: CGFloat
        let baseline: CGFloat
    }

    /// An area of a page drawn in grey, to read the print in any part of it
    /// without drawing the page again for each part.
    private struct PrintRaster {
        /// What's drawn, in page points.
        let area: CGRect
        /// Pixels per page point.
        let scale: CGFloat
        let width: Int
        let height: Int
        /// Bytes from one row of pixels to the next.
        let stride: Int
        let pixels: [UInt8]

        /// The print of one line of text in `part` (page points), or nil
        /// when there's none. Bits of a neighbouring line that reach into it
        /// (the tails of the line above, the tops of the one below) are left
        /// out: only the inked rows joined to the busiest one count.
        func print(in part: CGRect) -> Print? {
            let part = part.intersection(area)
            guard !part.isNull, part.width >= 0.5, part.height >= 0.5 else { return nil }
            let firstColumn = max(Int(((part.minX - area.minX) * scale).rounded(.down)), 0)
            let lastColumn = min(Int(((part.maxX - area.minX) * scale).rounded(.up)), width) - 1
            let firstRow = max(Int(((part.minY - area.minY) * scale).rounded(.down)), 0)
            let lastRow = min(Int(((part.maxY - area.minY) * scale).rounded(.up)), height) - 1
            guard lastColumn >= firstColumn, lastRow >= firstRow else { return nil }
            let dark: UInt8 = 150
            // Dark pixels in each row of the part, from its top.
            var rows = [Int](repeating: 0, count: lastRow - firstRow + 1)
            for row in rows.indices {
                let start = (firstRow + row) * stride
                var count = 0
                for column in firstColumn...lastColumn where pixels[start + column] < dark { count += 1 }
                rows[row] = count
            }
            guard let busiest = rows.indices.max(by: { rows[$0] < rows[$1] }), rows[busiest] > 0 else { return nil }
            var top = busiest, bottom = busiest
            while top > 0, rows[top - 1] > 0 { top -= 1 }
            while bottom < rows.count - 1, rows[bottom + 1] > 0 { bottom += 1 }
            var left = Int.max, right = -1
            for row in top...bottom {
                let start = (firstRow + row) * stride
                for column in firstColumn...lastColumn where pixels[start + column] < dark {
                    left = min(left, column)
                    right = max(right, column)
                }
            }
            guard right >= left else { return nil }
            // The letters' bodies are the busiest rows: the tops and bottoms of
            // a, e, o and s, and the line Persian letters join on.
            let busy = Double(rows[busiest]) * 0.5
            let bodyRows = (top...bottom).filter { Double(rows[$0]) >= busy }
            let firstBody = bodyRows.first ?? top, lastBody = bodyRows.last ?? bottom
            func y(_ row: Int) -> CGFloat { area.minY + CGFloat(firstRow + row) / scale }
            func x(_ column: Int) -> CGFloat { area.minX + CGFloat(column) / scale }
            let ink = CGRect(x: x(left), y: y(top), width: CGFloat(right - left + 1) / scale, height: CGFloat(bottom - top + 1) / scale)
            let baseline = y(lastBody + 1)
            // Persian's busiest rows are only the joining line: its bodies
            // reach at least half way up.
            let bodyTop = min(y(firstBody), baseline - (baseline - ink.minY) * 0.45)
            return Print(box: ink, bodyTop: bodyTop, baseline: baseline)
        }
    }

    /// An area of a page (page points) drawn to read its print, sharp
    /// enough to tell letters' bodies from their tails.
    private func printRaster(of area: CGRect, on index: Int) -> PrintRaster? {
        guard let page = document.page(at: index) else { return nil }
        // The page as it's shown: drawing it turns it, when the PDF turns it.
        let shown = page.shownSize
        let area = area.intersection(CGRect(origin: .zero, size: shown))
        guard !area.isNull, area.width >= 0.5, area.height >= 0.5 else { return nil }
        let scale = min(8, 2400 / area.width, (8_000_000 / (area.width * area.height)).squareRoot())
        let width = max(Int((area.width * scale).rounded(.up)), 1)
        let height = max(Int((area.height * scale).rounded(.up)), 1)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // PDF space has y growing up; the bitmap's first row is the area's top.
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -area.minX, y: -(shown.height - area.maxY))
        page.draw(with: .cropBox, to: context)
        let stride = context.bytesPerRow
        let pixels = Array(UnsafeBufferPointer(start: data.bindMemory(to: UInt8.self, capacity: stride * height), count: stride * height))
        return PrintRaster(area: area, scale: scale, width: width, height: height, stride: stride, pixels: pixels)
    }

    /// The print of one line of text in `area` (page points), or nil when
    /// there's none.
    private func printedInk(in area: CGRect, on index: Int) -> Print? {
        printRaster(of: area, on: index)?.print(in: area)
    }

    /// A piece of the PDF's text fitted to its print: its ink, and where
    /// its letters sit. Left as it is when there's no print in it (or only
    /// a dash or dot, too thin to go by).
    private func fitted(_ rect: CGRect, print raster: PrintRaster?) -> (rect: CGRect, baseline: CGFloat?) {
        guard let print = raster?.print(in: rect.insetBy(dx: -0.5, dy: 0)) else { return (rect, nil) }
        guard print.box.height >= rect.height * 0.3 else {
            return (CGRect(x: print.box.minX, y: rect.minY, width: print.box.width, height: rect.height), nil)
        }
        return (print.box, print.baseline)
    }

    /// Pieces of the PDF's text fitted to their print, the page drawn once
    /// for all of them.
    private func fitted(_ rects: [CGRect], on index: Int) -> [(rect: CGRect, baseline: CGFloat?)] {
        var around = CGRect.null
        for rect in rects { around = around.union(rect.insetBy(dx: -0.5, dy: 0)) }
        let raster = around.isNull ? nil : printRaster(of: around, on: index)
        return rects.map { fitted($0, print: raster) }
    }

    /// Text made easy to match: letters in their plain forms (not the
    /// joined forms some PDFs keep), Persian ی and ک for the Arabic ones,
    /// and no spaces or half-spaces.
    private func searchable(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "ي", with: "ی")
            .replacingOccurrences(of: "ى", with: "ی")
            .replacingOccurrences(of: "ك", with: "ک")
            .filter { !$0.isWhitespace && $0 != "\u{200C}" }
    }

    /// The nearest line of the PDF's text below `rect` that runs under it.
    private func lineBelow(_ rect: CGRect, in lines: [(id: String, rect: CGRect, text: String)]) -> CGRect? {
        lines.map(\.rect)
            .filter { $0.minY > rect.midY && min($0.maxX, rect.maxX) - max($0.minX, rect.minX) > 0 }
            .min { $0.minY < $1.minY }
    }

    /// The nearest line of the PDF's text above `rect` that runs over it.
    private func lineAbove(_ rect: CGRect, in lines: [(id: String, rect: CGRect, text: String)]) -> CGRect? {
        lines.map(\.rect)
            .filter { $0.maxY < rect.midY && min($0.maxX, rect.maxX) - max($0.minX, rect.minX) > 0 }
            .max { $0.maxY < $1.maxY }
    }

    /// Writing tucked into the book's text: where it goes, how big, and
    /// where that is in words, for her.
    private struct Tucked {
        let origin: CGPoint
        let letterHeight: CGFloat
        let note: String
    }

    /// Fits writing into the gap between two lines of the book, the way a
    /// tutor writes between a textbook's lines: as big as `wanted`, shrunk
    /// to fit the gap's height and the text's width on as many lines as
    /// it has "\n"s. Under a line it lines up with the text (on the right
    /// for Persian); above or below some words it's centered on them. A
    /// line's box runs from its tallest letter to its lowest tail, so the
    /// writing may reach a little into the boxes on either side.
    private func tuckIn(_ text: String, at anchor: PalWriteAnchor, on index: Int, wanted: CGFloat) -> (tucked: Tucked?, problem: String?) {
        let lines = textLineItems(on: index)
        let page = pageSize(index)
        let overlap: CGFloat = 0.15
        // The gap goes from just under one line's letters (a little into
        // its sparse tails) to just over the next one's bodies (a little
        // into its sparse tall letters), by where the print really is.
        // Without print to go by, a little into PDFKit's line boxes.
        func under(_ rect: CGRect) -> CGFloat {
            guard let print = printedInk(in: rect, on: index) else { return rect.maxY - rect.height * overlap }
            return print.baseline + (print.box.maxY - print.baseline) * 0.35
        }
        func over(_ rect: CGRect) -> CGFloat {
            guard let print = printedInk(in: rect, on: index) else { return rect.minY + rect.height * overlap }
            return print.box.minY + (print.bodyTop - print.box.minY) * 0.6
        }
        // Its size with capital letters 1 point tall.
        let unit = PalInk.measure(text, letterHeight: 1, maxWidth: nil)
        guard unit.width > 0, unit.height > 0 else { return (nil, "There was nothing to write.") }

        let top: CGFloat, bottom: CGFloat
        let span: ClosedRange<CGFloat>
        let center: CGFloat?
        let placeName: String
        switch anchor {
        case .afterLine(let id):
            guard let line = lines.first(where: { $0.id.caseInsensitiveCompare(id.trimmingCharacters(in: .whitespaces)) == .orderedSame }) else {
                return (nil, "There's no text line \(id) on page \(index + 1). get_page_items lists its lines as text_lines (t1, t2…).")
            }
            let next = lineBelow(line.rect, in: lines)
            top = under(line.rect)
            bottom = next.map(over) ?? line.rect.maxY + line.rect.height * 1.1
            span = min(line.rect.minX, next?.minX ?? .infinity)...max(line.rect.maxX, next?.maxX ?? -.infinity)
            center = nil
            placeName = "under line \(line.id)"
        case .above(let words), .below(let words):
            guard let found = findText(words, on: index) else {
                return (nil, "Couldn't find “\(words)” in the text of page \(index + 1). Give a word or two exactly as the page has them, or use after_line, or x and y.")
            }
            let rect = found.rect
            let isAbove = anchorIsAbove(anchor)
            if isAbove {
                let previous = lineAbove(rect, in: lines)
                top = previous.map(under) ?? rect.minY - rect.height * 1.1
                bottom = over(rect)
            } else {
                let next = lineBelow(rect, in: lines)
                top = under(rect)
                bottom = next.map(over) ?? rect.maxY + rect.height * 1.1
            }
            // It may be wider than the words, but stays over their line.
            let line = lines.first { $0.rect.intersects(rect) }?.rect ?? rect
            let lowest = max(min(line.minX, rect.minX), 4)
            span = lowest...max(min(max(line.maxX, rect.maxX), page.width - 4), lowest + 1)
            center = rect.midX
            placeName = (found.exact ? "" : "about ") + (isAbove ? "above" : "below") + " “\(words)”"
        }

        let room = bottom - top
        let width = span.upperBound - span.lowerBound
        let fitted = min(wanted, room / unit.height, width / unit.width)
        // Smaller than this is too small to read next to the print.
        guard room > 0, width > 0, fitted >= max(wanted * 0.45, 5) else {
            let most = max(min(room / unit.height, width / unit.width), 0)
            return (nil, "That's too big to fit \(placeName): there's room only for letters \(String(format: "%.1f", Double(most))) points tall. Shorten it, split it over two gaps, or write it in the margin with x and y.")
        }
        let size = CGSize(width: unit.width * fitted, height: unit.height * fitted)
        var x: CGFloat
        if let center {
            x = center - size.width / 2
        } else {
            x = PalInk.isRightToLeft(text) ? span.upperBound - size.width : span.lowerBound
        }
        x = min(max(x, span.lowerBound), span.upperBound - size.width)
        let wantedFrame = CGRect(x: x, y: top + (room - size.height) / 2, width: size.width, height: size.height)
        // Not over what's already written in the gap (their notes, or hers):
        // along it to the nearest clear stretch.
        var gap = wantedFrame
        gap.origin.x = span.lowerBound
        gap.size.width = width
        // Long flat lines (underlines, crossings out, her marks) don't
        // count: writing between the lines goes over those, as on paper.
        let written = palInk(on: index).filter { stroke in
            let bounds = stroke.renderBounds
            return !(bounds.height <= max(4, fitted * 0.6) && bounds.width >= bounds.height * 6)
        }
        let clearance = PalClearance(strokes: written, boxes: itemFrames(on: index), near: gap.insetBy(dx: -4, dy: -4))
        guard let frame = clearance.clearAcross(wantedFrame, within: span, step: max(fitted * 0.5, 2), margin: 2,
                                                leftFirst: PalInk.isRightToLeft(text)) else {
            return (nil, "There's already writing \(placeName), with no room left there for this. Write it in another gap, or in the margin with x and y.")
        }
        let note = frame.minX == wantedFrame.minX ? placeName : placeName + " (moved along, clear of what's already written there)"
        return (Tucked(origin: frame.origin, letterHeight: fitted, note: note), nil)
    }

    private func anchorIsAbove(_ anchor: PalWriteAnchor) -> Bool {
        if case .above = anchor { return true }
        return false
    }

    func palStartCircling() { setCircling(true) }
    func palStopCircling() { setCircling(false) }

    func palItems(pageIndex index: Int?) -> String {
        let index = pageIndex(index)
        let size = pageSize(index)
        let notes: [[String: Any]] = (item.textBoxes ?? [])
            .filter { !$0.isDeleted && $0.pageIndex == index }
            .sorted { ($0.y, $0.x) < ($1.y, $1.x) }
            .map { box -> [String: Any] in
                [
                    "id": box.id.uuidString,
                    "kind": "text",
                    "x": box.x.rounded(),
                    "y": box.y.rounded(),
                    "width": box.width.rounded(),
                    "height": textBoxes.height(of: box.id).rounded(),
                    "text": String(box.plainText.prefix(400)),
                    "color": textBoxes.color(of: box.id).map(PalColor.name) ?? "black",
                ] as [String: Any]
            }
        let words = handwriting(on: index).list(ink(on: index), within: nil).map { word -> [String: Any] in
            ["id": word.id, "line": word.line, "x": word.rect.minX.rounded(), "y": word.rect.minY.rounded(), "width": word.rect.width.rounded(), "height": word.rect.height.rounded()]
        }
        let highlights = (item.highlights ?? []).filter { !$0.isDeleted && $0.pageIndex == index }.map { highlight -> [String: Any] in
            ["text": String(highlight.text.prefix(200)), "color": highlight.color.rawValue]
        }
        let description: [String: Any] = [
            "coordinates": "Points on PDF page \(index + 1), from its top-left corner. x grows to the right, y grows down.",
            "page_size": ["width": size.width.rounded(), "height": size.height.rounded()],
            "items": notes + images.describeImages(on: index),
            "handwriting": words,
            "highlights": highlights,
            "text_lines": textLineItems(on: index).map { line -> [String: Any] in
                ["id": line.id, "x": line.rect.minX.rounded(), "y": line.rect.minY.rounded(), "width": line.rect.width.rounded(), "height": line.rect.height.rounded(), "text": String(line.text.prefix(70))]
            },
            "note": "Items are the student's typed notes and pictures. Handwriting is listed word by word with ids for erase_handwriting and move_handwriting; use look_at with label_handwriting to see which is which. text_lines are the PDF's own lines of text, with ids for write_by_hand's after_line and mark's line (their text may come out back to front or in odd letter forms; go by where they are, and look_at when unsure). The PDF's own text can't be changed.",
        ]
        return PalJSON.string(description)
    }

    func palNotes(pageIndex index: Int?) -> String {
        let index = pageIndex(index)
        return (item.textBoxes ?? [])
            .filter { !$0.isDeleted && $0.pageIndex == index && !$0.plainText.isEmpty }
            .sorted { ($0.y, $0.x) < ($1.y, $1.x) }
            .map(\.plainText)
            .joined(separator: "\n\n")
    }

    /// Where to put something new on a page, as its top-left corner: as
    /// close as it can to just right of what was circled (or the top of
    /// the part of the page on screen), covering none of the PDF's text,
    /// the ink, the notes or the pictures. In a lesson, after the first
    /// thing, on the next line under the last one (`PalPlace.under`).
    private func freeSpot(for size: CGSize, on index: Int, in place: PalPlace) -> CGPoint? {
        freeSpot(fitting: [size], slack: 0, on: index, in: place)?.spot
    }

    /// A free spot for one of `sizes` (the same thing laid out wider or
    /// narrower, widest first): the widest that fits about as near where
    /// it belongs as any, within `slack` points (`PalSpot.widest`). From
    /// `start` when it's given (`PalFlow`).
    private func freeSpot(fitting sizes: [CGSize], slack: CGFloat, on index: Int, in place: PalPlace, startingAt start: CGPoint? = nil) -> (spot: CGPoint, index: Int)? {
        let near = place.near
        if near != palPlacedNear {
            palPlacedNear = near
            palPlaced = []
        }
        let page = CGRect(origin: .zero, size: pageSize(index))
        var taken = printAndItems(on: index)
        taken += palInk(on: index).map(\.renderBounds)
        // Only what went on this page: a spot taken on one page is free on the others.
        taken += palPlaced.filter { $0.pageIndex == index }.map { $0.frame }
        // Where they're looking (zoomed in, maybe, or near the page's
        // bottom), not the page's top, which can be off screen. A lesson
        // goes on down the page, and the view follows it.
        let visible = visibleArea(on: index)
        func preferred(_ size: CGSize) -> CGPoint {
            start ?? place.preferredSpot(for: size, besideGap: 12)
                ?? visible.map { CGPoint(x: max($0.minX + 24, 40), y: max($0.minY + 24, 60)) }
                ?? CGPoint(x: 40, y: 60)
        }
        let prefersScreen = place.under == nil && start == nil
        // An exhausted search used to fall below the page and get
        // clamped back over existing work. Report lack of space instead.
        let paper = page.insetBy(dx: 4, dy: 4)
        guard let found = PalSpot.widest(of: sizes, preferred: preferred, visible: visible ?? page, taken: taken,
                                         slack: slack, prefersScreen: prefersScreen, allowed: { paper.contains($0) }) else { return nil }
        palPlaced.append((pageIndex: index, frame: CGRect(origin: found.origin, size: sizes[found.index])))
        return (found.origin, found.index)
    }

    /// Where a page's print, typed notes and pictures are, in page points.
    private func printAndItems(on index: Int) -> [CGRect] {
        textLines(on: index) + itemFrames(on: index)
    }

    /// Where a page's typed notes and pictures are, in page points.
    private func itemFrames(on index: Int) -> [CGRect] {
        let notes = (item.textBoxes ?? []).filter { !$0.isDeleted && $0.pageIndex == index }
            .map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: textBoxes.height(of: $0.id)) }
        return notes + images.frames(on: index)
    }

    /// How tall writing has to be, in page points, to read easily on
    /// screen at this zoom.
    private var readableLetterHeight: CGFloat {
        11 / max(pdfView.scaleFactor, 0.05)
    }

    func palFollow(_ area: CGRect, pageIndex index: Int?) {
        let index = pageIndex(index)
        guard view.window != nil, let page = document.page(at: index),
              let scroller = pdfView.firstSubview(ofType: UIScrollView.self),
              !scroller.isTracking, !scroller.isDragging, !scroller.isDecelerating, !scroller.isZooming else { return }
        // From page points (top-left) to PDF space (y grows up), then to the scroller.
        let rect = area.applying(page.shownTransform.inverted())
        let target = pdfView.convert(pdfView.convert(rect, from: page), to: scroller)
        let safe = scroller.safeAreaInsets
        let comfortable = scroller.bounds.inset(by: UIEdgeInsets(top: safe.top + 70, left: safe.left + 30, bottom: safe.bottom + 130, right: safe.right + 30))
        let shift = PalFollow.shift(toShow: target, in: comfortable)
        guard shift != .zero else { return }
        let inset = scroller.adjustedContentInset
        let size = scroller.contentSize
        var offset = scroller.contentOffset
        offset.x = min(max(offset.x + shift.x, -inset.left), max(size.width - scroller.bounds.width + inset.right, -inset.left))
        offset.y = min(max(offset.y + shift.y, -inset.top), max(size.height - scroller.bounds.height + inset.bottom, -inset.top))
        scroller.setContentOffset(offset, animated: true)
    }

    func palAddText(_ text: String, at origin: CGPoint?, color: UIColor?, in place: PalPlace) -> UUID? {
        let index = pageIndex(place.pageIndex)
        guard overlays[index] != nil else { return nil }
        let width: CGFloat = 260
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: width - 16, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: TextBoxView.defaultFont],
            context: nil
        )
        let size = CGSize(width: width, height: ceil(measured.height) + 24)
        guard let spot = origin.map({ clamped($0, size: size, on: index) }) ?? freeSpot(for: size, on: index, in: place) else { return nil }
        return textBoxes.insertBox(at: spot, width: width, text: text, pageIndex: index, color: color ?? .black)
    }

    /// Puts a picture on a page, even one that isn't on screen (it shows
    /// when they get there). On its own, it's a third of the page wide at
    /// most, so it fits beside the text.
    func palAddImage(_ image: PreparedImage, at origin: CGPoint?, width: CGFloat?, in place: PalPlace) -> (id: UUID, frame: CGRect)? {
        let index = pageIndex(place.pageIndex)
        let page = CGRect(origin: .zero, size: pageSize(index))
        guard page.width > 0, page.height > 0 else { return nil }
        var size = CanvasImageCoordinator.defaultSize(of: image)
        if let width, width.isFinite, width > 0 {
            // Its own shape, at the width she asked for.
            size = CGSize(width: width, height: size.height * width / max(size.width, 1))
        } else {
            let fit = min(1, page.width / 3 / max(size.width, 1), page.height / 3 / max(size.height, 1))
            size = CGSize(width: size.width * fit, height: size.height * fit)
        }
        // No bigger than the page, less a small margin.
        let room = page.insetBy(dx: 8, dy: 8)
        let shrink = min(1, room.width / max(size.width, 1), room.height / max(size.height, 1))
        size = CGSize(width: max(size.width * shrink, 16), height: max(size.height * shrink, 16))
        guard let spot = origin.map({ clamped($0, size: size, on: index) }) ?? freeSpot(for: size, on: index, in: place) else { return nil }
        let frame = PDFImageCoordinator.kept(CGRect(origin: spot, size: size), within: page)
        return (images.add(image, frame: frame, pageIndex: index), frame)
    }

    func palWrite(_ text: String, at origin: CGPoint?, anchor: PalWriteAnchor?, letterHeight: CGFloat?, maxWidth asked: CGFloat?, bold: Bool, color: UIColor?, in place: PalPlace) -> (result: String, isError: Bool) {
        let index = pageIndex(place.pageIndex)
        guard let overlay = overlays[index] else {
            return ("Page \(index + 1) isn't on screen. Ask them to go to it, or write on the page they're on.", true)
        }
        let page = pageSize(index)
        // Without handwriting to match, as big as the book's own letters.
        let style = PalInkReading.style(of: overlay.canvasView.drawing, fallbackHeight: bodyLetterHeight(on: index) ?? max(page.height / 80, 7))
        var height = min(max(letterHeight ?? style.letterHeight, 5), 80)
        let spot: CGPoint
        let maxWidth: CGFloat?
        var placeName = ""
        if let anchor {
            let fit = tuckIn(text, at: anchor, on: index, wanted: height)
            guard let tucked = fit.tucked else { return (fit.problem ?? "Couldn't fit it there.", true) }
            spot = tucked.origin
            height = tucked.letterHeight
            maxWidth = nil
            placeName = " \(tucked.note)"
        } else {
            // Never so small it's hard to read on screen.
            height = min(max(height, readableLetterHeight), 80)
            // The page less its margins, and of that the part in view (clear
            // of the toolbar and the study pal) when there's room there.
            let paper = CGRect(origin: .zero, size: page).insetBy(dx: min(24, page.width * 0.05), dy: 0)
            let scale = max(pdfView.scaleFactor, 0.05)
            var room = paper
            if let visible = visibleArea(on: index)?.inset(by: UIEdgeInsets(top: 60 / scale, left: 0, bottom: 120 / scale, right: 0)).intersection(paper),
               !visible.isNull, visible.width >= height * 16, visible.height >= height * 3 {
                room = visible
            }
            if let x = origin?.x, x < room.minX || x >= room.maxX { room = paper }
            let rightToLeft = place.rightToLeft || PalInk.isRightToLeft(text)
            func measured(_ width: CGFloat) -> CGSize {
                let size = PalInk.measure(text, letterHeight: height, maxWidth: width)
                return CGSize(width: size.width + 6, height: size.height + 6)
            }
            if let origin {
                // From there to the edge of the page in view.
                let width = PalWritingWidth.width(asked: asked, letterHeight: height, across: room.maxX - origin.x, limit: paper.width)
                let area = measured(width)
                // A spot she picked can land on the print or on writing:
                // the nearest clear one instead.
                let wanted = CGRect(origin: origin, size: area)
                let clearance = PalClearance(strokes: palInk(on: index), boxes: printAndItems(on: index),
                                             near: wanted.insetBy(dx: -height * 8, dy: -height * 8))
                spot = clamped(clearance.clearSpot(for: wanted, step: height * 0.5, rings: 10, margin: -2).origin, size: area, on: index)
                maxWidth = width
            } else {
                var flowed: (spot: CGPoint, width: CGFloat)?
                if place.near == nil, place.under == nil {
                    // Like a teacher: on the next free lines after the print
                    // in view, lined up with the book's text (on the right
                    // in Persian), across the rest of the page.
                    let taken = printAndItems(on: index) + palInk(on: index).map(\.renderBounds)
                        + palPlaced.filter { $0.pageIndex == index }.map { $0.frame }
                    let column = PalFlow.column(content: taken, room: room, rightToLeft: rightToLeft)
                    let width = PalWritingWidth.width(asked: asked, letterHeight: height, across: column.width, limit: paper.width)
                    let area = measured(width)
                    let top = PalFlow.top(for: area.height, in: column, content: taken, gap: height * 0.8 + 6)
                    // Only in view and on the page: on a page full of print
                    // the room is in its margins instead (below).
                    if top + area.height <= min(room.maxY, page.height - 8) {
                        let start = CGPoint(x: rightToLeft ? column.maxX - area.width : column.minX, y: top)
                        if let found = freeSpot(fitting: [area], slack: 0, on: index, in: place, startingAt: start) {
                            flowed = (found.spot, width)
                        }
                    }
                }
                if let flowed {
                    spot = flowed.spot
                    maxWidth = flowed.width
                } else {
                    // The widest lines that find room near where it belongs:
                    // a book's free space is mostly wide gaps between
                    // paragraphs and at the top and bottom, and narrow
                    // margins.
                    var across = room.width
                    if let under = place.under {
                        across = rightToLeft ? under.maxX - room.minX : room.maxX - under.minX
                    }
                    let width = PalWritingWidth.width(asked: asked, letterHeight: height, across: across, limit: paper.width)
                    let widths = asked == nil ? PalWritingWidth.choices(from: width, letterHeight: height) : [width]
                    let areas = widths.map(measured)
                    guard let chosen = freeSpot(fitting: areas, slack: height * 6, on: index, in: place) else {
                        return ("No clear space for this writing. Use a shorter anchored gloss or the board.", true)
                    }
                    spot = chosen.spot
                    maxWidth = widths[chosen.index]
                }
            }
        }
        let writing = PalInk.handwriting(
            text,
            origin: spot,
            letterHeight: height,
            maxWidth: maxWidth,
            color: PalInkReading.readable(color ?? style.color),
            penWidth: PalInkReading.penWidth(style, letterHeight: height, bold: bold, minimum: 1.2 / max(pdfView.scaleFactor, 0.05)),
            seed: UInt64.random(in: 1...UInt64.max)
        )
        guard !writing.strokes.isEmpty else { return ("There was nothing to write.", true) }
        PalInkEditing.add(writing.strokes, to: overlay.canvasView, actionName: "Writing")
        let box = writing.bounds
        return ("Wrote it by hand on page \(index + 1)\(placeName) at x \(Int(box.minX)), y \(Int(box.minY)), width \(Int(box.width)), height \(Int(box.height)), with capital letters \(String(format: "%.1f", Double(height))) points tall.", false)
    }

    func palMark(_ mark: PalInk.Mark, around rect: CGRect?, target: PalMarkTarget?, to: CGPoint?, color: UIColor?, in place: PalPlace) -> (result: String, isError: Bool) {
        let index = pageIndex(place.pageIndex)
        guard let overlay = overlays[index] else {
            return ("Page \(index + 1) isn't on screen. Ask them to go to it.", true)
        }
        // What to mark, a piece per line of the PDF's text it covers, each
        // fitted to its print.
        var pieces: [(rect: CGRect, baseline: CGFloat?)] = []
        var rightToLeft = false
        var what: String
        let lines = textLineItems(on: index)
        switch target {
        case .text(let words)?:
            guard let found = findTextByLine(words, on: index) else {
                return ("Couldn't find “\(words)” in the text of page \(index + 1). Give a word or a few exactly as the page has them, or a text_lines id as `line`.", true)
            }
            pieces = fitted(found.lines, on: index)
            rightToLeft = PalInk.isRightToLeft(words)
            what = (found.exact ? "" : "about where it says ") + "“\(words)”"
        case .line(let id)?:
            guard let line = lines.first(where: { $0.id.caseInsensitiveCompare(id.trimmingCharacters(in: .whitespaces)) == .orderedSame }) else {
                return ("There's no text line \(id) on page \(index + 1). get_page_items lists its lines as text_lines (t1, t2…).", true)
            }
            pieces = fitted([line.rect], on: index)
            rightToLeft = PalInk.isRightToLeft(line.text)
            what = "line \(line.id)"
        case nil:
            guard let rect else { return ("Give the area to mark, or the `text` or `line` to mark.", true) }
            what = "the area"
            // The lines of the PDF's text in the area, cut to its width and
            // fitted to their print: a guessed area is often a little off,
            // or a whole line's box, taller than its letters.
            var inside = lines.filter { line in
                rect.minY <= line.rect.midY && line.rect.midY <= rect.maxY
                    && min(line.rect.maxX, rect.maxX) - max(line.rect.minX, rect.minX) > min(line.rect.height, rect.width) * 0.5
            }
            // An area that's mostly something else (a figure with a few
            // labels) is marked as it is.
            let covered = inside.reduce(CGFloat(0)) { sum, line in
                let shared = line.rect.intersection(rect)
                return sum + (shared.isNull ? 0 : shared.width * shared.height)
            }
            if covered < rect.width * rect.height * 0.35 { inside = [] }
            pieces = fitted(inside.map { line in
                let left = max(line.rect.minX, rect.minX), right = min(line.rect.maxX, rect.maxX)
                return CGRect(x: left, y: line.rect.minY, width: right - left, height: line.rect.height)
            }, on: index)
            if !inside.isEmpty {
                rightToLeft = inside.contains { PalInk.isRightToLeft($0.text) }
                what = inside.count == 1 ? "line \(inside[0].id)" : "lines \(inside.first!.id)–\(inside.last!.id)"
            }
            // Their handwriting (or a picture) in it is part of what's marked too.
            let written: [CGRect] = ink(on: index).strokes.map(\.renderBounds).filter { bounds in
                let shared = bounds.intersection(rect)
                return !shared.isNull && shared.width * shared.height >= bounds.width * bounds.height * 0.5
            }
            let pictures: [CGRect] = images.frames(on: index).filter { rect.contains(CGPoint(x: $0.midX, y: $0.midY)) }
            let surrounds: Set<PalInk.Mark> = [.circle, .box, .bracket, .arrow]
            if pieces.isEmpty {
                pieces = [(rect, nil)]
            } else if !(written.isEmpty && pictures.isEmpty), surrounds.contains(mark) {
                var around = CGRect.null
                for frame in pieces.map(\.rect) + written + pictures { around = around.union(frame) }
                pieces = [(around, nil)]
            }
        }
        guard let first = pieces.first else { return ("There was nothing to mark there.", true) }

        let style = PalInkReading.style(of: overlay.canvasView.drawing, fallbackHeight: 10)
        // As thick as their pen, and never too fine to see at this zoom.
        let penWidth = max(style.penWidth, 1.5, 1.6 / max(pdfView.scaleFactor, 0.05))
        // As easy to see as her writing: a pale color goes deeper.
        let paint = PalInkReading.readable(color ?? PalColor.red)
        let all = pieces.dropFirst().reduce(first.rect) { $0.union($1.rect) }
        // Lines under or through each line of it; one mark around all of
        // it; a tick or cross after its last line.
        let marked: [(rect: CGRect, baseline: CGFloat?)]
        switch mark {
        case .underline, .doubleUnderline, .strike: marked = pieces
        case .check, .cross: marked = [pieces[pieces.count - 1]]
        default: marked = [(all, pieces.count == 1 ? first.baseline : nil)]
        }
        var strokes: [PKStroke] = []
        for piece in marked {
            strokes += PalInk.mark(mark, around: piece.rect, baseline: piece.baseline, rightToLeft: rightToLeft, to: to, color: paint, penWidth: penWidth, seed: UInt64.random(in: 1...UInt64.max))
        }
        guard !strokes.isEmpty else { return ("Couldn't draw that mark.", true) }
        PalInkEditing.add(strokes, to: overlay.canvasView, actionName: "Mark")
        return ("Marked \(what) on page \(index + 1), whose print is at x \(Int(all.minX)), y \(Int(all.minY)), width \(Int(all.width.rounded())), height \(Int(all.height.rounded())).", false)
    }

    func palMotionCanvas(pageIndex: Int?) -> PKCanvasView? { overlays[self.pageIndex(pageIndex)]?.canvasView }

    func palDraw(_ strokes: [String], labels: [PalInk.SketchLabel], at origin: CGPoint?, size: CGSize, color: UIColor?, penWidth: CGFloat?, in place: PalPlace) -> (result: String, isError: Bool) {
        let index = pageIndex(place.pageIndex)
        guard let overlay = overlays[index] else {
            return ("Page \(index + 1) isn't on screen. Ask them to go to it, or draw on the page they're on.", true)
        }
        let style = PalInkReading.style(of: overlay.canvasView.drawing, fallbackHeight: 10)
        let area = CGSize(width: size.width + 6, height: size.height + 6)
        guard let spot = origin.map({ clamped($0, size: area, on: index) }) ?? freeSpot(for: area, on: index, in: place) else {
            return ("No clear space for this diagram. Use the board or a smaller drawing.", true)
        }
        let sketch = PalInk.sketch(
            strokes,
            in: CGRect(origin: spot, size: size),
            color: color ?? style.color,
            penWidth: penWidth ?? max(style.penWidth, 1.6, 1.8 / max(pdfView.scaleFactor, 0.05)),
            seed: UInt64.random(in: 1...UInt64.max)
        ).labelled(labels, style: style, color: color ?? style.color, readable: readableLetterHeight,
                   clearOf: palInk(on: index), boxes: printAndItems(on: index))
        guard !sketch.strokes.isEmpty else {
            return ("There was nothing to draw. Give each stroke as pen commands (M 10 10 L 50 50) or as x y numbers.", true)
        }
        PalInkEditing.add(sketch.strokes, to: overlay.canvasView, actionName: "Drawing")
        return ("On page \(index + 1): " + sketch.summary, false)
    }

    func palReadPages(_ pages: ClosedRange<Int>) -> String? {
        let last = document.pageCount - 1
        guard last >= 0 else { return "This PDF has no pages." }
        let lower = max(pages.lowerBound, 0)
        guard lower <= last else { return "This PDF has only \(document.pageCount) pages." }
        let range = lower...min(max(pages.upperBound, lower), last)
        var pagesRead: [String] = []
        var characters = 0
        for index in range {
            if pagesRead.count == 12 || characters >= 24_000 {
                pagesRead.append("More pages requested. Continue with read_pages from page \(index + 1) through \(range.upperBound + 1).")
                break
            }
            // This runs on the main thread: a scanned page's text would be
            // recognized right here, and a long scan would freeze Memor
            // until the system stopped it. look_at reads those.
            let text = autoreleasepool {
                guard let page = document.page(at: index), page.hasTextLayer else { return "" }
                return page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
            characters += text.count
            pagesRead.append("Page \(index + 1):\n" + (text.isEmpty ? "(no text: it may be a scan or a picture; use look_at to see it)" : text))
        }
        return pagesRead.joined(separator: "\n\n")
    }

    func palHighlight(_ text: String, pageIndex index: Int?, color: HighlightColor) -> String? {
        let index = pageIndex(index)
        guard let page = document.page(at: index) else { return "There's no page \(index + 1)." }
        // Only this page is searched, so a long PDF doesn't hold things up.
        let pageText = (page.string ?? "") as NSString
        let range = pageText.range(of: text, options: [.caseInsensitive, .diacriticInsensitive])
        guard range.location != NSNotFound, let hit = page.selection(for: range) else {
            return "Couldn't find that text on page \(index + 1). Give it exactly as it appears there, or a shorter part of it."
        }
        addHighlight(from: hit, color: color)
        return nil
    }

    func palMoveItem(_ id: UUID, to origin: CGPoint) -> String? {
        if let index = images.pageIndex(of: id) {
            return images.changeImage(id, origin: origin, page: CGRect(origin: .zero, size: pageSize(index)))
        }
        guard let box = textBoxes.box(id), let index = box.pageIndex else { return Self.unknownNote }
        let origin = clamped(origin, size: CGSize(width: box.width, height: 40), on: index)
        UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseInOut]) {
            _ = self.textBoxes.setBoxFrame(id: id, origin: origin)
        }
        return nil
    }

    func palResizeItem(_ id: UUID, width: CGFloat) -> String? {
        if let index = images.pageIndex(of: id) {
            return images.changeImage(id, width: width, page: CGRect(origin: .zero, size: pageSize(index)))
        }
        guard let box = textBoxes.box(id), let index = box.pageIndex else { return Self.unknownNote }
        let width = min(width, max(pageSize(index).width - box.x, 80))
        UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseInOut]) {
            _ = self.textBoxes.setBoxFrame(id: id, width: width)
        }
        return nil
    }

    func palEditText(_ id: UUID, text: String) -> String? {
        if images.hasImage(id) { return "Pictures can't be edited, only moved, resized or deleted." }
        return textBoxes.replaceText(id: id, with: text) ? nil : Self.unknownNote
    }

    func palDeleteItem(_ id: UUID) -> String? {
        if images.hasImage(id) { return images.deleteImage(id) }
        guard textBoxes.box(id) != nil else { return Self.unknownNote }
        textBoxes.removeBox(id: id, undoable: true)
        return nil
    }

    func palHasItem(_ id: UUID) -> Bool {
        textBoxes.box(id) != nil || images.hasImage(id)
    }

    func palRecolor(notes: [UUID], ink: [String], region: CGRect?, color: UIColor, pageIndex index: Int?) -> (result: String, isError: Bool) {
        var done: [String] = []
        var problems: [String] = []
        let colored = notes.filter { textBoxes.setColor(id: $0, to: color) }
        if !colored.isEmpty { done.append("Colored \(colored.count) typed note\(colored.count == 1 ? "" : "s").") }
        for id in notes where !colored.contains(id) {
            problems.append(images.hasImage(id) ? "Pictures keep their own colors." : "No typed note with id \(id.uuidString) in this PDF.")
        }
        if !ink.isEmpty || region != nil {
            let index = pageIndex(index)
            if let overlay = overlays[index] {
                let inked = handwriting(on: index).recolor(ids: ink, region: region, to: color, on: overlay.canvasView)
                if inked.isError { problems.append(inked.result) } else { done.append(inked.result) }
            } else {
                problems.append("Page \(index + 1) isn't on screen, so its ink wasn't colored. Go to it first (go_to_page).")
            }
        }
        guard !done.isEmpty else { return (problems.joined(separator: " "), true) }
        return ((done + problems).joined(separator: " "), false)
    }

    private static let unknownNote = "No typed note or picture with that id in this PDF. Call get_page_items for the current ids."

    /// Keeps something on its page.
    private func clamped(_ origin: CGPoint, size: CGSize, on index: Int) -> CGPoint {
        let page = pageSize(index)
        guard page.width > 0, page.height > 0 else { return origin }
        return CGPoint(
            x: max(4, min(origin.x, page.width - size.width - 4)),
            y: max(4, min(origin.y, page.height - size.height - 4))
        )
    }
}
