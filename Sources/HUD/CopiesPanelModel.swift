import AppKit
import Combine
import Foundation

/// State for the Copy History face: the same filter/selection/scroll behaviour
/// as the path history, over copied text instead of copied paths.
@MainActor
final class CopiesPanelModel: ObservableObject {
    @Published var query = "" {
        didSet { queryDidChange() }
    }

    @Published private(set) var entries: [CopyRow] = []
    @Published private(set) var selectedID: String?

    struct ScrollRequest: Equatable {
        let id: String
        let generation: Int
    }

    @Published private(set) var scrollRequest: ScrollRequest?
    private var scrollGeneration = 0

    /// Bumped when Copy was used; the view shows its confirmation toast.
    @Published private(set) var copiedGeneration = 0

    let store: CopyHistoryStore
    private var observer: AnyCancellable?

    var bookmarkHandler: ((String) -> Void)?

    /// One filter pass per burst of typing instead of one per keystroke. The
    /// delay is below the threshold where the list feels like it lags behind.
    private var pendingFilter: DispatchWorkItem?
    private static let filterDelay: TimeInterval = 0.1

    /// Background fold, a slice at a time — see `warmSearchText()`.
    private var warmIndex = 0
    private var warmScheduled = false

    init(store: CopyHistoryStore) {
        self.store = store

        observer = store.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // A new copy changes the data, so any debounced filter is stale.
                self.refresh()
                self.warmSearchText()
            }
        }
    }

    var selected: CopyRow? {
        guard let selectedID else { return nil }
        return entries.first { $0.id == selectedID }
    }

    var isFiltering: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func reset() {
        store.load()
        query = ""
        warmIndex = 0
        warmScheduled = false
        pendingFilter?.cancel()
        pendingFilter = nil
        refresh()
        warmSearchText()
    }

    func refresh() {
        pendingFilter?.cancel()
        pendingFilter = nil

        let needle = CopyRow.foldToBytes(query.trimmingCharacters(in: .whitespacesAndNewlines))
        if needle.isEmpty {
            entries = store.rows
        } else {
            entries = store.rows.filter { $0.searchBytes.range(of: needle) != nil }
        }

        if let selectedID, entries.contains(where: { $0.id == selectedID }) {
            return
        }
        selectedID = entries.first?.id
    }

    /// A keystroke only schedules the work; clearing the field is immediate.
    private func queryDidChange() {
        pendingFilter?.cancel()
        pendingFilter = nil

        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            refresh()
            return
        }

        let work = DispatchWorkItem { [weak self] in
            self?.refresh()
        }
        pendingFilter = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.filterDelay, execute: work)
    }

    /// Folds the search text of every row, a slice at a time, so the first
    /// keystroke in the filter field does not have to fold the whole history in
    /// one go.
    private func warmSearchText() {
        guard !warmScheduled else { return }
        warmScheduled = true

        let rows = store.rows
        if warmIndex > rows.count { warmIndex = 0 }
        pumpWarmup()
    }

    private func pumpWarmup() {
        let rows = store.rows
        var budget = 64_000

        while warmIndex < rows.count, budget > 0 {
            let row = rows[warmIndex]
            if !row.isSearchTextReady {
                _ = row.searchBytes
                budget -= row.characterCount
            }
            warmIndex += 1
        }

        guard warmIndex < rows.count else {
            warmScheduled = false
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self] in
            self?.pumpWarmup()
        }
    }

    /// Runs a filter that is still waiting on the debounce. Anything that acts
    /// on the selection calls this first.
    func flushPendingFilter() {
        guard pendingFilter != nil else { return }
        refresh()
    }

    func moveSelection(_ delta: Int) {
        flushPendingFilter()
        guard !entries.isEmpty else { return }
        let current = entries.firstIndex { $0.id == selectedID } ?? 0
        let next = min(max(current + delta, 0), entries.count - 1)
        selectedID = entries[next].id
        requestScroll(to: selectedID)
    }

    func select(_ entry: CopyRow) {
        selectedID = entry.id
    }

    func commit() {
        copySelected()
    }

    func copySelected() {
        flushPendingFilter()
        guard let selected else {
            NSSound.beep()
            return
        }
        ClipboardWriter.write(selected.text)
        copiedGeneration += 1
    }

    func requestBookmark() {
        flushPendingFilter()
        guard let selected else {
            NSSound.beep()
            return
        }
        bookmarkHandler?(selected.text)
    }

    private func requestScroll(to id: String?) {
        guard let id else { return }
        scrollGeneration += 1
        scrollRequest = ScrollRequest(id: id, generation: scrollGeneration)
    }

    func remove(_ entry: CopyRow) {
        store.remove(texts: [entry.text])
        refresh()
    }

    func clearAll() {
        store.clear()
        refresh()
    }
}
