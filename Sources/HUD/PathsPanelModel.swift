import AppKit
import Combine
import Foundation

/// State for the Path History face: copied paths with filter, selection and
/// scroll behaviour shared with the other list faces.
@MainActor
final class PathsPanelModel: ObservableObject {
    @Published var query = "" {
        didSet { queryDidChange() }
    }

    @Published private(set) var entries: [HistoryEntry] = []
    @Published private(set) var selectedID: String?

    struct ScrollRequest: Equatable {
        let id: String
        let generation: Int
    }

    @Published private(set) var scrollRequest: ScrollRequest?
    private var scrollGeneration = 0

    /// ⌘F arms the search box for Foundation Models: the prompt asks the
    /// on-device model which saved paths fit. Never persisted.
    @Published private(set) var askArmed = false
    /// Short note shown in the search field (FM unavailable / failed).
    @Published private(set) var askStatus: String?
    @Published private(set) var isRanking = false

    /// Bumped when Copy was used; the view shows its confirmation toast.
    @Published private(set) var copiedGeneration = 0

    let store: HistoryStore
    private var observer: AnyCancellable?

    var openHandler: ((HistoryEntry, OpenMode?) -> Void)?
    var bookmarkHandler: ((HistoryEntry) -> Void)?

    private var pendingFilter: DispatchWorkItem?
    private static let filterDelay: TimeInterval = 0.1
    private let ask = AskSession()
    private static let maxAskCandidates = 40
    private static let askCandidateLength = 200

    init(store: HistoryStore) {
        self.store = store

        observer = store.objectWillChange.sink { [weak self] _ in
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

    var selected: HistoryEntry? {
        guard let selectedID else { return nil }
        return entries.first { $0.id == selectedID }
    }

    var isFiltering: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether Clear All would remove anything (pinned entries survive it).
    var hasUnpinned: Bool {
        store.entries.contains { !$0.pinned }
    }

    func reset() {
        store.load()
        askArmed = false
        askStatus = nil
        isRanking = false
        ask.cancel()
        query = ""
        pendingFilter?.cancel()
        pendingFilter = nil
        refresh()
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
            entries = store.entries
            settleSelection()
            return
        }

        if askArmed {
            runAsk(immediate: true)
            return
        }

        ask.cancel()
        askStatus = nil
        entries = substringMatches(trimmed)
        settleSelection()
    }

    private func substringMatches(_ trimmed: String) -> [HistoryEntry] {
        store.entries.filter {
            $0.path.range(
                of: trimmed,
                options: [.caseInsensitive, .diacriticInsensitive]
            ) != nil
        }
    }

    private func settleSelection() {
        if let selectedID, entries.contains(where: { $0.id == selectedID }) {
            return
        }
        selectedID = entries.first?.id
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
            entries = substringMatches(trimmed)
            settleSelection()
            return
        }

        askStatus = nil
        ask.submit(prompt: trimmed, immediate: immediate) { [weak self] prompt in
            guard let self else { return [] }
            return try await self.rankIDs(for: prompt)
        }
    }

    /// Same two-layer recall as Copy History: literal matches over the full
    /// path (and model-expanded English keywords when the prompt matched
    /// nothing) are always candidates and always merged into the result; the
    /// model ranks them, with pinned and recent paths filling the context.
    private func rankIDs(for prompt: String) async throws -> [String] {
        let entries = store.entries
        guard !entries.isEmpty else { return [] }

        let tokens = AskQuery.tokens(prompt)
        var matched = entries.filter { AskQuery.matches($0.path, tokens: tokens) }

        var keywords: [String] = []
        if matched.isEmpty {
            keywords = try await SemanticRanker.shared.expand(prompt: prompt)
            if !keywords.isEmpty {
                matched = entries.filter { AskQuery.matches($0.path, tokens: keywords) }
            }
        }

        let pinned = entries.filter(\.pinned)
        let rest = entries.filter { !$0.pinned }
        var seen = Set<String>()
        var ordered: [HistoryEntry] = []
        for entry in matched + pinned + rest where seen.insert(entry.id).inserted {
            ordered.append(entry)
            if ordered.count >= Self.maxAskCandidates { break }
        }

        let highlight = keywords + tokens
        let candidates = ordered.map { entry in
            (entry.id, AskQuery.snippet(of: entry.path, limit: Self.askCandidateLength, keywords: highlight))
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
        for entry in matched where !result.contains(entry.id) {
            result.append(entry.id)
        }
        return result
    }

    private func applyRanked(prompt: String, ids: [String]) {
        // A result for an older prompt must not flash over the newer one the
        // user is still typing.
        guard prompt == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        let byID = Dictionary(
            store.entries.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        entries = ids.compactMap { byID[$0] }
        askStatus = nil
        settleSelection()
    }

    private func applyAskFailure(prompt: String, error: Error) {
        guard prompt == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        askStatus = String(format: L("FM failed — filtering (%@)"), error.localizedDescription)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            entries = store.entries
        } else {
            entries = substringMatches(trimmed)
        }
        settleSelection()
    }

    private func queryDidChange() {
        pendingFilter?.cancel()
        pendingFilter = nil

        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            refresh()
            return
        }

        if askArmed {
            runAsk(immediate: false)
            return
        }

        let work = DispatchWorkItem { [weak self] in
            self?.refresh()
        }
        pendingFilter = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.filterDelay, execute: work)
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

    func select(_ entry: HistoryEntry) {
        selectedID = entry.id
    }

    func commit(openMode: OpenMode? = nil) {
        flushPendingFilter()
        guard let selected else {
            NSSound.beep()
            return
        }
        openHandler?(selected, openMode)
    }

    func requestBookmark() {
        flushPendingFilter()
        guard let selected else {
            NSSound.beep()
            return
        }
        bookmarkHandler?(selected)
    }

    func copySelected() {
        flushPendingFilter()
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

    func togglePinSelected() {
        flushPendingFilter()
        guard let selected else {
            NSSound.beep()
            return
        }
        store.setPinned(path: selected.path, pinned: !selected.pinned)
    }

    func togglePin(_ entry: HistoryEntry) {
        store.setPinned(path: entry.path, pinned: !entry.pinned)
    }

    /// Clears everything except pinned entries.
    func clearAll() {
        store.clear()
        refresh()
    }
}
