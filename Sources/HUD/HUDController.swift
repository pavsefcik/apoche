import AppKit
import SwiftUI

/// Owns the single HUD panel: summoning, sizing, focus handoff, dismissal and
/// the keyboard policy. There is exactly one `HUDPanel` instance for the whole
/// app; every face is content inside it.
@MainActor
final class HUDController: NSObject {
    let model: HUDModel

    /// Opens Settings from the header's gear button.
    var onShowSettings: (() -> Void)?

    private var panel: HUDPanel?
    private(set) var isVisible = false
    private var memoryTimer: Timer?
    private var previousApp: NSRunningApplication?
    private var keyMonitor: Any?
    private var globalMouseMonitor: Any?
    private var activationObserver: NSObjectProtocol?
    /// Where the HUD opened; closing restores this position even if the user
    /// dragged the panel elsewhere.
    private var homeFrame: NSRect?
    private var spotlightTimer: Timer?
    private var spotlightConfirmations = 0

    init(demoRows: Int? = nil) {
        model = HUDModel(demoRows: demoRows)
        super.init()

        model.apps.openHandler = { [weak self] window in
            guard let self else { return }
            self.hide(restoringFocus: false)
            AppWindows.activate(window)
        }
        model.newFileHandler = { [weak self] type in
            guard let self else { return }
            self.hide(restoringFocus: true)
            NewFileCreator.createFromHUD(type)
        }
        model.modeHandler = { [weak self] _ in
            self?.resizePanel()
        }

        model.bookmarks.openHandler = { [weak self] bookmark, mode in
            guard let self else { return }
            self.hide(restoringFocus: false)
            BookmarkCoordinator.shared.open(
                bookmark,
                mode: mode,
                onEdit: { [weak self] in self?.showEditor(bookmark) },
                onRemove: { BookmarkCoordinator.shared.removeBookmark(path: bookmark.path) }
            )
        }
        model.bookmarks.revealHandler = { [weak self] bookmark in
            self?.hide(restoringFocus: false)
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: bookmark.path)])
        }
        model.bookmarks.browserHandler = { [weak self] bookmark in
            self?.hide(restoringFocus: false)
            if let url = URL(string: bookmark.path) {
                NSWorkspace.shared.open(url)
            }
        }
        model.copies.openHandler = { [weak self] path, mode in
            guard let self else { return }
            self.hide(restoringFocus: false)
            if let bookmark = BookmarkStore.shared.bookmarks.first(where: { $0.path == path }) {
                _ = BookmarkCoordinator.shared.open(bookmark, mode: mode)
            } else {
                _ = BookmarkOpener.open(path: path, mode: mode)
            }
        }
        model.copies.revealHandler = { [weak self] path in
            self?.hide(restoringFocus: false)
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
        model.copies.browserHandler = { [weak self] path in
            self?.hide(restoringFocus: false)
            if let url = URL(string: path) {
                NSWorkspace.shared.open(url)
            }
        }
        model.copies.bookmarkHandler = { [weak self] text in
            guard let self else { return }
            let path = BookmarkCoordinator.shared.preferredNewBookmarkPath(forCopiedText: text)
                ?? BookmarkCoordinator.shared.clipboardBookmarkPath()
                ?? BookmarkCoordinator.shared.lastPickedPath
                ?? ""
            self.showBookmarkEditor(initialPath: path)
        }
    }

    /// The app the HUD was opened from; Finder prefill is only used when that
    /// app really was Finder.
    var applicationBeforeHUD: NSRunningApplication? { previousApp }

    /// Settings from the HUD (header gear, or ⌘,): the panel is a launcher, not
    /// a window to stack Settings on top of, so it closes first and Settings
    /// opens on its own. No focus restore — Settings is the window taking over.
    private func showSettingsFromHUD() {
        hide(restoringFocus: false)
        onShowSettings?()
    }

    // MARK: Visibility

    func toggle() {
        isVisible ? hide(restoringFocus: true) : show()
    }

    func show(mode: HUDModel.Mode? = nil) {
        if isVisible {
            if let mode { model.selectMode(mode) }
            return
        }

        previousApp = NSWorkspace.shared.frontmostApplication
        if let mode, mode != model.mode {
            model.selectMode(mode)
        } else {
            model.reload()
        }

        let panel = ensurePanel()
        // Size once, before the panel is on screen: the SwiftUI tree then lays
        // out at its final size instead of being re-laid out while visible.
        panel.contentView?.layoutSubtreeIfNeeded()
        let frame = centredFrame(size: targetSize)
        homeFrame = frame
        panel.setFrame(frame, display: false)
        panel.contentView?.layoutSubtreeIfNeeded()
        isVisible = true
        SearchKeyTap.shared.suspended = true
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // The search field owns the keyboard from the moment the HUD opens:
        // typing filters straight away, and every command uses ⌘.
        panel.makeFirstResponder(panel.contentView)
        model.requestFocus()
        startMemoryTimer()
        installKeyMonitor()
        installDismissObservers()
        startSpotlightWatch()
    }

    /// `restoringFocus` is false when the user themselves moved to another app
    /// (click-away, app switch) or when an opened path should receive focus.
    func hide(restoringFocus: Bool) {
        guard isVisible else { return }
        isVisible = false
        model.cancelNewFilePicker()
        memoryTimer?.invalidate()
        memoryTimer = nil
        stopSpotlightWatch()
        removeKeyMonitor()
        removeDismissObservers()
        panel?.orderOut(nil)
        if let panel, let homeFrame {
            panel.setFrame(homeFrame, display: false)
        }
        SearchKeyTap.shared.suspended = false
        if restoringFocus { restorePreviousApp() } else { previousApp = nil }
    }

    private func restorePreviousApp() {
        defer { previousApp = nil }
        guard let previousApp,
              !previousApp.isTerminated,
              previousApp.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return }
        if #available(macOS 14.0, *) {
            previousApp.activate(from: NSRunningApplication.current, options: [.activateAllWindows])
        } else {
            previousApp.activate(options: [.activateAllWindows])
        }
    }

    private func startMemoryTimer() {
        memoryTimer?.invalidate()
        let timer = Timer(timeInterval: HUDSettings.memoryRefreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.model.refreshMemory() }
        }
        RunLoop.main.add(timer, forMode: .common)
        memoryTimer = timer
    }

    /// Re-reads the HUD preferences after the Settings window changes them.
    func applySettings() {
        if isVisible { startMemoryTimer() }
    }

    // MARK: Face / editor entry points

    func showBookmarkEditor(initialPath: String, closeAfterSave: Bool = false) {
        if !isVisible { show() }
        model.showBookmarkEditor(initialPath: initialPath, closeAfterSave: closeAfterSave)
    }

    func showEditor(_ bookmark: Bookmark?) {
        if !isVisible { show() }
        model.showEditor(bookmark)
    }

    // MARK: Scripted QA

    /// `--query`: puts text in the visible face's search field.
    func applySearchQuery(_ text: String) {
        model.applySearchQuery(text)
    }

    /// `--press`/self-test helper: wipe the visible filter and keep the search
    /// field focused.
    func resetSearchForTests() {
        model.applySearchQuery("")
    }

    /// Self-test hook: does the search field own the keyboard, and what has it
    /// collected?
    func searchState() -> (focused: Bool, text: String) {
        (isSearching, model.searchText)
    }

    /// `--press`: runs key tokens through the same policy the event monitor
    /// uses, so scripts can exercise faces and commands on a machine where
    /// synthetic OS keyboard events are not permitted.
    ///
    /// Tokens are modifier-prefixed key names: `cmd-a`, `cmd-n`,
    /// `cmd-shift-g`, `cmd-ctrl-m`, `cmd-opt-c`, `esc`, `up`, `down`,
    /// `return`, `menu`.
    func performTestKeys(_ tokens: [String]) {
        for (index, token) in tokens.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 * Double(index + 1)) { [weak self] in
                self?.performTestKey(token)
            }
        }
    }

    private static let testKeys: [String: (keyCode: UInt16, characters: String)] = [
        "a": (0, "a"), "s": (1, "s"), "c": (8, "c"), "b": (11, "b"), "p": (35, "p"),
        "f": (3, "f"), "h": (4, "h"),
        "g": (5, "g"), "m": (40, "m"), "r": (15, "r"), "1": (18, "1"), "2": (19, "2"),
        "3": (20, "3"), "4": (21, "4"), "5": (23, "5"), "6": (22, "6"), "7": (26, "7"),
        "8": (28, "8"), "9": (25, "9"), "n": (45, "n"),
        "esc": (53, "\u{1B}"), "return": (36, "\r"), "space": (49, " "),
        "up": (126, "\u{F700}"), "down": (125, "\u{F701}"),
        "left": (123, "\u{F702}"), "right": (124, "\u{F703}"),
        "tab": (48, "\t"), "backspace": (51, "\u{8}"), "d": (2, "d"),
        "u": (32, "u"), "z": (6, "z"), "comma": (43, ","),
    ]

    private func performTestKey(_ token: String) {
        if token == "menu" {
            AppDelegate.shared?.showStatusMenu()
            return
        }

        var parts = token.split(separator: "-").map(String.init)
        guard let name = parts.popLast(), let key = Self.testKeys[name] else { return }

        var flags: NSEvent.ModifierFlags = []
        for part in parts {
            switch part {
            case "cmd": flags.insert(.command)
            case "opt": flags.insert(.option)
            case "ctrl": flags.insert(.control)
            case "shift": flags.insert(.shift)
            default: return
            }
        }

        guard let panel else { return }
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: key.characters,
            charactersIgnoringModifiers: key.characters,
            isARepeat: false,
            keyCode: key.keyCode
        ) else { return }

        if !handleKeyDown(event) {
            // The inline form (or the focused search field) owns this key: hand it
            // to the window directly, which routes it to the first responder the
            // way a real key press would. Posting it to the event queue is not
            // enough — a plain `RunLoop.run` in a scripted run never dequeues it.
            panel.sendEvent(event)
        }
    }

    // MARK: Panel

    /// The size the panel is asked for: 640 pt wide, always, whatever the face
    /// or the editor wants. The height follows the content, but never shrinks
    /// below it — a window smaller than its SwiftUI tree would clip.
    private var targetSize: NSSize {
        var size = NSSize(width: HUDModel.width, height: model.panelHeight)
        if let hosting = panel?.contentView {
            hosting.layoutSubtreeIfNeeded()
            size.height = max(size.height, ceil(hosting.fittingSize.height))
        }
        return size
    }

    private func ensurePanel() -> HUDPanel {
        if let panel { return panel }

        let panel = HUDPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
                             styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered,
                             defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .utilityWindow

        let root = HUDView(
            model: model,
            onShowSettings: { [weak self] in self?.showSettingsFromHUD() },
            onCloseHUD: { [weak self] in self?.hide(restoringFocus: false) }
        )
        let hosting = NSHostingView(rootView: root)
        hosting.frame = panel.contentView?.bounds ?? .zero
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        self.panel = panel
        return panel
    }

    /// Self-test snapshot of the panel's focus state: the HUD must be the key
    /// window while open, and a list face must have the search field's editor
    /// as first responder.
    struct FocusReport {
        let isKeyWindow: Bool
        let firstResponder: String
        let canBecomeKey: Bool
        let acceptsFirstResponder: Bool
    }

    func focusReport() -> FocusReport? {
        guard let panel else { return nil }
        let responder = panel.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
        return FocusReport(
            isKeyWindow: panel.isKeyWindow,
            firstResponder: responder,
            canBecomeKey: panel.canBecomeKey,
            acceptsFirstResponder: panel.acceptsFirstResponder
        )
    }

    /// Self-test hook: where the panel ended up versus the screen it is on.
    struct GeometryReport {
        let panel: NSRect
        let screen: NSRect
        let visible: NSRect
        let pointer: NSPoint
    }

    func geometryReport() -> GeometryReport? {
        guard let panel else { return nil }
        let screen = panel.screen ?? screenUnderPointer() ?? NSScreen.main
        return GeometryReport(
            panel: panel.frame,
            screen: screen?.frame ?? .zero,
            visible: screen?.visibleFrame ?? .zero,
            pointer: NSEvent.mouseLocation
        )
    }

    /// Self-test hook: the panel exists and carries the SPEC §3 configuration.
    func panelIsConfigured() -> Bool {
        let panel = ensurePanel()
        return panel.styleMask.contains(.borderless)
            && panel.styleMask.contains(.nonactivatingPanel)
            && panel.level == .floating
            && !panel.isOpaque
            && panel.backgroundColor == .clear
            && panel.hasShadow
            && panel.collectionBehavior.contains(.canJoinAllSpaces)
            && panel.collectionBehavior.contains(.fullScreenAuxiliary)
            && panel.collectionBehavior.contains(.transient)
            && panel.canBecomeKey
            && !panel.canBecomeMain
    }

    // MARK: Geometry

    private func screenUnderPointer() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    private func centredFrame(size: NSSize) -> NSRect {
        guard let visible = screenUnderPointer()?.visibleFrame else {
            return NSRect(origin: .zero, size: size)
        }
        return NSRect(x: visible.midX - size.width / 2,
                      y: visible.midY - size.height / 2,
                      width: size.width,
                      height: size.height)
    }

    /// Instant, never animated: interpolating the window while its SwiftUI
    /// content re-lays out is what made face switches look like they jumped.
    /// Ignored while hidden — `show()` sizes the panel itself.
    private func resizePanel() {
        guard let panel, isVisible else { return }
        // Keep the position the user dragged the panel to; only the size
        // follows the face. Closing resets it to `homeFrame`.
        panel.setFrame(NSRect(origin: panel.frame.origin, size: targetSize), display: true)
    }

    // MARK: Keyboard policy

    /// Local monitor: the panel's faces use real text fields, so key commands
    /// cannot live in `keyDown` – the field editor would swallow them first.
    /// The monitor sees every key press in the app before its destination.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// True while the search field owns the keyboard.
    private var isSearching: Bool {
        guard let panel else { return false }
        return panel.firstResponder is NSTextView || panel.firstResponder is NSTextField
    }

    /// Returns true when the key was consumed by the HUD.
    ///
    /// The search field is focused from the moment the panel opens, so bare
    /// letters, digits and space type straight into the filter. Every command
    /// carries ⌘: `⌘A ⌘B ⌘H` switch faces, `⌘C` copies on the two list faces, `⌘S` adds from Finder, `⌘D` edits
    /// description, `⌘P` pins, `⌘⌫` deletes, `⌘F` arms Ask AI, `⌘M` merges Finders,
    /// `⌘N` creates a file, `⌘R` reloads the window list, `⌘1…⌘9` pick a row,
    /// and `⌘,` opens Settings. `⇥` and `← →` (when the filter is empty) still
    /// switch faces.
    ///
    /// A consumed key is returned as `true`; a key let through reaches the
    /// responder chain, where the search field types it or edits its text.
    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard isVisible, let panel, event.window === panel || event.windowNumber == panel.windowNumber else { return false }

        // The format picker owns every key while it is up: its letters choose,
        // anything else dismisses it without running a command behind it.
        if model.isPickingNewFile {
            return handleNewFilePickerKey(event)
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let command = flags.contains(.command)
        let control = flags.contains(.control)
        let option = flags.contains(.option)
        let shift = flags.contains(.shift)

        if event.keyCode == 53 {
            stepBack()
            return true
        }

        // ⌘, opens Settings, the standard macOS shortcut. Deliberately not in
        // the footer: the row has no room for every standard combination.
        if command, !option, !control, !shift, event.keyCode == 43 {
            showSettingsFromHUD()
            return true
        }

        // The inline form owns its keys: Return for the default button, arrows
        // for the caret; Tab cycles its fields (Path → Title → Description →
        // Path) through the editor instead of being swallowed by the TextEditor.
        // The description field likewise types straight into its own text field.
        if model.isEditingBookmark {
            if event.keyCode == 48, !command, !option, !control {
                NotificationCenter.default.post(name: .bookmarkEditorCycleFocus, object: shift)
                return true
            }
            return false
        }
        if model.isEditingCopy {
            if event.keyCode == 48, !command, !option, !control {
                NotificationCenter.default.post(name: .copyEditorCycleFocus, object: shift)
                return true
            }
            return false
        }

        // ⌘⌫ deletes the selected row on the list faces (explicit delete, so a
        // pinned entry is removed too). In fields the guards above let the
        // field delete text instead.
        if command, !option, !control, event.keyCode == 51 {
            model.deleteSelection()
            return true
        }

        // ⇥ / ⇧⇥ switch face from either the field or the list. ← → do the same
        // while the filter is empty; with text in the field they move the caret.
        if event.keyCode == 48, !command, !option {
            cycleMode(by: shift ? -1 : 1)
            return true
        }
        if !command, !control, !option, event.keyCode == 123 || event.keyCode == 124,
           !model.hasSearchText {
            cycleMode(by: event.keyCode == 123 ? -1 : 1)
            return true
        }

        // Finder's own combinations, listed in the footer for reference. The
        // HUD does not run them: consume the key so the panel stays silent
        // instead of beeping at a command that belongs to Finder.
        if command, !control, event.keyCode == 8, option, !shift { return true }   // ⌥⌘C
        if command, !control, event.keyCode == 5, shift, !option { return true }   // ⇧⌘G

        if command, !option, !control {
            if let characters = event.charactersIgnoringModifiers?.lowercased(), characters.count == 1 {
                switch characters {
                case "a": model.selectMode(.apps); return true
                case "b": model.selectMode(.bookmarks); return true
                case "p": model.pinSelection(); return true
                case "c":
                    // ⌘C is always the Copy action; Copy History's face key is
                    // ⌘H so the two never fight.
                    model.copySelection()
                    return true
                case "h": model.selectMode(.copies); return true
                // `⌘S` adds from Finder on Bookmarks, or saves the selected
                // path as a pinned bookmark on Copy History (when applicable).
                case "s":
                    if model.canBookmarkSelection {
                        model.saveBookmark()
                        return true
                    }
                    if model.mode != .apps {
                        NSSound.beep()
                        return true
                    }
                // `⌘D` adds/edits the description (bookmark editor on
                // Bookmarks, inline description on Copy History).
                case "d" where model.canAsk: model.editInfoSelection(); return true
                case "m": FinderActuator.perform(.mergeWindows); return true
                // `⌘F` arms Foundation Models ranking in the search box of the
                // two list faces; pressing it again disarms.
                case "f" where model.canAsk: model.toggleAskMode(); return true
                // `⌘N` asks for a format and creates the file in Finder's folder.
                case "n": model.beginNewFilePicker(); return true
                // `⌘R` reloads the window list, and only that: the two list
                // faces track their stores live, so a reload there could only
                // throw the filter away.
                case "r" where model.mode == .apps: reloadCurrentFace(); return true
                default: break
                }
            }
            if let characters = event.charactersIgnoringModifiers,
               let digit = Int(characters), (1...9).contains(digit) {
                model.selectAndCommit(digit - 1)
                return true
            }
        }

        // Backspace: an empty field disarms ask mode if armed, otherwise it
        // just consumes the key (no beep); with text the field edits itself.
        if event.keyCode == 51, !command, !control, !option {
            if !model.hasSearchText {
                if model.isAskArmed { model.dismissAsk() }
                return true
            }
            return false
        }

        switch event.keyCode {
        case 126: // up
            model.moveSelection(-1)
            return true
        case 125: // down
            model.moveSelection(1)
            return true
        case 115: // home
            model.selectFirst()
            return true
        case 119: // end
            model.selectLast()
            return true
        case 36, 76: // return / enter
            // ⌥↩ asks for the other container: new window when the preference
            // is tabs, new tab when it is windows.
            model.commitSelection(openMode: option ? OpenPreference.mode.other : nil)
            return true
        default:
            return false
        }
    }

    private func selectMode(_ mode: HUDModel.Mode) {
        model.selectMode(mode)
    }

    /// Keys while the New File format picker is up: `esc` cancels, the formats'
    /// letters (or `1–4`) choose, and any other key dismisses the picker without
    /// running whatever command it would otherwise be.
    private func handleNewFilePickerKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53: // esc
            model.cancelNewFilePicker()
            return true
        case 126: // up
            model.moveNewFileSelection(-1)
            return true
        case 125: // down
            model.moveNewFileSelection(1)
            return true
        case 36, 76: // return / enter
            model.pickSelectedNewFile()
            return true
        default:
            break
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !flags.contains(.command), !flags.contains(.control), !flags.contains(.option),
           let characters = event.charactersIgnoringModifiers?.lowercased() {
            if let type = NewFileType.allCases.first(where: { $0.keyLetter == characters }) {
                model.pickNewFile(type)
                return true
            }
            if let number = Int(characters), (1...NewFileType.allCases.count).contains(number) {
                model.pickNewFile(NewFileType.allCases[number - 1])
                return true
            }
        }

        model.cancelNewFilePicker()
        return true
    }

    private func cycleMode(by delta: Int) {
        let modes = HUDModel.Mode.allCases
        guard let current = modes.firstIndex(of: model.mode) else { return }
        let next = modes[((current + delta) % modes.count + modes.count) % modes.count]
        model.selectMode(next)
    }

    /// Escape steps one level up, never two: form → delete mode → search text
    /// → panel.
    private func stepBack() {
        if model.isEditingBookmark {
            model.bookmarks.dismissEditor()
            model.requestFocus()
            return
        }
        if model.isEditingCopy {
            model.copies.dismissEditor()
            model.requestFocus()
            return
        }
        if model.isAskArmed {
            model.dismissAsk()
            return
        }
        if model.hasSearchText {
            model.clearSearch()
            return
        }
        hide(restoringFocus: true)
    }

    private func reloadCurrentFace() {
        model.reload()
        resizePanel()
    }

    // MARK: Dismissal

    private func installDismissObservers() {
        removeDismissObservers()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in self?.hide(restoringFocus: false) }
        }

        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                guard let self, self.isVisible else { return }
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                else { return }
                if app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    self.hide(restoringFocus: false)
                }
            }
        }
    }

    private func removeDismissObservers() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
        }
        globalMouseMonitor = nil
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        activationObserver = nil
    }

    // MARK: Spotlight

    /// Spotlight in macOS 26/27 is an overlay that takes the keyboard without
    /// activating an app, so the only dependable signal is polling.
    private func startSpotlightWatch() {
        guard spotlightTimer == nil else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollSpotlight() }
        }
        RunLoop.main.add(timer, forMode: .common)
        spotlightTimer = timer
    }

    private func stopSpotlightWatch() {
        spotlightTimer?.invalidate()
        spotlightTimer = nil
        spotlightConfirmations = 0
    }

    private func pollSpotlight() {
        guard isVisible else {
            stopSpotlightWatch()
            return
        }
        guard NSApp.modalWindow == nil else {
            spotlightConfirmations = 0
            return
        }

        if SpotlightDetector.isActive() {
            spotlightConfirmations = 0
            AppDelegate.log("Spotlight appeared; closing the HUD")
            hide(restoringFocus: false)
            return
        }

        guard SpotlightDetector.windowIsVisible() else {
            spotlightConfirmations = 0
            return
        }
        spotlightConfirmations += 1
        guard spotlightConfirmations >= 2 else { return }
        spotlightConfirmations = 0
        AppDelegate.log("Spotlight window visible; closing the HUD")
        hide(restoringFocus: false)
    }
}
