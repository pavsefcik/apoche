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
    private var spotlightTimer: Timer?
    private var spotlightConfirmations = 0

    init(demoRows: Int? = nil) {
        model = HUDModel(demoRows: demoRows)
        super.init()

        model.commitHandler = { [weak self] instance in
            guard let self else { return }
            self.hide(restoringFocus: false)
            Archicad.activate(pid: instance.pid)
        }
        model.modeHandler = { [weak self] _ in
            self?.resizePanel()
        }

        model.bookmarks.openHandler = { [weak self] bookmark in
            guard let self else { return }
            self.hide(restoringFocus: false)
            BookmarkCoordinator.shared.open(
                bookmark,
                onEdit: { [weak self] in self?.showEditor(bookmark) },
                onRemove: { BookmarkCoordinator.shared.removeBookmark(path: bookmark.path) }
            )
        }
        model.paths.openHandler = { [weak self] entry in
            self?.hide(restoringFocus: false)
            BookmarkOpener.open(path: entry.path)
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

    // MARK: Visibility

    func toggle() {
        isVisible ? hide(restoringFocus: true) : show()
    }

    func show(mode: HUDModel.Mode? = nil) {
        if isVisible {
            if let mode { model.selectMode(mode, force: true) }
            return
        }

        previousApp = NSWorkspace.shared.frontmostApplication
        if let mode, mode != model.mode {
            model.selectMode(mode, force: true)
        } else {
            model.reload()
        }

        let panel = ensurePanel()
        panel.setFrame(centredFrame(size: targetSize), display: false)
        isVisible = true
        SearchKeyTap.shared.suspended = true
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()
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

    /// `--press`: runs key tokens through the same policy the event monitor
    /// uses, so scripts can exercise mode letters, ⌥-letters and Escape on a
    /// machine where synthetic OS keyboard events are not permitted.
    func performTestKeys(_ tokens: [String]) {
        for (index, token) in tokens.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 * Double(index + 1)) { [weak self] in
                self?.performTestKey(token)
            }
        }
    }

    private func performTestKey(_ token: String) {
        if token == "menu" {
            AppDelegate.shared?.showStatusMenu()
            return
        }

        let option = token.hasPrefix("opt-")
        let name = option ? String(token.dropFirst(4)) : token

        let keyCode: UInt16
        let characters: String
        switch name {
        case "a": keyCode = 0; characters = "a"
        case "s": keyCode = 1; characters = "s"
        case "c": keyCode = 8; characters = "c"
        case "b": keyCode = 11; characters = "b"
        case "p": keyCode = 35; characters = "p"
        case "j": keyCode = 38; characters = "j"
        case "k": keyCode = 40; characters = "k"
        case "r": keyCode = 15; characters = "r"
        case "1": keyCode = 18; characters = "1"
        case "2": keyCode = 19; characters = "2"
        case "3": keyCode = 20; characters = "3"
        case "4": keyCode = 21; characters = "4"
        case "5": keyCode = 23; characters = "5"
        case "6": keyCode = 22; characters = "6"
        case "7": keyCode = 26; characters = "7"
        case "8": keyCode = 28; characters = "8"
        case "9": keyCode = 25; characters = "9"
        case "esc": keyCode = 53; characters = "\u{1B}"
        case "return": keyCode = 36; characters = "\r"
        case "up": keyCode = 126; characters = "\u{F700}"
        case "down": keyCode = 125; characters = "\u{F701}"
        default: return
        }

        guard let panel else { return }
        let flags: NSEvent.ModifierFlags = option ? [.option] : []
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ) else { return }

        if !handleKeyDown(event) {
            // The inline form owns this key; put it on the event queue so the
            // form's default button / text field behaves as with a real press.
            NSApp.postEvent(event, atStart: false)
        }
    }

    // MARK: Panel

    private var targetSize: NSSize {
        NSSize(width: model.panelWidth, height: model.panelHeight)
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
            onShowSettings: { [weak self] in self?.onShowSettings?() },
            onSaveBookmark: { [weak self] in self?.model.saveBookmark() },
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

    private func resizePanel() {
        guard let panel else { return }
        let frame = centredFrame(size: targetSize)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(frame, display: true)
        }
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

    /// Returns true when the key was consumed by the HUD.
    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard isVisible, let panel, event.window === panel || event.windowNumber == panel.windowNumber else { return false }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let optionCommand = flags.contains(.option) && !flags.contains(.command) && !flags.contains(.control)
        let plain = flags.isDisjoint(with: [.command, .control, .option])

        // Escape steps one level up: editor, delete mode, non-empty filter,
        // then the panel itself.
        if event.keyCode == 53 {
            stepBack()
            return true
        }

        // The inline form owns its keys: Tab moves between fields, Return
        // presses the default button, the arrows move the caret. Only the
        // ⌥-letter commands work while it is open.
        if model.isEditingBookmark {
            if optionCommand, let mode = mode(for: event) {
                model.bookmarks.dismissEditor()
                model.selectMode(mode, force: true)
                return true
            }
            if optionCommand,
               event.charactersIgnoringModifiers?.lowercased() == "s" {
                // ⌥S is a command in every state: leave the form and start the
                // Save as Bookmark flow for the face underneath.
                model.bookmarks.dismissEditor()
                model.saveBookmark()
                return true
            }
            return false
        }

        if let characters = event.charactersIgnoringModifiers?.lowercased(), characters.count == 1 {
            if optionCommand {
                if let mode = mode(for: characters) {
                    model.selectMode(mode, force: true)
                    return true
                }
                if characters == "s" {
                    model.saveBookmark()
                    return true
                }
            }

            if plain {
                let searchEmpty = !model.hasSearchText
                if let mode = mode(for: characters), searchEmpty {
                    model.selectMode(mode, force: true)
                    return true
                }
                if characters == "s", searchEmpty {
                    model.saveBookmark()
                    return true
                }
                if searchEmpty {
                    switch characters {
                    case "j":
                        model.moveSelection(1)
                        return true
                    case "k":
                        model.moveSelection(-1)
                        return true
                    case "r":
                        reloadCurrentFace()
                        return true
                    default:
                        break
                    }
                    if let digit = Int(characters), (1...9).contains(digit) {
                        model.selectAndCommit(digit - 1)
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
            model.commitSelection()
            return true
        default:
            return false
        }
    }

    private func mode(for event: NSEvent) -> HUDModel.Mode? {
        guard let characters = event.charactersIgnoringModifiers?.lowercased() else { return nil }
        return mode(for: characters)
    }

    private func mode(for character: String) -> HUDModel.Mode? {
        switch character {
        case "a": return .archicad
        case "b": return .bookmarks
        case "p": return .paths
        case "c": return .copies
        default: return nil
        }
    }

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
