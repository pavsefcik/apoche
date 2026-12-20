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

    @Published var sort: BookmarkSort = .recentlyAdded {
        didSet { refresh() }
    }

    @Published private(set) var entries: [CopyRow] = []
    @Published private(set) var selectedID: String?

    struct ScrollRequest: Equatable {
        let id: String
        let generation: Int
    }

    @Published private(set) var scrollRequest: ScrollRequest?
    private var scrollGeneration = 0

    /// ⌘F arms the search box for Foundation Models: the prompt is not matched
    /// as bytes, it asks the on-device model which entries fit. Never persisted.
    @Published private(set) var askArmed = false
    /// Short note shown in the search field (FM unavailable / failed).
    @Published private(set) var askStatus: String?
    @Published private(set) var isRanking = false

    /// Inline editor (text + description) for the selected copy, mirroring the
    /// bookmark editor. Replaces the list while it is up.
    struct EditorRequest: Identifiable {
        let id = UUID()
        let originalText: String
        let initialText: String
        let initialDescription: String
    }

    @Published var editor: EditorRequest?

    /// Bumped when Copy was used; the view shows its confirmation toast.
    @Published private(set) var copiedGeneration = 0

    let store: CopyHistoryStore
    private var observer: AnyCancellable?

    var bookmarkHandler: ((String) -> Void)?
    var openHandler: ((String, OpenMode?) -> Void)?
    var revealHandler: ((String) -> Void)?
    var browserHandler: ((String) -> Void)?

    /// Path behind the selected copy when it is a path/URL (for Open / Show in
    /// Finder / Open in Browser / Add as Bookmark).
    var selectedPath: String? {
        guard let selected else { return nil }
        return BookmarkCoordinator.shared.preferredNewBookmarkPath(forCopiedText: selected.text)
    }

    func openSelectedPath() {
        guard let path = selectedPath else {
            NSSound.beep()
            return
        }
        openHandler?(path, nil)
    }

    func revealSelectedInFinder() {
        guard let path = selectedPath else {
            NSSound.beep()
            return
        }
        revealHandler?(path)
    }

    func openSelectedInBrowser() {
        guard let path = selectedPath else {
            NSSound.beep()
            return
        }
        browserHandler?(path)
    }

    /// While the copy editor is up, the pin button toggles the stored entry.
    var editorPinned: Bool {
        guard let editor else { return false }
        return store.rows.first { $0.text == editor.originalText }?.pinned ?? false
    }

    func togglePinForEditor() {
        guard let editor,
              let row = store.rows.first(where: { $0.text == editor.originalText }) else { return }
        store.setPinned(text: row.text, pinned: !row.pinned)
    }

    /// Whether the selected copy is a path (or a list of paths) that can be
    /// saved as a pinned bookmark.
    var canBookmarkSelected: Bool {
        guard let selected else { return false }
        return BookmarkCoordinator.shared.preferredNewBookmarkPath(forCopiedText: selected.text) != nil
    }

    /// One filter pass per burst of typing instead of one per keystroke. The
    /// delay is below the threshold where the list feels like it lags behind.
    private var pendingFilter: DispatchWorkItem?
    private static let filterDelay: TimeInterval = 0.1

    /// Single-flight ask driver: debounces typing, coalesces intermediate
    /// prompts, and never lets two model requests overlap.
    private let ask = AskSession()
    /// The model is sent at most this many candidates, each clipped to
    /// `askCandidateLength`, so the request fits the model's context window.
    private static let maxAskCandidates = 40
    private static let askCandidateLength = 220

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

    var selected: CopyRow? {
        guard let selectedID else { return nil }
        return entries.first { $0.id == selectedID }
    }

    var isFiltering: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isEditing: Bool { editor != nil }

    var selectedDescription: String { selected?.note ?? "" }

    func reset() {
        store.load()
        askArmed = false
        askStatus = nil
        isRanking = false
        ask.cancel()
        editor = nil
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

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            ask.cancel()
            if askArmed, case .unavailable(let reason) = SemanticRanker.availability {
                askStatus = String(format: L("FM unavailable — filtering (%@)"), reason)
            } else {
                askStatus = nil
            }
            entries = arranged(store.rows, query: "")
            settleSelection()
            return
        }

        if askArmed {
            runAsk(immediate: true)
            return
        }

        ask.cancel()
        askStatus = nil
        entries = arranged(substringMatches(trimmed), query: trimmed)
        settleSelection()
    }

    private func substringMatches(_ trimmed: String) -> [CopyRow] {
        // Every word of the query must appear somewhere in the row, in any
        // order (single-word queries behave exactly like a substring filter).
        let words = trimmed
            .split(whereSeparator: \.isWhitespace)
            .map { CopyRow.foldToBytes(String($0)) }
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return store.rows }
        return store.rows.filter { row in
            let data = row.searchBytes
            return words.allSatisfy { data.range(of: $0) != nil }
        }
    }

    /// Applies the sort control to the filtered copies. Ask-mode results keep
    /// the model's relevance order instead.
    /// Pinned copies get a boost that decays with idle time (half-life 14
    /// days since they were last pinned or used). Pinning or copying one puts
    /// it on top; left unused, the boost fades and it sinks back with the
    /// rest of the list instead of occupying the top forever.
    private static func pinnedBoost(_ row: CopyRow, now: Date) -> Double {
        guard row.pinned else { return 0 }
        let last = row.entry.lastUsedAt ?? row.entry.date
        let idleDays = max(0, now.timeIntervalSince(last)) / 86_400
        return pow(0.5, idleDays / 14)
    }

    private func arranged(_ rows: [CopyRow], query: String) -> [CopyRow] {
        let indexed = Array(rows.enumerated())
        let now = Date()
        switch sort {
        case .recentlyAdded:
            // Pinned recent use floats up by up to 14 days of effective date;
            // unused pins decay back to their real age.
            func effectiveDate(_ row: CopyRow) -> TimeInterval {
                row.date.timeIntervalSinceReferenceDate
                    + Self.pinnedBoost(row, now: now) * 14 * 86_400
            }
            return indexed.sorted { lhs, rhs in
                let left = effectiveDate(lhs.element)
                let right = effectiveDate(rhs.element)
                if left != right { return left > right }
                return lhs.offset < rhs.offset
            }.map(\.element)
        case .name:
            return indexed.sorted { lhs, rhs in
                let order = lhs.element.preview.title.localizedStandardCompare(rhs.element.preview.title)
                if order != .orderedSame { return order == .orderedAscending }
                if lhs.element.date != rhs.element.date { return lhs.element.date > rhs.element.date }
                return lhs.offset < rhs.offset
            }.map(\.element)
        case .relevance:
            let folded = AskQuery.fold(query).trimmingCharacters(in: .whitespacesAndNewlines)
            let words = folded.split(whereSeparator: \.isWhitespace).map(String.init)
            func fieldScore(_ word: String, in field: String) -> Double {
                guard !field.isEmpty else { return 0 }
                if field == word { return 1.0 }
                if field.hasPrefix(word) { return 0.92 }
                if field.contains(word) {
                    let boundary = field
                        .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                        .contains { $0.hasPrefix(word) }
                    return boundary ? 0.85 : 0.7
                }
                return 0
            }
            func baseScore(_ row: CopyRow) -> Double {
                guard !words.isEmpty else { return 0 }
                let title = AskQuery.fold(row.preview.title)
                let note = AskQuery.fold(row.note)
                let body = AskQuery.fold(row.askText)
                let fields: [(String, Double)] = [(title, 1.0), (note, 0.8), (body, 0.55)]
                var total = 0.0
                for word in words {
                    let best = fields.map { fieldScore(word, in: $0.0) * $0.1 }.max() ?? 0
                    total += best
                }
                var value = total / Double(words.count)
                if words.count > 1 {
                    if title.contains(folded) { value += 0.15 }
                    else if note.contains(folded) { value += 0.08 }
                    else if body.contains(folded) { value += 0.06 }
                }
                return value
            }
            let scored = indexed.map { item -> (Int, CopyRow, Double) in
                let base = baseScore(item.element)
                let boost = Self.pinnedBoost(item.element, now: now) * 0.30
                return (item.offset, item.element, base + boost)
            }
            return scored.sorted { lhs, rhs in
                if lhs.2 != rhs.2 { return lhs.2 > rhs.2 }
                if lhs.1.date != rhs.1.date { return lhs.1.date > rhs.1.date }
                return lhs.0 < rhs.0
            }.map(\.1)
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

    /// Builds the candidate list and asks the model to rank it.
    ///
    /// Recall is deterministic and independent of the model:
    /// - literal matches for the prompt's words (over the full text, any age)
    ///   are always candidates and are always merged into the result;
    /// - when there are no literal matches at all (query in another language),
    ///   the model first expands the query into English keywords, and those
    ///   keywords are matched literally over the whole collection;
    /// - pinned entries and the newest unpinned ones fill the rest of the
    ///   context budget.
    ///
    /// Each candidate is a snippet with the matching window kept in it, so a
    /// mention late in a long copy is not clipped away.
    private func rankIDs(for prompt: String) async throws -> [String] {
        let rows = store.rows
        guard !rows.isEmpty else { return [] }

        let tokens = AskQuery.tokens(prompt)
        var matched = rows.filter { AskQuery.matchesBytes($0.searchBytes, tokens: tokens) }

        var keywords: [String] = []
        if matched.isEmpty {
            keywords = try await SemanticRanker.shared.expand(prompt: prompt)
            if !keywords.isEmpty {
                matched = rows.filter { AskQuery.matchesBytes($0.searchBytes, tokens: keywords) }
            }
        }

        let pinned = rows.filter { $0.entry.pinned }
        let rest = rows.filter { !$0.entry.pinned }
        var seen = Set<String>()
        var ordered: [CopyRow] = []
        for row in matched + pinned + rest where seen.insert(row.id).inserted {
            ordered.append(row)
            if ordered.count >= Self.maxAskCandidates { break }
        }

        let highlight = keywords + tokens
        let candidates = ordered.map { row in
            (row.id, AskQuery.snippet(of: row.askText, limit: Self.askCandidateLength, keywords: highlight))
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
        // A literal (or translated-keyword) match must never be hidden by the
        // model: anything it did not return follows the ranked rows.
        for row in matched where !result.contains(row.id) {
            result.append(row.id)
        }
        return result
    }

    private func applyRanked(prompt: String, ids: [String]) {
        // A result for an older prompt must not flash over the newer one the
        // user is still typing.
        guard prompt == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        let byID = Dictionary(
            store.rows.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        entries = ids.compactMap { byID[$0] }
        askStatus = nil
        settleSelection()
    }

    private func applyAskFailure(prompt: String, error: Error) {
        guard prompt == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        // Any model failure falls back to the plain byte filter: the search box
        // must never stop showing entries.
        askStatus = String(format: L("FM failed — filtering (%@)"), error.localizedDescription)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            entries = arranged(store.rows, query: "")
        } else {
            entries = arranged(substringMatches(trimmed), query: trimmed)
        }
        settleSelection()
    }

    /// A keystroke only schedules the work; clearing the field is immediate.
    private func queryDidChange() {
        pendingFilter?.cancel()
        pendingFilter = nil

        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            refresh()
            return
        }

        if askArmed {
            // AskSession owns the longer typing debounce and the single-flight
            // coalescing; the byte filter keeps its short one below.
            runAsk(immediate: false)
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
        store.markUsed(text: selected.text)
        copiedGeneration += 1
    }

    func requestBookmark() {
        flushPendingFilter()
        guard let selected, canBookmarkSelected else {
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

    /// ⌘D / Add description: opens the copy editor for the selected entry,
    /// where both the copied text and its description can be changed.
    func beginDescriptionEdit() {
        flushPendingFilter()
        guard let selected else {
            NSSound.beep()
            return
        }
        editor = EditorRequest(
            originalText: selected.text,
            initialText: selected.text,
            initialDescription: selected.note
        )
    }

    func dismissEditor() {
        editor = nil
    }

    /// Returns an error message, or nil after saving and selecting the edited
    /// copy (its identity is its text, so the id follows the edit).
    @discardableResult
    func saveEditor(text: String, description: String) -> String? {
        guard let request = editor else { return nil }
        do {
            try store.updateEntry(
                oldText: request.originalText,
                newText: text,
                description: description
            )
            editor = nil
            selectedID = text
            refresh()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func togglePinSelected() {
        flushPendingFilter()
        guard let selected else {
            NSSound.beep()
            return
        }
        store.setPinned(text: selected.text, pinned: !selected.pinned)
    }

    func togglePin(_ entry: CopyRow) {
        store.setPinned(text: entry.text, pinned: !entry.pinned)
    }

    /// ⌘⌫: delete the selected copy immediately (explicit delete, pinned or not).
    func deleteSelected() {
        flushPendingFilter()
        guard let selected else {
            NSSound.beep()
            return
        }
        store.remove(texts: [selected.text])
        refresh()
    }

}
