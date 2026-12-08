import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// The first screen: the study pal's quizzes in a row on top (when there
/// are any), then notebooks, then PDFs. Tapping one opens it
/// in this same window; Back returns here. Touch and hold one for Open in
/// New Window, to put it in a window of its own.
struct LibraryView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @Environment(\.scenePhase) private var scenePhase
    @Bindable private var navigator = AppNavigator.shared

    @Query(sort: \Notebook.modifiedAt, order: .reverse) private var notebooks: [Notebook]
    @Query(sort: \PDFItem.lastOpenedAt, order: .reverse) private var pdfs: [PDFItem]
    @Query(sort: \PracticeSet.createdAt, order: .reverse) private var practiceSets: [PracticeSet]

    @State private var showsImporter = false
    @State private var importMessage: String?
    @State private var isDropTargeted = false
    @State private var renameTarget: LibraryItem?
    @State private var renameText = ""
    @State private var deleteTarget: LibraryItem?
    @State private var showsSettings = false
    @State private var showsStudyTime = false

    private let columns = [GridItem(.adaptive(minimum: 170, maximum: 240), spacing: 20, alignment: .top)]

    var body: some View {
        NavigationStack(path: $navigator.path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    if !practiceSets.isEmpty {
                        practiceRow
                    }

                    section("Notebooks") {
                        ForEach(notebooks) { notebook in
                            Button { open(.notebook(notebook.id)) } label: {
                                NotebookCard(notebook: notebook)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { menu(for: .notebook(notebook)) }
                        }
                    }

                    section("PDFs") {
                        ForEach(pdfs) { pdf in
                            Button { open(.pdf(pdf.id)) } label: {
                                PDFCard(pdf: pdf)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { menu(for: .pdf(pdf)) }
                        }
                    }
                }
                .padding(24)
            }
            // PDFs dropped on the library, not on an open notebook or PDF.
            .dropDestination(for: PDFDrop.self) { drops, _ in
                importPDFs(drops.map(\.url), openAfterImport: false, removeSourcesAfterImport: true)
                return !drops.isEmpty
            } isTargeted: { isDropTargeted = $0 }
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 24)
                        .strokeBorder(.tint, lineWidth: 3)
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .navigationTitle("Memor")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    StudyTimeButton { showsStudyTime = true }
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showsSettings = true } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                    Menu {
                        Button { createNotebook() } label: {
                            Label("New Notebook", systemImage: "book.closed")
                        }
                        Button { showsImporter = true } label: {
                            Label("Import PDF", systemImage: "doc.badge.plus")
                        }
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $showsSettings) {
                SettingsView()
            }
            .navigationDestination(for: OpenTarget.self) { target in
                ItemScreen(target: target)
            }
        }
        .fileImporter(isPresented: $showsImporter, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                importPDFs(urls, openAfterImport: false)
            case .failure(let error):
                importMessage = error.localizedDescription
            }
        }
        // On the whole stack, so a widget can open it over a notebook too.
        .sheet(isPresented: $showsStudyTime) {
            StudyTimeView()
                .presentationSizing(.page)
        }
        // The study pal, over the library and whatever is open on top of it.
        .overlay { PalOverlay() }
        // What you do with a notebook or PDF open is study in it.
        .countsStudyTime { AppNavigator.shared.path.last }
        // "Open in Memor" from Files, Mail or Safari. The system hands
        // over a copy in the Inbox folder, which is removed after importing.
        .onOpenURL { url in
            // A Study Time widget.
            if url.scheme == StudyTimeSnapshot.url.scheme {
                guard showsSettings else {
                    showsStudyTime = true
                    return
                }
                // One sheet at a time: Settings goes first.
                showsSettings = false
                Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    showsStudyTime = true
                }
                return
            }
            importPDFs([url], openAfterImport: true, removeSourcesAfterImport: url.pathComponents.contains("Inbox"))
        }
        // The main window takes it, instead of a second one opening for it.
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        // The window you're using opens and closes windows (another may
        // have closed).
        .onAppear {
            navigator.openWindow = openWindow
            navigator.dismissWindow = dismissWindow
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            navigator.openWindow = openWindow
            navigator.dismissWindow = dismissWindow
        }
        .alert("Rename", isPresented: isRenaming, presenting: renameTarget) { item in
            TextField("Name", text: $renameText)
            Button("Save") { rename(item, to: renameText) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Delete “\(deleteTarget?.title ?? "")”?",
            isPresented: isDeleting,
            titleVisibility: .visible,
            presenting: deleteTarget
        ) { item in
            Button("Delete", role: .destructive) { delete(item) }
        } message: { _ in
            Text("This can't be undone.")
        }
        .alert("Couldn't import", isPresented: showsImportMessage) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importMessage ?? "")
        }
    }

    // MARK: Layout

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.title2.bold())
            LazyVGrid(columns: columns, alignment: .leading, spacing: 28) {
                content()
            }
        }
    }

    /// Every quiz she made, newest first, so one closed before it was
    /// finished can be picked up again. One row that scrolls sideways, so
    /// the notebooks stay in view however many there are.
    private var practiceRow: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Practice")
                .font(.title2.bold())
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 20) {
                    ForEach(practiceSets) { set in
                        Button { open(.practice(set.id)) } label: {
                            PracticeCard(set: set)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { menu(for: .practice(set)) }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
    }

    @ViewBuilder
    private func menu(for item: LibraryItem) -> some View {
        Button { open(item.target) } label: {
            Label("Open", systemImage: "arrow.up.forward.square")
        }
        if supportsMultipleWindows {
            Button { navigator.openInNewWindow(item.target) } label: {
                Label("Open in New Window", systemImage: "macwindow.badge.plus")
            }
        }
        Button {
            renameText = item.title
            renameTarget = item
        } label: {
            Label("Rename", systemImage: "pencil")
        }
        Button(role: .destructive) { deleteTarget = item } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    // MARK: Actions

    private func open(_ target: OpenTarget) {
        navigator.open(target)
    }

    private func createNotebook() {
        let notebook = Notebook()
        modelContext.insert(notebook)
        let firstPage = notebook.ensureFirstPage(in: modelContext)
        Thumbnails.writeBlankNotebookThumbnail(id: firstPage.id)
        try? modelContext.save()
        open(.notebook(notebook.id))
    }

    private func importPDFs(_ urls: [URL], openAfterImport: Bool, removeSourcesAfterImport: Bool = false) {
        Task {
            var failedNames: [String] = []
            for url in urls {
                do {
                    let imported = try await Task.detached { try PDFImporter.importFile(at: url) }.value
                    let item = PDFItem(id: imported.id, title: imported.title, fileName: imported.fileName, pageCount: imported.pageCount)
                    item.fileData = imported.data
                    modelContext.insert(item)
                    try? modelContext.save()
                    if openAfterImport { open(.pdf(item.id)) }
                } catch {
                    failedNames.append(url.lastPathComponent)
                }
                if removeSourcesAfterImport { FileStore.removeItem(at: url) }
            }
            if !failedNames.isEmpty {
                importMessage = "\(failedNames.formatted()) couldn't be read as a PDF."
            }
        }
    }

    private func rename(_ item: LibraryItem, to newTitle: String) {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        switch item {
        case .notebook(let notebook): notebook.title = title
        case .pdf(let pdf): pdf.title = title
        case .practice(let set): set.title = title
        }
        try? modelContext.save()
    }

    private func delete(_ item: LibraryItem) {
        switch item {
        case .notebook(let notebook):
            FileStore.removeItem(at: FileStore.thumbnailURL(for: notebook.id))
            for page in notebook.pages ?? [] {
                FileStore.removeItem(at: FileStore.thumbnailURL(for: page.id))
            }
            modelContext.delete(notebook)
        case .pdf(let pdf):
            FileStore.removeItem(at: FileStore.pdfURL(fileName: pdf.fileName))
            FileStore.removeItem(at: FileStore.thumbnailURL(for: pdf.id))
            modelContext.delete(pdf)
        case .practice(let set):
            // Its page in the Practice notebook stays.
            modelContext.delete(set)
        }
        try? modelContext.save()
    }

    // MARK: Bindings

    private var isRenaming: Binding<Bool> {
        Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })
    }

    private var isDeleting: Binding<Bool> {
        Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })
    }

    private var showsImportMessage: Binding<Bool> {
        Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })
    }
}

enum LibraryItem {
    case notebook(Notebook)
    case pdf(PDFItem)
    case practice(PracticeSet)

    var title: String {
        switch self {
        case .notebook(let notebook): notebook.title
        case .pdf(let pdf): pdf.title
        case .practice(let set): set.title
        }
    }

    var target: OpenTarget {
        switch self {
        case .notebook(let notebook): .notebook(notebook.id)
        case .pdf(let pdf): .pdf(pdf.id)
        case .practice(let set): .practice(set.id)
        }
    }
}

/// A PDF dropped onto the library. The file is copied out of the drop
/// session right away, because the system deletes the original afterwards.
struct PDFDrop: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .pdf) { received in
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appending(path: received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PDFDrop(url: copy)
        }
    }
}
