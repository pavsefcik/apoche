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
    private var flagsMonitor: Any?
    private var commandRevealTimer: Timer?
    private var globalMouseMonitor: Any?
    private var activationObserver: NSObjectProtocol?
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
        model.paths.openHandler = { [weak self] entry, mode in
            self?.hide(restoringFocus: false)
            BookmarkOpener.open(path: entry.path, mode: mode)
        }
        model.paths.bookmarkHandler = { [weak self] entry in
            self?.showBookmarkEditor(initialPath: entry.path)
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
        panel.setFrame(centredFrame(size: targetSize), display: false)
        panel.contentView?.layoutSubtreeIfNeeded()
        isVisible = true
        SearchKeyTap.shared.suspended = true
        model.setCommandHeld(false)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // Command mode: the list has the keys until space (or ⌘F) arms the
        // search field. The content view — not `nil` — so the panel keeps a
        // responder chain and stays key.
        panel.makeFirstResponder(panel.contentView)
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
        model.setCommandHeld(false)
        memoryTimer?.invalidate()
        memoryTimer = nil
        stopSpotlightWatch()
        removeKeyMonitor()
        removeDismissObservers()
        panel?.orderOut(nil)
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

    /// `--press`/self-test helper: wipe the visible filter and leave search
    /// mode, the way `esc` would from an empty field.
    func resetSearchForTests() {
        model.applySearchQuery("")
        disarmSearch()
    }

    /// Self-test hook: is the filter armed, and what has it collected?
    func searchState() -> (armed: Bool, text: String) {
        (isSearching, model.searchText)
    }

    /// `--press`: runs key tokens through the same policy the event monitor
    /// uses, so scripts can exercise faces and commands on a machine where
    /// synthetic OS keyboard events are not permitted.
    ///
    /// Tokens are modifier-prefixed key names: `cmd-2`, `cmd-shift-g`,
    /// `cmd-ctrl-m`, `cmd-opt-c`, `esc`, `up`, `down`, `return`, `menu`.
    func performTestKeys(_ tokens: [String]) {
        for (index, token) in tokens.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 * Double(index + 1)) { [weak self] in
                self?.performTestKey(token)
            }
        }
    }

    private static let testKeys: [String: (keyCode: UInt16, characters: String)] = [
        "a": (0, "a"), "s": (1, "s"), "c": (8, "c"), "b": (11, "b"), "p": (35, "p"),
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
            // The inline form (or the armed search field) owns this key: hand it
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
        panel.isMovableByWindowBackground = false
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
        panel.setFrame(centredFrame(size: targetSize), display: true)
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
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        flagsMonitor = nil
        cancelCommandReveal()
    }

    /// ⌘ held in the panel reveals the command forms in the footer. Only at
    /// rest: while the search field is typing, ⌘ belongs to the text field, and
    /// an open picker or editor owns the keyboard itself.
    ///
    /// The launcher itself is ⌘⌥A, so opening the panel leaves ⌘ held for a
    /// moment. Revealing the layer for that flicker reads as a glitch, so it
    /// waits a beat: a quick tap never shows it, a deliberate hold does.
    private static let commandRevealDelay: TimeInterval = 0.18

    private func handleFlagsChanged(_ event: NSEvent) {
        guard isVisible else { return }
        let command = event.modifierFlags.contains(.command)
        let showsCommands = command
            && !isSearching
            && !model.isPickingNewFile
            && !model.isEditingBookmark
        if showsCommands {
            if !model.commandHeld { scheduleCommandReveal() }
        } else {
            cancelCommandReveal()
            model.setCommandHeld(false)
        }
    }

    private func scheduleCommandReveal() {
        guard commandRevealTimer == nil else { return }
        let timer = Timer(timeInterval: Self.commandRevealDelay, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.revealCommandLayer() }
        }
        RunLoop.main.add(timer, forMode: .common)
        commandRevealTimer = timer
    }

    private func cancelCommandReveal() {
        commandRevealTimer?.invalidate()
        commandRevealTimer = nil
    }

    private func revealCommandLayer() {
        commandRevealTimer = nil
        // Re-read the physical key state rather than trusting the last event:
        // a release can arrive in a window we no longer watch.
        let stillHeld = CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand)
        let showsCommands = stillHeld
            && isVisible
            && !isSearching
            && !model.isPickingNewFile
            && !model.isEditingBookmark
        model.setCommandHeld(showsCommands)
    }

    /// True while the search field owns the keyboard. The panel is a *list*
    /// at rest and a search field only after space armed it, so a bare `a` can
    /// safely mean "Apps" and still be an `a` once you are typing.
    private var isSearching: Bool {
        guard let panel else { return false }
        return panel.firstResponder is NSTextView || panel.firstResponder is NSTextField
    }

    /// Returns true when the key was consumed by the HUD.
    ///
    /// Command mode (at rest): space arms the search field and types nothing,
    /// `A B P C S M N` are commands, `R` reloads the window list, `⌘1…⌘4`,
    /// `⇥` and `← →` switch face, `⌘,` opens Settings. Search mode: everything
    /// types, except `↩`, the arrows and `esc`.
    ///
    /// A consumed key is returned as `true`; a key let through reaches the
    /// responder chain, and an *unhandled* `keyDown` there is what AppKit
    /// answers with a beep. That beep is why arming is silent and why letters
    /// that are not commands are swallowed instead of armed: only space and
    /// `⌘F` put the caret in the filter.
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

        // The inline form owns its keys: Tab between fields, Return for the
        // default button, arrows for the caret.
        if model.isEditingBookmark { return false }

        // ⌘F is the standard way in, for anyone who does not know the leader.
        if command, !option, !control, event.keyCode == 3 {
            armSearch()
            return true
        }

        // ⇥ / ⇧⇥ switch face. At rest ← → do the same; inside the field they
        // still belong to the caret.
        if event.keyCode == 48, !command, !option {
            cycleMode(by: shift ? -1 : 1)
            return true
        }
        if !isSearching, !command, !control, !option, event.keyCode == 123 || event.keyCode == 124 {
            cycleMode(by: event.keyCode == 123 ? -1 : 1)
            return true
        }

        if command, !option, !control, let mode = mode(forNumberEvent: event) {
            model.selectMode(mode)
            return true
        }
        // ⌘1…⌘4 stay ours even when the face they name is empty (⌘1 with no
        // windows): swallow the combination rather than beeping at it.
        if command, !option, !control, isNumberRowEvent(event) {
            return true
        }

        // Space arms the field and is not typed: the leader is a key command,
        // not the first character of the filter (matching trims a space away
        // anyway, so typing it only ever showed up as a stray gap).
        if !isSearching, event.keyCode == 49, !command, !control, !option {
            armSearch()
            return true
        }

        // Finder's own combinations, listed in the footer for reference. The
        // HUD does not run them: consume the key so the panel stays silent
        // instead of beeping at a command that belongs to Finder.
        if command, !control, event.keyCode == 8, option, !shift { return true }   // ⌥⌘C
        if command, !control, event.keyCode == 5, shift, !option { return true }   // ⇧⌘G

        // Backspace: at rest it does nothing, in an empty field it leaves search
        // mode, with text the field edits itself. Never a second press to
        // disarm, never a beep for the key AppKit has nothing to delete for.
        // Handled before the letter table: backspace's own character is a
        // control character, so it would otherwise fall through as "not
        // printable" and be left to the responder chain — which beeps.
        if event.keyCode == 51, !command, !control, !option {
            guard isSearching else { return true }
            guard !model.hasSearchText else { return false }
            disarmSearch()
            return true
        }

        // The letter table only answers to letters and digits. Everything else
        // that is not printable has to fall through to the keyCode switch
        // below: arrows, Return, Home/End and the function keys all arrive with
        // a single `charactersIgnoringModifiers` character as well, and
        // returning early here is what left the arrows dead.
        if !isSearching, !command, !control, !option {
            if let characters = event.charactersIgnoringModifiers?.lowercased(), characters.count == 1 {
                switch characters {
                case "a": selectMode(.apps); return true
                case "b": selectMode(.bookmarks); return true
                case "p": selectMode(.paths); return true
                case "c": selectMode(.copies); return true
                // `S` belongs to the two faces that hold a path worth saving.
                // On Apps and Copy History the letter is just a letter.
                case "s" where model.canBookmarkSelection: model.saveBookmark(); return true
                case "m": FinderActuator.perform(.mergeWindows); return true
                // `N` asks for a format and creates the file in Finder's folder.
                case "n": model.beginNewFilePicker(); return true
                // `R` reloads the window list, and only that: the three list
                // faces track their stores live, so a reload there could only
                // throw the filter away.
                case "r" where model.mode == .apps: reloadCurrentFace(); return true
                case "1", "2", "3", "4", "5", "6", "7", "8", "9":
                    model.selectAndCommit(Int(characters)! - 1)
                    return true
                default:
                    // Only space and ⌘F arm the filter, so a letter that is not
                    // a command does nothing at rest. Swallow it — leaving it to
                    // the responder chain would only beep. Non-printable keys
                    // (arrows, Return, Home/End) fall through to the keyCode
                    // switch below.
                    if let typed = event.characters, Self.isPrintable(typed) {
                        return true
                    }
                }
            }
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

    /// Puts the caret in the active face's filter, which is also what turns a
    /// bare letter from a command back into a character.
    private func armSearch() {
        guard model.canSearch else { return }
        cancelCommandReveal()
        model.setCommandHeld(false)
        model.requestFocus()
    }

    /// Leaves search mode in one press: the field gives the keyboard back and
    /// the panel is a list again.
    private func disarmSearch() {
        model.endSearchMode()
        cancelCommandReveal()
        model.setCommandHeld(false)
        if let contentView = panel?.contentView {
            panel?.makeFirstResponder(contentView)
        }
    }

    /// Printable text, not a function key or a control character: those would
    /// turn into a stray glyph in the filter.
    private static func isPrintable(_ text: String) -> Bool {
        guard let scalar = text.unicodeScalars.first else { return false }
        if CharacterSet.controlCharacters.contains(scalar) { return false }
        // U+F700–U+F8FF is AppKit's own function-key range.
        return !(0xF700...0xF8FF).contains(scalar.value)
    }

    /// ⌘1–⌘4 on the number row, mapped to the face at that position.
    private func isNumberRowEvent(_ event: NSEvent) -> Bool {
        guard let characters = event.charactersIgnoringModifiers,
              let digit = Int(characters) else { return false }
        return (1...4).contains(digit)
    }

    private func mode(forNumberEvent event: NSEvent) -> HUDModel.Mode? {
        guard let characters = event.charactersIgnoringModifiers,
              let digit = Int(characters), (1...4).contains(digit) else { return nil }
        return HUDModel.Mode.allCases.first { $0.number == digit }
    }

    private func cycleMode(by delta: Int) {
        let modes = HUDModel.Mode.allCases
        guard let current = modes.firstIndex(of: model.mode) else { return }
        let next = modes[((current + delta) % modes.count + modes.count) % modes.count]
        model.selectMode(next)
    }

    /// Escape steps one level up, never two: form → delete mode → search text
    /// → search mode → panel.
    private func stepBack() {
        if model.isEditingBookmark {
            model.bookmarks.dismissEditor()
            model.requestFocus()
            return
        }
        if model.isDeleteMode {
            model.endDeleteMode()
            return
        }
        if model.hasSearchText {
            model.clearSearch()
            return
        }
        if isSearching {
            // Back to command mode. `disarmSearch` tells the SwiftUI field to
            // resign too, so it cannot grab the keyboard back on the next
            // layout pass — that is what used to need a second backspace.
            disarmSearch()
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
