import AppKit
import SwiftUI

/// Owns the single HUD panel: summoning, sizing, focus handoff, dismissal and
/// the keyboard policy. There is exactly one `HUDPanel` instance for the whole
/// app; every face is content inside it.
final class HUDController: NSObject {
    let model: HUDModel

    /// Menu shown by the header's gear button. The app delegate supplies the
    /// same menu the status item's right click shows.
    var onShowMenu: (() -> Void)?

    private var panel: HUDPanel?
    private(set) var isVisible = false
    private var memoryTimer: Timer?
    private var previousApp: NSRunningApplication?
    private var globalMouseMonitor: Any?
    private var activationObserver: NSObjectProtocol?

    init(demoRows: Int? = nil) {
        model = HUDModel(demoRows: demoRows)
        super.init()

        model.commitHandler = { [weak self] instance in
            guard let self else { return }
            self.hide(restoringFocus: true)
            Archicad.activate(pid: instance.pid)
        }
        model.modeHandler = { [weak self] _ in
            self?.resizePanel()
        }
    }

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
        startMemoryTimer()
        installDismissObservers()
    }

    /// `restoringFocus` is false when the user themselves moved to another app
    /// (click-away, app switch): focus must stay there.
    func hide(restoringFocus: Bool) {
        guard isVisible else { return }
        isVisible = false
        memoryTimer?.invalidate()
        memoryTimer = nil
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
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.model.refreshMemory()
        }
        RunLoop.main.add(timer, forMode: .common)
        memoryTimer = timer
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

        let root = HUDView(model: model,
                           onShowMenu: { [weak self] in self?.onShowMenu?() },
                           onSaveBookmark: { [weak self] in self?.handle(.saveBookmark) })
        let hosting = NSHostingView(rootView: root)
        hosting.frame = panel.contentView?.bounds ?? .zero
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        panel.keyHandler = { [weak self] key in
            self?.handle(key)
        }

        self.panel = panel
        return panel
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

    // MARK: Key policy

    private func handle(_ key: HUDKey) {
        switch key {
        case .up:
            model.move(-1)
        case .down:
            model.move(1)
        case .first:
            model.select(0)
        case .last:
            model.select(max(model.instances.count - 1, 0))
        case .commit:
            model.commit()
        case .cancel:
            hide(restoringFocus: true)
        case .reload:
            model.reload()
            resizePanel()
        case .number(let index):
            model.select(index)
            model.commit()
        case .mode(let mode):
            model.selectMode(mode)
        case .saveBookmark:
            // The inline bookmark editor arrives with the bookmark face; until
            // then the key is acknowledged instead of silently doing nothing.
            NSSound.beep()
        }
    }

    // MARK: Dismissal

    private func installDismissObservers() {
        removeDismissObservers()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.hide(restoringFocus: false) }
        }

        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self, self.isVisible else { return }
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            else { return }
            if app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                self.hide(restoringFocus: false)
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
}
