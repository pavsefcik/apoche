import AppKit
import Combine
import SwiftUI

/// State of the single HUD panel: the active face, the window list, the three
/// list faces and the keyboard routing that spans them.
@MainActor
final class HUDModel: ObservableObject {
    enum Mode: String, CaseIterable {
        case apps, bookmarks, paths, copies

        var title: String {
            switch self {
            case .apps: return "Apps"
            case .bookmarks: return "Bookmarks"
            case .paths: return "Path History"
            case .copies: return "Copy History"
            }
        }

        /// The command letter, always paired with ⌘ so bare keys keep typing
        /// into the focused search field.
        var letter: String {
            switch self {
            case .apps: return "A"
            case .bookmarks: return "B"
            case .paths: return "P"
            case .copies: return "C"
            }
        }

        /// 1-based position. ⌘1…⌘9 belong to direct row selection, so the faces
        /// answer to ⌘A/⌘B/⌘P/⌘C, ⇥ and the arrows instead.
        var number: Int {
            switch self {
            case .apps: return 1
            case .bookmarks: return 2
            case .paths: return 3
            case .copies: return 4
            }
        }

        var keyLabel: String { letter }

        /// The first face used to be stored as `archicad`. Read that value back
        /// as Apps instead of falling through to the default on upgrade.
        static func stored(_ raw: String) -> Mode? {
            raw == "archicad" ? .apps : Mode(rawValue: raw)
        }
    }

    nonisolated static let modeDefaultsKey = "apoche.hudMode"

    @Published private(set) var mode: Mode

    /// Bumped whenever the search field of the visible face should take focus.
    @Published private(set) var focusGeneration = 0

    /// `N` opens a small format picker above the footer; nothing is created
    /// until a format was chosen. `newFileSelection` is the arrow-key row.
    @Published private(set) var isPickingNewFile = false
    @Published private(set) var newFileSelection = 0

    let demoRows: Int?

    let bookmarks = BookmarksPanelModel(store: .shared)
    let paths = PathsPanelModel(store: .shared)
    let copies = CopiesPanelModel(store: .shared)
    let apps: AppsPanelModel

    var modeHandler: ((Mode) -> Void)?
    var newFileHandler: ((NewFileType) -> Void)?

    private var editorObserver: AnyCancellable?

    init(demoRows: Int? = nil) {
        self.demoRows = demoRows
        self.apps = AppsPanelModel(demoRows: demoRows)

        // The HUD reopens on the face it was last on; the first face now always
        // exists, so there is nothing to fall back from.
        if let raw = UserDefaults.standard.string(forKey: Self.modeDefaultsKey),
           let stored = Mode.stored(raw) {
            mode = stored
        } else {
            mode = .apps
        }

        // The inline editor needs the tall list-face layout even when it is
        // opened from a compact face.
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

    /// Height of a face's action bar — the row above the footer. Every face
    /// uses this one value so the divider above it lands on the same line.
    static let actionBarHeight: CGFloat = 38.5

    /// Where the divider sits, measured from the action bar's top edge. Stated
    /// explicitly because hanging the hairline off the bar's contents made it
    /// ride on the tallest control: Apps — one short `⌘R Reload` key hint instead
    /// of a row of 26 pt buttons — drew it 4.5 pt lower than the other faces.
    /// 2 put every face on the same line; -1 moves that line one point into the
    /// last row, where the boundary between list and bar actually is.
    static let actionBarDividerInset: CGFloat = -1

    /// Every face shares one height now — the window list scrolls instead of
    /// growing the panel with each row, the way the three list faces always did.
    var contentHeight: CGFloat { 480 }

    var panelHeight: CGFloat { 43 + 1 + contentHeight + HUDFooter.height }

    // MARK: Mode

    func selectMode(_ newMode: Mode, persist: Bool = true) {
        guard newMode != mode else { return }
        isPickingNewFile = false
        bookmarks.editor = nil
        bookmarks.endDeleteMode()
        mode = newMode
        if persist {
            UserDefaults.standard.set(newMode.rawValue, forKey: Self.modeDefaultsKey)
        }
        reload()
        requestFocus()
        modeHandler?(newMode)
    }

    // MARK: New file picker

    func beginNewFilePicker() {
        newFileSelection = 0
        isPickingNewFile = true
    }

    func cancelNewFilePicker() {
        isPickingNewFile = false
    }

    func moveNewFileSelection(_ delta: Int) {
        let count = NewFileType.allCases.count
        guard count > 0 else { return }
        newFileSelection = ((newFileSelection + delta) % count + count) % count
    }

    func pickNewFile(_ type: NewFileType) {
        isPickingNewFile = false
        newFileHandler?(type)
    }

    func pickSelectedNewFile() {
        let types = NewFileType.allCases
        guard types.indices.contains(newFileSelection) else { return }
        pickNewFile(types[newFileSelection])
    }

    // MARK: Rows

    func reload() {
        switch mode {
        case .apps:
            apps.reload()
        case .bookmarks:
            bookmarks.reset()
        case .paths:
            paths.reset()
        case .copies:
            copies.reset()
        }
    }

    func moveSelection(_ delta: Int) {
        switch mode {
        case .apps: apps.moveSelection(delta)
        case .bookmarks: bookmarks.moveSelection(delta)
        case .paths: paths.moveSelection(delta)
        case .copies: copies.moveSelection(delta)
        }
    }

    func selectFirst() {
        switch mode {
        case .apps: apps.selectFirst()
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
        case .apps: apps.selectLast()
        case .bookmarks:
            if let last = bookmarks.results.last { bookmarks.select(last) }
        case .paths:
            if let last = paths.entries.last { paths.select(last) }
        case .copies:
            if let last = copies.entries.last { copies.select(last) }
        }
    }

    /// Return / click on the selected row. `openMode` overrides the stored
    /// New window / New tab preference for this one open (⌥↩, context menu).
    func commitSelection(openMode: OpenMode? = nil) {
        switch mode {
        case .apps:
            apps.commit()
        case .bookmarks:
            bookmarks.commit(openMode: openMode)
        case .paths:
            paths.commit(openMode: openMode)
        case .copies:
            copies.copySelected()
        }
    }

    /// ⌘C in the panel: copy the selected row's path without leaving the HUD.
    /// The Apps and Bookmarks faces have nothing to copy, so they beep like any
    /// other list would when nothing is selected.
    func copySelection() {
        switch mode {
        case .apps:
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

    /// ⌘1…⌘9: pick that row and open it, as ArchiHUD did.
    func selectAndCommit(_ index: Int) {
        switch mode {
        case .apps:
            guard apps.rows.indices.contains(index) else { return }
            apps.select(apps.rows[index])
            apps.commit()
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
        guard mode == .apps, demoRows == nil else { return }
        apps.refreshMemory()
    }

    // MARK: Search / delete state

    /// Every face filters now, the window list included.
    var canSearch: Bool { true }

    var hasSearchText: Bool { !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// What the visible face's filter holds, for the self-test and the leader.
    var searchText: String {
        switch mode {
        case .apps: return apps.query
        case .bookmarks: return bookmarks.query
        case .paths: return paths.query
        case .copies: return copies.query
        }
    }

    /// ⌘F is armed on every list face: Bookmarks, Path History and Copy History.
    var canAsk: Bool { mode != .apps }

    var isAskArmed: Bool {
        switch mode {
        case .bookmarks: return bookmarks.askArmed
        case .paths: return paths.askArmed
        case .copies: return copies.askArmed
        case .apps: return false
        }
    }

    func toggleAskMode() {
        switch mode {
        case .bookmarks: bookmarks.toggleAsk()
        case .paths: paths.toggleAsk()
        case .copies: copies.toggleAsk()
        case .apps: NSSound.beep()
        }
        requestFocus()
    }

    /// Esc while armed: drop back to the plain filter and empty the prompt.
    func dismissAsk() {
        switch mode {
        case .bookmarks:
            bookmarks.disarmAsk()
            bookmarks.query = ""
        case .paths:
            paths.disarmAsk()
            paths.query = ""
        case .copies:
            copies.disarmAsk()
            copies.query = ""
        case .apps:
            break
        }
        requestFocus()
    }

    var isEditingBookmark: Bool { bookmarks.editor != nil }

    var isDeleteMode: Bool { bookmarks.deleteMode }

    /// QA hook (`--query`): sets the current face's filter text without typing.
    func applySearchQuery(_ text: String) {
        switch mode {
        case .apps: apps.query = text
        case .bookmarks: bookmarks.query = text
        case .paths: paths.query = text
        case .copies: copies.query = text
        }
        requestFocus()
    }

    func clearSearch() {
        switch mode {
        case .apps: apps.query = ""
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
            selectMode(.bookmarks)
        }
        bookmarks.presentEditor(
            existing: bookmark,
            initialPath: bookmark?.path ?? bookmarks.suggestedPath
        )
        requestFocus()
    }

    /// `S` exists on the two faces that show a path worth bookmarking: the
    /// Bookmarks face offers what Finder has selected (the same thing its
    /// action-bar button does), Path History the selected entry. Apps and Copy
    /// History have no `S` — the footer has no key for it either — and their
    /// copies keep using the row's own Bookmark action.
    var canBookmarkSelection: Bool { mode == .bookmarks || mode == .paths }

    /// What `S` prefills, per SPEC §5.
    func saveBookmarkPath() -> String {
        switch mode {
        case .bookmarks: return bookmarks.suggestedPath
        case .paths: return paths.selected?.path ?? ""
        case .apps, .copies: return ""
        }
    }

    func saveBookmark() {
        guard canBookmarkSelection else { return }
        showBookmarkEditor(initialPath: saveBookmarkPath())
    }

    /// After saving: back to the Bookmarks list with the new row selected.
    func focusBookmark(_ bookmark: Bookmark) {
        if mode != .bookmarks {
            selectMode(.bookmarks)
        }
        bookmarks.focus(bookmark)
        requestFocus()
    }
}
