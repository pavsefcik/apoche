import AppKit
import Combine
import Foundation

/// State for the Path History face: copied paths with filter, selection and
/// scroll behaviour shared with the other list faces.
@MainActor
final class PathsPanelModel: ObservableObject {
    @Published var query = "" {
        didSet { refresh() }
    }

    @Published private(set) var entries: [HistoryEntry] = []
    @Published private(set) var selectedID: String?

    struct ScrollRequest: Equatable {
        let id: String
        let generation: Int
    }

    @Published private(set) var scrollRequest: ScrollRequest?
    private var scrollGeneration = 0

    /// Bumped when Copy was used; the view shows its confirmation toast.
    @Published private(set) var copiedGeneration = 0

    let store: HistoryStore
    private var observer: AnyCancellable?

    var openHandler: ((HistoryEntry, OpenMode?) -> Void)?
    var bookmarkHandler: ((HistoryEntry) -> Void)?

    init(store: HistoryStore) {
        self.store = store

        observer = store.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    var selected: HistoryEntry? {
        guard let selectedID else { return nil }
        return entries.first { $0.id == selectedID }
    }

    var isFiltering: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func reset() {
        store.load()
        query = ""
        refresh()
    }

    func refresh() {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty {
            entries = store.entries
        } else {
            entries = store.entries.filter {
                $0.path.range(
                    of: needle,
                    options: [.caseInsensitive, .diacriticInsensitive]
                ) != nil
            }
        }

        if let selectedID, entries.contains(where: { $0.id == selectedID }) {
            return
        }
        selectedID = entries.first?.id
    }

    func moveSelection(_ delta: Int) {
        guard !entries.isEmpty else { return }
        let current = entries.firstIndex { $0.id == selectedID } ?? 0
        let next = min(max(current + delta, 0), entries.count - 1)
        selectedID = entries[next].id
        requestScroll(to: selectedID)
    }

    func select(_ entry: HistoryEntry) {
        selectedID = entry.id
    }

    func commit(openMode: OpenMode? = nil) {
        guard let selected else {
            NSSound.beep()
            return
        }
        openHandler?(selected, openMode)
    }

    func requestBookmark() {
        guard let selected else {
            NSSound.beep()
            return
        }
        bookmarkHandler?(selected)
    }

    func copySelected() {
        guard let selected else {
            NSSound.beep()
            return
        }
        ClipboardWriter.write(selected.path)
        copiedGeneration += 1
    }

    private func requestScroll(to id: String?) {
        guard let id else { return }
        scrollGeneration += 1
        scrollRequest = ScrollRequest(id: id, generation: scrollGeneration)
    }

    func remove(_ entry: HistoryEntry) {
        store.remove(paths: [entry.path])
        refresh()
    }

    func clearAll() {
        store.clear()
        refresh()
    }
}
