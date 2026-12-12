import AppKit
import Combine
import SwiftUI

/// State of the single HUD panel: the active face, the Archicad instances, the
/// three list faces and the keyboard routing that spans them.
@MainActor
final class HUDModel: ObservableObject {
    enum Mode: String, CaseIterable {
        case archicad, bookmarks, paths, copies

        var title: String {
            switch self {
            case .archicad: return "ArchiCAD"
            case .bookmarks: return "Bookmarks"
            case .paths: return "Path History"
            case .copies: return "Copy History"
            }
        }

        /// The bare-letter command. Safe because the panel is a list at rest and
        /// the search field only takes the keyboard after space.
        var letter: String {
            switch self {
            case .archicad: return "A"
            case .bookmarks: return "B"
            case .paths: return "P"
            case .copies: return "C"
            }
        }

        /// 1-based position, so the face also answers to ⌘1…⌘4 like a Settings tab.
        var number: Int {
            switch self {
            case .archicad: return 1
            case .bookmarks: return 2
            case .paths: return 3
            case .copies: return 4
            }
        }

        var keyLabel: String { letter }
    }

    nonisolated static let modeDefaultsKey = "apoche.hudMode"

    @Published private(set) var mode: Mode
    @Published var instances: [ACInstance] = []
    @Published var selection = 0
    @Published var trusted = true

    /// Bumped whenever the search field of the visible face should take focus.
    @Published private(set) var focusGeneration = 0

    /// Bumped when search mode ends. The face's field resigns on this, because
    /// `makeFirstResponder(contentView)` alone left SwiftUI's focus state true
    /// and the field took the keyboard back — which is why disarming used to
    /// need two backspaces.
    @Published private(set) var blurGeneration = 0

    let archicadInstalled: Bool
    let demoRows: Int?

    let bookmarks = BookmarksPanelModel(store: .shared)
    let paths = PathsPanelModel(store: .shared)
    let copies = CopiesPanelModel(store: .shared)

    var commitHandler: ((ACInstance) -> Void)?
    var modeHandler: ((Mode) -> Void)?

    private var editorObserver: AnyCancellable?

    /// Without Archicad on disk there is no face to show: the list can only
    /// ever be empty, so the face, its footer button, `A`, `⌘1` and the Tab
    /// cycle all leave it out. `--demo-rows` still fakes instances for layout
    /// QA, which is the one case where the face exists without Archicad.
    var archicadAvailable: Bool { archicadInstalled || demoRows != nil }

    init(demoRows: Int? = nil) {
        self.demoRows = demoRows
        let installed = Archicad.isInstalled()
        self.archicadInstalled = installed
        let available = installed || demoRows != nil
        // The HUD reopens on the face it was last on: that is no longer a
        // preference, so there is nothing to gate here.
        if let raw = UserDefaults.standard.string(forKey: Self.modeDefaultsKey),
           let stored = Mode(rawValue: raw) {
            mode = (stored == .archicad && !available) ? .bookmarks : stored
        } else {
            mode = available ? .archicad : .bookmarks
        }

        // The inline editor needs the tall list-face layout even when it is
        // opened from the compact Archicad face.
        editorObserver = bookmarks.$editor.sink { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.modeHandler?(self.mode)
            }
        }
    }

    var isEditorOpen: Bool { bookmarks.editor != nil }

    // MARK: Dimensions

    /// One width for every face, and it never changes: 640 pt. The footer is
    /// laid out to fit this width, so no face can ask for more, and the panel
    /// never grows with its content or re-centres because of it.
    static let width: CGFloat = 640
    var panelWidth: CGFloat { Self.width }

    var archicadRows: Int { max(instances.count, 1) }

    /// Header 43 + hairline 1 + content + the footer's three rows. Archicad
    /// content is 8 + 56·n + 8 with its 1 pt separator folded into the top
    /// padding.
    var contentHeight: CGFloat {
        guard !isEditorOpen, mode == .archicad else { return 480 }
        return 15 + 56 * CGFloat(archicadRows)
    }

    var panelHeight: CGFloat { 43 + 1 + contentHeight + HUDFooter.height }

    // MARK: Mode

    func selectMode(_ newMode: Mode, persist: Bool = true, force: Bool = false) {
        guard newMode != mode else { return }
        guard force || newMode != .archicad || archicadAvailable else { return }
        bookmarks.editor = nil
        bookmarks.endDeleteMode()
        mode = newMode
        if persist {
            UserDefaults.standard.set(newMode.rawValue, forKey: Self.modeDefaultsKey)
        }
        reload()
        // The controller puts the panel back into command mode; focusing the
        // search field here would re-arm typing on every face switch.
        modeHandler?(newMode)
    }

    // MARK: Rows

    func reload() {
        trusted = AXIsProcessTrusted()
        switch mode {
        case .archicad:
            instances = demoRows.map(HUDModel.demoInstances) ?? Archicad.instances()
            if let active = instances.firstIndex(where: { $0.isActive }) {
                selection = active
            } else {
                selection = min(selection, max(instances.count - 1, 0))
            }
        case .bookmarks:
            bookmarks.reset()
        case .paths:
            paths.reset()
        case .copies:
            copies.reset()
        }
    }

    func moveSelection(_ delta: Int) {
        guard mode != .archicad else {
            guard !instances.isEmpty else { return }
            selection = (selection + delta + instances.count) % instances.count
            return
        }
        switch mode {
        case .bookmarks: bookmarks.moveSelection(delta)
        case .paths: paths.moveSelection(delta)
        case .copies: copies.moveSelection(delta)
        case .archicad: break
        }
    }

    func selectFirst() {
        switch mode {
        case .archicad:
            select(0)
        case .bookmarks:
            if let first = bookmarks.results.first { bookmarks.select(first) }
        case .paths:
            if let first = paths.entries.first { paths.select(first) }
        case .copies:
            if let first = copies.entries.first { copies.select(first) }
        }
    }

    func selectLast() {
        switch mode {
        case .archicad:
            select(max(instances.count - 1, 0))
        case .bookmarks:
            if let last = bookmarks.results.last { bookmarks.select(last) }
        case .paths:
            if let last = paths.entries.last { paths.select(last) }
        case .copies:
            if let last = copies.entries.last { copies.select(last) }
        }
    }

    func select(_ index: Int) {
        guard mode == .archicad, instances.indices.contains(index) else { return }
        selection = index
    }

    /// Return / click on the selected row. `openMode` overrides the stored
    /// New window / New tab preference for this one open (⌥↩, context menu).
    func commitSelection(openMode: OpenMode? = nil) {
        switch mode {
        case .archicad:
            guard instances.indices.contains(selection) else {
                NSSound.beep()
                return
            }
            commitHandler?(instances[selection])
        case .bookmarks:
            bookmarks.commit(openMode: openMode)
        case .paths:
            paths.commit(openMode: openMode)
        case .copies:
            copies.copySelected()
        }
    }

    /// ⌘C in the panel: copy the selected row's path without leaving the HUD.
    /// The Archicad and Bookmarks faces have nothing to copy, so they beep like
    /// any other list would when nothing is selected.
    func copySelection() {
        switch mode {
        case .archicad:
            NSSound.beep()
        case .bookmarks:
            guard let bookmark = bookmarks.selectedResult ?? bookmarks.results.first else {
                NSSound.beep()
                return
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(bookmark.path, forType: .string)
        case .paths:
            paths.copySelected()
        case .copies:
            copies.copySelected()
        }
    }

    /// 1–9 in command mode: pick that row and open it, as ArchiHUD did.
    func selectAndCommit(_ index: Int) {
        switch mode {
        case .archicad:
            guard instances.indices.contains(index) else { return }
            select(index)
            commitSelection()
        case .bookmarks:
            guard bookmarks.results.indices.contains(index) else { return }
            bookmarks.select(bookmarks.results[index])
            commitSelection()
        case .paths:
            guard entriesForSelection.indices.contains(index) else { return }
            paths.select(entriesForSelection[index])
            commitSelection()
        case .copies:
            guard copies.entries.indices.contains(index) else { return }
            copies.select(copies.entries[index])
            commitSelection()
        }
    }

    private var entriesForSelection: [HistoryEntry] { paths.entries }

    func refreshMemory() {
        guard mode == .archicad, demoRows == nil, !instances.isEmpty else { return }
        let totals = ProcessMemory.totals(forRoots: instances.map(\.pid))
        var updated = instances
        var changed = false
        for index in updated.indices {
            if let value = totals[updated[index].pid], updated[index].memoryBytes != value {
                updated[index].memoryBytes = value
                changed = true
            }
        }
        if changed { instances = updated }
    }

    // MARK: Search / delete state

    /// The Archicad face is an instance list, not a filterable list.
    var canSearch: Bool { mode != .archicad }

    var hasSearchText: Bool { !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// What the visible face's filter holds, for the self-test and the leader.
    var searchText: String {
        switch mode {
        case .archicad: return ""
        case .bookmarks: return bookmarks.query
        case .paths: return paths.query
        case .copies: return copies.query
        }
    }

    var isEditingBookmark: Bool { bookmarks.editor != nil }

    var isDeleteMode: Bool { bookmarks.deleteMode }

    /// QA hook (`--query`): sets the current face's filter text without typing.
    func applySearchQuery(_ text: String) {
        switch mode {
        case .archicad: break
        case .bookmarks: bookmarks.query = text
        case .paths: paths.query = text
        case .copies: copies.query = text
        }
        requestFocus()
    }

    func clearSearch() {
        switch mode {
        case .archicad: break
        case .bookmarks: bookmarks.query = ""
        case .paths: paths.query = ""
        case .copies: copies.query = ""
        }
        requestFocus()
    }

    func endDeleteMode() {
        bookmarks.endDeleteMode()
        requestFocus()
    }

    // MARK: Focus

    func requestFocus() {
        focusGeneration += 1
    }

    /// Leaves search mode; the filter text stays (esc is what clears it).
    func endSearchMode() {
        blurGeneration += 1
    }

    // MARK: Editor / S

    func showBookmarkEditor(initialPath: String, closeAfterSave: Bool = false) {
        bookmarks.presentEditor(
            existing: nil,
            initialPath: initialPath,
            closeAfterSave: closeAfterSave
        )
        requestFocus()
    }

    func showEditor(_ bookmark: Bookmark?) {
        if mode != .bookmarks {
            selectMode(.bookmarks, force: true)
        }
        bookmarks.presentEditor(
            existing: bookmark,
            initialPath: bookmark?.path ?? bookmarks.suggestedPath
        )
        requestFocus()
    }

    /// `S` exists on the two faces that show a path worth bookmarking: the
    /// Bookmarks face offers what Finder has selected (the same thing its
    /// action-bar button does), Path History the selected entry. Archicad and
    /// Copy History have no `S` — the footer has no key for it either — and
    /// their copies keep using the row's own Bookmark action.
    var canBookmarkSelection: Bool { mode == .bookmarks || mode == .paths }

    /// What `S` prefills, per SPEC §5.
    func saveBookmarkPath() -> String {
        switch mode {
        case .bookmarks: return bookmarks.suggestedPath
        case .paths: return paths.selected?.path ?? ""
        case .archicad, .copies: return ""
        }
    }

    func saveBookmark() {
        guard canBookmarkSelection else { return }
        showBookmarkEditor(initialPath: saveBookmarkPath())
    }

    /// After saving: back to the Bookmarks list with the new row selected.
    func focusBookmark(_ bookmark: Bookmark) {
        if mode != .bookmarks {
            selectMode(.bookmarks, force: true)
        }
        bookmarks.focus(bookmark)
        requestFocus()
    }

    // MARK: Demo data

    /// Synthetic instances for layout QA (`--demo-rows`). PIDs are fixed so
    /// SwiftUI can reuse rows between reloads.
    static func demoInstances(_ count: Int) -> [ACInstance] {
        let projects = [
            "Ferienhaus Müller",
            "Wohnbau Ost",
            "Sanierung Rathaus",
            "Neubau Kita",
            "Umbau Werkstatt",
        ]
        return (0..<count).map { index in
            let workspace = "AP \(index + 3)"
            return ACInstance(
                pid: pid_t(9000 + index),
                bundleID: "com.graphisoft.archicad",
                project: projects[index % projects.count],
                workspace: workspace,
                detail: "\(workspace)  \u{00B7}  PID \(9000 + index)",
                isActive: index == 0,
                isHidden: count > 2 && index == 2,
                readable: true,
                memoryBytes: UInt64(3_400_000_000 + index * 700_000_000)
            )
        }
    }
}
