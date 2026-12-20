import AppKit

@MainActor
final class BookmarkCoordinator {
    static let shared = BookmarkCoordinator()

    let bookmarks = BookmarkStore.shared
    let copyHistory = CopyHistoryStore.shared

    /// Set by the app delegate; the coordinator asks the HUD to surface the
    /// face or the inline editor instead of reaching into a view.
    weak var hud: HUDController?

    private init() {}

    /// The last path the user picked in Finder or copied anywhere.
    /// "Add Bookmark…" from the menu bar has no Finder context of its own, so it
    /// prefills this instead of guessing from the clipboard, which is usually
    /// text from somewhere else entirely.
    private static let lastPathKey = "lastPickedPath"

    private(set) var lastPickedPath: String? = UserDefaults.standard.string(forKey: BookmarkCoordinator.lastPathKey) {
        didSet { UserDefaults.standard.set(lastPickedPath, forKey: BookmarkCoordinator.lastPathKey) }
    }

    /// Remember the most recent path, for the next "Add Bookmark…".
    func rememberLastPath(_ paths: [String]) {
        guard let first = paths.compactMap(Bookmark.normalizedPath).first else { return }
        lastPickedPath = first
    }

    func start() {
        bookmarks.load()
        copyHistory.load()
    }

    func showSearch() {
        bookmarks.load()
        hud?.show(mode: .bookmarks)
    }

    /// Kept for the `open-history` URL entry point: path history now lives in
    /// the unified Bookmarks face.
    func showHistory() {
        bookmarks.load()
        hud?.show(mode: .bookmarks)
    }

    func showCopyHistory() {
        copyHistory.load()
        hud?.show(mode: .copies)
    }

    func presentNewBookmark(
        initialPath: String = "",
        useFinderSelection: Bool = true,
        finderContext: NSRunningApplication? = nil,
        closeAfterSave: Bool = false
    ) {
        let path = initialPath.isEmpty
            ? preferredNewBookmarkPath(
                useFinderSelection: useFinderSelection,
                context: finderContext
            )
            : initialPath
        hud?.showBookmarkEditor(initialPath: path, closeAfterSave: closeAfterSave)
    }

    /// What a new bookmark should start with when the caller has no path of
    /// its own (the panel’s + Add button).
    ///
    /// Like the Finder context menu’s “Add as Bookmark”, this offers what is
    /// selected in Finder — or, when nothing is selected, the folder or server
    /// its front window is showing — but only when the user is actually
    /// working in Finder (see `finderLocation`). Otherwise the last path Alt
    /// Right saw and then the clipboard are used.
    func suggestedNewBookmarkPath() -> String {
        // The + Add button lives in a panel that is already open, so the app
        // the panel was opened from is the user's context.
        preferredNewBookmarkPath(
            useFinderSelection: true,
            context: hud?.applicationBeforeHUD
        )
    }

    /// Finder’s selection and window location, but only when `context` really
    /// is Finder. A selection left behind in a Finder window hours ago is not
    /// what “Add Bookmark” should offer, so the caller passes the app the user
    /// came from.
    ///
    /// The result is non-nil for Finder even when there is no usable path:
    /// that lets the caller leave the field empty instead of injecting a path
    /// from a completely different folder. Querying Finder is an Apple event;
    /// it does not bring Finder forward, so it cannot dismiss the panel. It
    /// takes ~50 ms once warm.
    func finderLocation(when context: NSRunningApplication?) -> FinderSelection.Location? {
        guard context?.bundleIdentifier == "com.apple.finder" else { return nil }

        let started = Date()
        let location = FinderSelection.location()
        AppDelegate.log(
            String(
                format: "Finder location: %@ [%@] (%.0f ms); selection=%d%@; raw=%@",
                location.path ?? "<none>",
                location.source,
                Date().timeIntervalSince(started) * 1000,
                location.selectionCount ?? -1,
                location.selectionIssue.map { " issue=\($0)" } ?? "",
                location.raw.isEmpty ? "<none>" : location.raw.joined(separator: " | ")
            )
        )
        return location
    }

    /// What the editor should start with when no path was handed over.
    ///
    /// The menu-bar item, the Add Bookmark hot key and the panel’s + Add all
    /// ask Finder what is selected right now, provided the user came from
    /// Finder; that is the folder or file they just chose. If Finder has no
    /// usable path (a server browser window, for example), the field stays
    /// empty rather than falling back to a path from an unrelated folder.
    /// Outside Finder the last path Apoché saw and then the clipboard are
    /// used.
    func preferredNewBookmarkPath(
        useFinderSelection: Bool,
        context: NSRunningApplication?
    ) -> String {
        // A caller that has its own context (the status-item menu) passes it;
        // otherwise the frontmost app is the context (the Add Bookmark hot key).
        let app = context ?? NSWorkspace.shared.frontmostApplication
        if useFinderSelection, let location = finderLocation(when: app) {
            if let path = location.path {
                rememberLastPath([path])
                return path
            }
            AppDelegate.log("Finder has no bookmarkable path here; leaving the field empty")
            return ""
        }
        return lastPickedPath ?? clipboardPath() ?? ""
    }

    func presentEditor(for bookmark: Bookmark) {
        hud?.showEditor(bookmark)
    }

    func removeBookmark(path: String) {
        try? bookmarks.remove(paths: [path])
    }

    /// Opens a bookmark and records the use that drives relevance ranking.
    @discardableResult
    func open(
        _ bookmark: Bookmark,
        mode: OpenMode? = nil,
        onEdit: (() -> Void)? = nil,
        onRemove: (() -> Void)? = nil
    ) -> Bool {
        let opened = BookmarkOpener.open(
            bookmark,
            mode: mode,
            onEdit: onEdit,
            onRemove: onRemove
        )
        if opened {
            bookmarks.markOpened(path: bookmark.path)
        }
        return opened
    }

    func recordHistory(paths: [String]) {
        rememberLastPath(paths)
        bookmarks.record(paths: paths)
    }

    /// The Finder extension sends Add Bookmark twice (notification + URL) so
    /// it works whether the app is running or has to be launched. Ignore the
    /// duplicate.
    private var lastAdd: (paths: [String], date: Date)?

    /// Handles paths sent from the Finder extension.
    func handleAdd(paths: [String]) {
        if let lastAdd,
           Date().timeIntervalSince(lastAdd.date) < 1.5,
           lastAdd.paths == paths {
            return
        }
        lastAdd = (paths, Date())

        let normalized = unique(paths.compactMap(Bookmark.normalizedPath))

        guard !normalized.isEmpty else {
            NSSound.beep()
            return
        }

        rememberLastPath(normalized)

        if normalized.count == 1, let path = normalized.first {
            // Finder asked for this form: saving goes back to Finder.
            presentNewBookmark(initialPath: path, closeAfterSave: true)
            return
        }

        confirmBatchAdd(paths: normalized)
    }

    private func confirmBatchAdd(paths: [String]) {
        let existingPaths = Set(bookmarks.bookmarks.map(\.path))
        let newPaths = paths.filter { !existingPaths.contains($0) }
        let skipped = paths.count - newPaths.count

        guard !newPaths.isEmpty else {
            AppActivation.activate()
            let alert = NSAlert()
            alert.messageText = L("Bookmarks Already Added")
            alert.informativeText = L("Every selected path is already a bookmark.")
            alert.addButton(withTitle: L("OK"))
            alert.runModal()
            return
        }

        AppActivation.activate()

        let alert = NSAlert()
        alert.messageText = newPaths.count == 1
            ? String(format: L("Add %d bookmark?"), 1)
            : String(format: L("Add %d bookmarks?"), newPaths.count)
        alert.informativeText = skipped > 0
            ? (skipped == 1
                ? String(
                    format: L("%d path is already a bookmark and will be skipped."),
                    1
                )
                : String(
                    format: L("%d paths are already bookmarks and will be skipped."),
                    skipped
                ))
            : L("Titles will be created from each item’s file name.")
        alert.addButton(withTitle: L("Add"))
        alert.addButton(withTitle: L("Cancel"))

        guard alert.runModal() == .alertFirstButtonReturn else { return }

        var failures: [String] = []
        // Reversed: upsert puts each new bookmark on top, so walking the
        // selection backwards leaves the first selected item at the top.
        for path in newPaths.reversed() {
            let bookmark = Bookmark(
                path: path,
                title: Bookmark.automaticTitle(for: path)
            )
            do {
                _ = try bookmarks.upsert(bookmark)
            } catch {
                failures.append("\(path)\n\(error.localizedDescription)")
            }
        }

        if !failures.isEmpty {
            let failureAlert = NSAlert()
            failureAlert.messageText = L("Some Bookmarks Could Not Be Added")
            failureAlert.informativeText = failures.joined(separator: "\n\n")
            failureAlert.addButton(withTitle: L("OK"))
            failureAlert.runModal()
        }

        showSearch()
    }

    /// The bookmark path a copied row offers, when every non-empty line of it
    /// really is a path. SPEC §5: the selected copy wins over the clipboard.
    func preferredNewBookmarkPath(forCopiedText text: String) -> String? {
        let lines = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }

        let normalized = lines.compactMap(Bookmark.normalizedPath)
        guard normalized.count == lines.count else { return nil }
        return normalized.first
    }

    /// The first line of the clipboard when it is a path, for the `S` prefill.
    func clipboardBookmarkPath() -> String? {
        clipboardPath()
    }

    private func clipboardPath() -> String? {
        guard let raw = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty else {
            return nil
        }

        let firstLine = raw.split(separator: "\n").first.map(String.init) ?? raw
        return Bookmark.normalizedPath(firstLine)
    }

    private func unique(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }
}

// MARK: - Pasteboard

/// Records what the clipboard holds: every text copy goes to the copy history,
/// and paths copied outside Apoché — above all Finder's own ⌥⌘C (*Copy as
/// Pathname*), which the Finder Sync extension never sees because it is a
/// Finder command, not one of ours — also go to the path history.
///
/// There is no pasteboard-change notification, so this polls `changeCount` about
/// once a second (no disk, no network). Text marked concealed or transient by
/// the app that copied it (password managers do this) is never recorded.
@MainActor
final class PasteboardWatcher {
    static let shared = PasteboardWatcher()

    private var timer: Timer?
    private var lastChangeCount = NSPasteboard.general.changeCount
    private let maxPaths = 200

    /// Marker types password managers and clipboard tools use to say "do not
    /// keep this": `org.nspasteboard.ConcealedType` for secrets and
    /// `org.nspasteboard.TransientType` for anything meant to be pasted once.
    private let skipTypes = [
        NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"),
        NSPasteboard.PasteboardType("org.nspasteboard.TransientType"),
        NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"),
    ]

    private init() {}

    func start() {
        guard timer == nil else { return }
        lastChangeCount = NSPasteboard.general.changeCount

        let timer = Timer(timeInterval: 0.7, repeats: true) { _ in
            Task { @MainActor in PasteboardWatcher.shared.poll() }
        }
        // .common, not .default: menus run in their own mode and a path copied
        // from a context menu must not be missed.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Marks whatever is on the clipboard right now as already seen, so the
    /// app's own Copy buttons do not re-record the entry they just wrote.
    func noteOwnWrite() {
        lastChangeCount = NSPasteboard.general.changeCount
    }

    private func poll() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount

        guard let text = pasteboard.string(forType: .string) else { return }

        let types = Set(pasteboard.types ?? [])
        guard types.isDisjoint(with: skipTypes) else { return }

        // Everything copied, text or paths: the copy history is the general one.
        CopyHistoryStore.shared.record(text: text)

        let lines = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !lines.isEmpty, lines.count <= maxPaths else { return }

        let normalized = lines.compactMap(Bookmark.normalizedPath)
        // Every line has to be a path: "hello world" or a snippet of code must
        // not end up in the copied-path history.
        guard normalized.count == lines.count else { return }

        BookmarkCoordinator.shared.recordHistory(paths: normalized)
    }
}
