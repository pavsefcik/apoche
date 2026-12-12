import AppKit
import Combine
import Foundation

/// State for the Bookmarks face. Search, sort, ranked rows, inline add/edit and
/// multi-select delete all live here; the face switching and the panel belong
/// to `HUDModel`/`HUDController`.
@MainActor
final class BookmarksPanelModel: ObservableObject {
    struct EditorRequest: Identifiable {
        let id = UUID()
        let bookmark: Bookmark?
        let initialPath: String

        /// A form opened by Finder's “Add Bookmark” closes the HUD after saving:
        /// the user came from Finder, so finishing means going back.
        let closeAfterSave: Bool
    }

    /// Typed into the search field. Filtering runs on every keystroke; at
    /// bookmark-list sizes the ranking is a few dozen microseconds.
    @Published var query = "" {
        didSet { refresh() }
    }

    @Published var sort: BookmarkSort = .relevance {
        didSet { refresh() }
    }

    /// Non-nil while the inline form replaces the list.
    @Published var editor: EditorRequest?

    /// Delete mode lives here rather than in the view: Escape has to be able to
    /// step out of it before it closes the HUD, and switching faces must always
    /// end it.
    @Published private(set) var deleteMode = false
    @Published var deleteSelection = Set<Bookmark.ID>()

    @Published private(set) var results: [Bookmark] = []
    @Published private(set) var selectedID: Bookmark.ID?

    struct ScrollRequest: Equatable {
        let id: String
        let generation: Int
    }

    @Published private(set) var scrollRequest: ScrollRequest?
    private var scrollGeneration = 0

    let store: BookmarkStore
    private var storeObserver: AnyCancellable?

    /// Opening and editing leave the face: the controller closes the HUD and
    /// hands the path to Finder or the browser.
    var openHandler: ((Bookmark, OpenMode?) -> Void)?

    init(store: BookmarkStore) {
        self.store = store

        // Pin, delete and edit happen from this face; keep the visible list in
        // step without waiting for the next keystroke.
        storeObserver = store.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    var selectedResult: Bookmark? {
        guard let selectedID else { return nil }
        return results.first { $0.id == selectedID }
    }

    var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var suggestedPath: String {
        BookmarkCoordinator.shared.suggestedNewBookmarkPath()
    }

    /// Reloads the file and clears the transient state; called when the face is
    /// about to become visible.
    func reset() {
        store.load()
        editor = nil
        endDeleteMode()
        query = ""
        refresh()
    }

    func dismissEditor() {
        editor = nil
        refresh()
    }

    func presentEditor(existing: Bookmark?, initialPath: String, closeAfterSave: Bool = false) {
        AppDelegate.log("editor requested; path=\(initialPath)")
        editor = EditorRequest(
            bookmark: existing,
            initialPath: initialPath,
            closeAfterSave: closeAfterSave
        )
    }

    /// Selects a bookmark after it was saved and makes sure the list shows it:
    /// a filter that would hide the row is dropped.
    func focus(_ bookmark: Bookmark) {
        if !results.contains(where: { $0.id == bookmark.id }) {
            query = ""
        }
        refresh()
        selectedID = bookmark.id
        requestScroll(to: bookmark.id)
    }

    func refresh() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        results = BookmarkRanker.arrange(store.bookmarks, query: trimmed, sort: sort)

        if let selectedID, results.contains(where: { $0.id == selectedID }) {
            return
        }
        selectedID = results.first?.id
    }

    func moveSelection(_ delta: Int) {
        guard !results.isEmpty else { return }
        let current = results.firstIndex { $0.id == selectedID } ?? 0
        let next = min(max(current + delta, 0), results.count - 1)
        selectedID = results[next].id
        requestScroll(to: selectedID)
    }

    func select(_ bookmark: Bookmark) {
        selectedID = bookmark.id
    }

    func commit(openMode: OpenMode? = nil) {
        guard !deleteMode, let selectedResult else {
            NSSound.beep()
            return
        }
        openHandler?(selectedResult, openMode)
    }

    private func requestScroll(to id: Bookmark.ID?) {
        guard let id else { return }
        scrollGeneration += 1
        scrollRequest = ScrollRequest(id: id, generation: scrollGeneration)
    }

    func togglePin(_ bookmark: Bookmark) {
        store.setPinned(!bookmark.pinned, path: bookmark.path)
    }

    // MARK: - Delete mode

    func beginDeleteMode(with bookmark: Bookmark?) {
        deleteMode = true
        deleteSelection = Set([bookmark?.id].compactMap { $0 })
    }

    func endDeleteMode() {
        guard deleteMode || !deleteSelection.isEmpty else { return }
        deleteMode = false
        deleteSelection.removeAll()
    }

    func toggleDelete(_ bookmark: Bookmark) {
        if deleteSelection.contains(bookmark.id) {
            deleteSelection.remove(bookmark.id)
        } else {
            deleteSelection.insert(bookmark.id)
        }
    }

    func performDelete() {
        guard !deleteSelection.isEmpty else { return }
        try? store.remove(paths: deleteSelection)
        endDeleteMode()
    }

    var allSelected: Bool {
        !results.isEmpty && deleteSelection.count == results.count
    }

    var deleteButtonTitle: String {
        if deleteSelection.isEmpty { return L("Delete") }
        return String(format: L("Delete %d"), deleteSelection.count)
    }
}
