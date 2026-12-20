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
        /// Add flows pin the saved path automatically, even when the path was
        /// already present as an unpinned auto-captured entry.
        let forcePinned: Bool
        /// ⌘D / Add description opens the editor with the description focused.
        let focusDescription: Bool
    }

    /// Typed into the search field. Filtering runs on every keystroke; at
    /// bookmark-list sizes the ranking is a few dozen microseconds.
    @Published var query = "" {
        didSet { queryDidChange() }
    }

    @Published var sort: BookmarkSort = .recentlyAdded {
        didSet { refresh() }
    }

    /// Non-nil while the inline form replaces the list.
    @Published var editor: EditorRequest?

    @Published private(set) var results: [Bookmark] = []
    @Published private(set) var selectedID: Bookmark.ID?

    /// Bumped when Copy was used; the view shows its confirmation toast.
    @Published private(set) var copiedGeneration = 0

    struct ScrollRequest: Equatable {
        let id: String
        let generation: Int
    }

    @Published private(set) var scrollRequest: ScrollRequest?
    private var scrollGeneration = 0

    /// ⌘F arms the search box for Foundation Models: the prompt asks the
    /// on-device model which bookmarks fit. Never persisted.
    @Published private(set) var askArmed = false
    /// Short note shown in the search field (FM unavailable / failed).
    @Published private(set) var askStatus: String?
    @Published private(set) var isRanking = false

    let store: BookmarkStore
    private var storeObserver: AnyCancellable?

    /// Opening and editing leave the face: the controller closes the HUD and
    /// hands the path to Finder or the browser.
    var openHandler: ((Bookmark, OpenMode?) -> Void)?
    var revealHandler: ((Bookmark) -> Void)?
    var browserHandler: ((Bookmark) -> Void)?

    private var pendingFilter: DispatchWorkItem?
    private let ask = AskSession()
    private static let maxAskCandidates = 40
    private static let askCandidateLength = 200

    init(store: BookmarkStore) {
        self.store = store

        // Pin, delete and edit happen from this face; keep the visible list in
        // step without waiting for the next keystroke.
        storeObserver = store.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }

        ask.onResult = { [weak self] prompt, ids in
            self?.applyRanked(prompt: prompt, ids: ids)
        }
        ask.onFailure = { [weak self] prompt, error in
            self?.applyAskFailure(prompt: prompt, error: error)
        }
        ask.onRankingChange = { [weak self] ranking in
            self?.isRanking = ranking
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
        askArmed = false
        askStatus = nil
        isRanking = false
        ask.cancel()
        query = ""
        pendingFilter?.cancel()
        pendingFilter = nil
        refresh()
    }

    func dismissEditor() {
        editor = nil
        refresh()
    }

    func presentEditor(
        existing: Bookmark?,
        initialPath: String,
        closeAfterSave: Bool = false,
        forcePinned: Bool = false,
        focusDescription: Bool = false
    ) {
        // An Add flow for a path that is already in the unified list (usually
        // an unpinned auto-captured copied path) edits and pins that entry
        // instead of failing with "already exists".
        var resolved = existing
        if resolved == nil, forcePinned, let normalized = Bookmark.normalizedPath(initialPath) {
            resolved = store.bookmarks.first { $0.path == normalized }
        }
        AppDelegate.log("editor requested; path=\(initialPath)")
        editor = EditorRequest(
            bookmark: resolved,
            initialPath: initialPath,
            closeAfterSave: closeAfterSave,
            forcePinned: forcePinned,
            focusDescription: focusDescription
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
        pendingFilter?.cancel()
        pendingFilter = nil

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            ask.cancel()
            if askArmed, case .unavailable(let reason) = SemanticRanker.availability {
                askStatus = String(format: L("FM unavailable — filtering (%@)"), reason)
            } else {
                askStatus = nil
            }
            results = BookmarkRanker.arrange(store.bookmarks, query: "", sort: sort)
            settleSelection()
            return
        }

        if askArmed {
            runAsk(immediate: true)
            return
        }

        ask.cancel()
        askStatus = nil
        results = BookmarkRanker.arrange(store.bookmarks, query: trimmed, sort: sort)
        settleSelection()
    }

    private func settleSelection() {
        if let selectedID, results.contains(where: { $0.id == selectedID }) {
            return
        }
        selectedID = results.first?.id
    }

    // MARK: Ask (Foundation Models)

    /// ⌘F: arm or disarm model ranking in the search box.
    func toggleAsk() {
        if askArmed {
            disarmAsk()
        } else {
            armAsk()
        }
    }

    func armAsk() {
        guard !askArmed else { return }
        askArmed = true
        if case .unavailable(let reason) = SemanticRanker.availability {
            askStatus = String(format: L("FM unavailable — filtering (%@)"), reason)
        } else {
            askStatus = nil
        }
        refresh()
    }

    func disarmAsk() {
        guard askArmed else { return }
        askArmed = false
        askStatus = nil
        isRanking = false
        ask.cancel()
        refresh()
    }

    private func runAsk(immediate: Bool) {
        pendingFilter?.cancel()
        pendingFilter = nil

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard askArmed, !trimmed.isEmpty else {
            refresh()
            return
        }

        if case .unavailable(let reason) = SemanticRanker.availability {
            ask.cancel()
            askStatus = String(format: L("FM unavailable — filtering (%@)"), reason)
            results = BookmarkRanker.arrange(store.bookmarks, query: trimmed, sort: sort)
            settleSelection()
            return
        }

        askStatus = nil
        ask.submit(prompt: trimmed, immediate: immediate) { [weak self] prompt in
            guard let self else { return [] }
            return try await self.rankIDs(for: prompt)
        }
    }

    private func bookmarkText(_ bookmark: Bookmark) -> String {
        [bookmark.title, bookmark.description, bookmark.path]
            .filter { !$0.isEmpty }
            .joined(separator: " — ")
    }

    /// Literal matches over title, description and path (plus keywords expanded
    /// by the model when nothing matched literally) are always shown; the model
    /// ranks them and pinned/recent bookmarks fill the context.
    private func rankIDs(for prompt: String) async throws -> [String] {
        let bookmarks = store.bookmarks
        guard !bookmarks.isEmpty else { return [] }

        let tokens = AskQuery.tokens(prompt)
        var matched = bookmarks.filter { AskQuery.matches(bookmarkText($0), tokens: tokens) }

        var keywords: [String] = []
        if matched.isEmpty {
            keywords = try await SemanticRanker.shared.expand(prompt: prompt)
            if !keywords.isEmpty {
                matched = bookmarks.filter { AskQuery.matches(bookmarkText($0), tokens: keywords) }
            }
        }

        let pinned = bookmarks.filter(\.pinned)
        let rest = bookmarks.filter { !$0.pinned }
        var seen = Set<String>()
        var ordered: [Bookmark] = []
        for bookmark in matched + pinned + rest where seen.insert(bookmark.id).inserted {
            ordered.append(bookmark)
            if ordered.count >= Self.maxAskCandidates { break }
        }

        let highlight = keywords + tokens
        let candidates = ordered.map { bookmark in
            (
                bookmark.id,
                AskQuery.snippet(
                    of: bookmarkText(bookmark),
                    limit: Self.askCandidateLength,
                    keywords: highlight
                )
            )
        }
        guard !candidates.isEmpty else { return [] }

        let indices = try await SemanticRanker.shared.rank(
            prompt: prompt,
            candidates: candidates.map(\.1),
            keywords: keywords
        )
        var result = indices.compactMap { index in
            candidates.indices.contains(index) ? candidates[index].0 : nil
        }
        for bookmark in matched where !result.contains(bookmark.id) {
            result.append(bookmark.id)
        }
        return result
    }

    private func applyRanked(prompt: String, ids: [String]) {
        // A result for an older prompt must not flash over the newer one the
        // user is still typing.
        guard prompt == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        let byID = Dictionary(
            store.bookmarks.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        results = ids.compactMap { byID[$0] }
        askStatus = nil
        settleSelection()
    }

    private func applyAskFailure(prompt: String, error: Error) {
        guard prompt == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        askStatus = String(format: L("FM failed — filtering (%@)"), error.localizedDescription)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            results = BookmarkRanker.arrange(store.bookmarks, query: "", sort: sort)
        } else {
            results = BookmarkRanker.arrange(store.bookmarks, query: trimmed, sort: sort)
        }
        settleSelection()
    }

    private func queryDidChange() {
        pendingFilter?.cancel()
        pendingFilter = nil

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || !askArmed {
            refresh()
            return
        }

        runAsk(immediate: false)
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
        guard let selectedResult else {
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

    func revealInFinder(_ bookmark: Bookmark) {
        revealHandler?(bookmark)
    }

    func openInBrowser(_ bookmark: Bookmark) {
        browserHandler?(bookmark)
    }

    func togglePin(_ bookmark: Bookmark) {
        store.setPinned(!bookmark.pinned, path: bookmark.path)
    }

    func togglePinSelected() {
        guard let bookmark = selectedResult else {
            NSSound.beep()
            return
        }
        store.setPinned(!bookmark.pinned, path: bookmark.path)
    }

    func copySelected() {
        guard let bookmark = selectedResult else {
            NSSound.beep()
            return
        }
        ClipboardWriter.write(bookmark.path)
        copiedGeneration += 1
    }

    /// ⌘⌫: delete the selected saved path immediately (explicit delete, so a
    /// pinned entry is removed too).
    func deleteSelected() {
        guard let bookmark = selectedResult else {
            NSSound.beep()
            return
        }
        try? store.remove(paths: [bookmark.id])
    }

    /// `Add from Finder` / ⌘S: creates a pin, editing an already-captured
    /// unpinned path in place instead of failing as a duplicate.
    func addFromFinder() {
        presentEditor(
            existing: nil,
            initialPath: suggestedPath,
            forcePinned: true
        )
    }

    /// Opens the editor on the selected row (⌘D) with its description focused.
    func editSelected() {
        guard let bookmark = selectedResult else {
            NSSound.beep()
            return
        }
        presentEditor(
            existing: bookmark,
            initialPath: bookmark.path,
            focusDescription: true
        )
    }
}
