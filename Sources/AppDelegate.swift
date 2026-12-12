import AppKit

/// Menu-bar shell: the status item toggles the HUD on left click, shows the
/// classic menu on right click, and owns the global hot key plus Archicad's
/// global search remap.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let hud = HUDController(demoRows: LaunchOptions.demoRows)
    private var statusItem: NSStatusItem?
    private var hotKey: GlobalHotKey?
    private var keyTapTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        hud.onShowMenu = { [weak self] in self?.showStatusMenu() }
        installStatusItem()
        registerHotKey()
        startSearchKeyTap()

        if let mode = LaunchOptions.showMode {
            hud.show(mode: mode)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        keyTapTimer?.invalidate()
        SearchKeyTap.shared.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    // MARK: - Hot key

    private func registerHotKey() {
        hotKey = GlobalHotKey(combo: Settings.shared.launcher) { [weak self] in
            self?.hud.toggle()
        }
    }

    private func startSearchKeyTap() {
        if !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            AXIsProcessTrustedWithOptions(options)
        }
        if AXIsProcessTrusted() {
            SearchKeyTap.shared.start()
        }
        // The tap can only start once Accessibility is granted; re-check so it
        // comes up without a relaunch.
        keyTapTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
            if AXIsProcessTrusted() && !SearchKeyTap.shared.isRunning {
                SearchKeyTap.shared.start()
            }
        }
    }

    // MARK: - Status item

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let configuration = NSImage.SymbolConfiguration(pointSize: 18, weight: .medium)
            let image = NSImage(systemSymbolName: "square.stack.3d.up.fill",
                                accessibilityDescription: "Apoché")?
                .withSymbolConfiguration(configuration)
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Apoché"
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let rightClick = event?.type == .rightMouseUp
            || event?.modifierFlags.contains(.control) == true
        if rightClick {
            showStatusMenu()
        } else {
            hud.toggle()
        }
    }

    // MARK: - Menu

    private func showStatusMenu() {
        let menu = buildStatusMenu()
        guard let button = statusItem?.button else {
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            return
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 5), in: button)
    }

    private func buildStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let instances = LaunchOptions.demoRows.map(HUDModel.demoInstances) ?? Archicad.instances()
        if instances.isEmpty {
            let empty = NSMenuItem(title: "No running Archicad instance", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for instance in instances {
                let item = NSMenuItem(title: instance.project,
                                      action: #selector(switchToMenuItem(_:)),
                                      keyEquivalent: "")
                item.target = self
                item.representedObject = InstanceBox(instance)
                let view = InstanceMenuItemView(instance: instance, width: 430)
                view.menuItem = item
                item.view = view
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        addModeItem(.bookmarks, to: menu)
        addModeItem(.paths, to: menu)
        addModeItem(.copies, to: menu)

        menu.addItem(.separator())
        let permissions = NSMenuItem(title: "Permissions\u{2026}",
                                     action: #selector(openAccessibilitySettings),
                                     keyEquivalent: "")
        permissions.target = self
        menu.addItem(permissions)

        let quit = NSMenuItem(title: "Quit Apoché", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        return menu
    }

    private func addModeItem(_ mode: HUDModel.Mode, to menu: NSMenu) {
        let item = NSMenuItem(title: mode.title,
                              action: #selector(showModeMenuItem(_:)),
                              keyEquivalent: "")
        item.target = self
        item.representedObject = mode.rawValue
        menu.addItem(item)
    }

    @objc private func switchToMenuItem(_ sender: NSMenuItem) {
        guard let instance = (sender.representedObject as? InstanceBox)?.instance else { return }
        Archicad.activate(pid: instance.pid)
    }

    @objc private func showModeMenuItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = HUDModel.Mode(rawValue: raw) else { return }
        hud.show(mode: mode)
    }

    @objc private func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

private final class InstanceBox: NSObject {
    let instance: ACInstance
    init(_ instance: ACInstance) { self.instance = instance }
}

/// Menu row with a project name and a small grey second line (workspace · PID ·
/// RAM); native menu items cannot render two lines.
private final class InstanceMenuItemView: NSView {
    private let instance: ACInstance

    weak var menuItem: NSMenuItem?
    private var hovered = false
    private var systemHighlighted = false
    private var pollTimer: Timer?

    init(instance: ACInstance, width: CGFloat) {
        self.instance = instance
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 40))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pollTimer?.invalidate()
        pollTimer = nil
        guard window != nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, let item = self.menuItem else { return }
            if item.isHighlighted != self.systemHighlighted {
                self.systemHighlighted = item.isHighlighted
                self.needsDisplay = true
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseEnteredAndExited, .activeAlways],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let item = menuItem, let action = item.action else { return }
        item.menu?.cancelTracking()
        DispatchQueue.main.async {
            NSApp.sendAction(action, to: item.target, from: item)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let selected = hovered || systemHighlighted
        if selected {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 5, yRadius: 5).fill()
        }

        let titleColor = selected ? NSColor.selectedMenuItemTextColor : .labelColor
        let subtitleColor = selected
            ? NSColor.selectedMenuItemTextColor.withAlphaComponent(0.75)
            : .secondaryLabelColor

        if instance.isActive {
            let dot = NSBezierPath(ovalIn: NSRect(x: 8, y: 26, width: 7, height: 7))
            (selected ? NSColor.selectedMenuItemTextColor : .controlAccentColor).setFill()
            dot.fill()
        }

        let textX: CGFloat = 24
        let textWidth = bounds.width - textX - 12

        let titleStyle = NSMutableParagraphStyle()
        titleStyle.lineBreakMode = .byTruncatingMiddle
        (instance.project as NSString).draw(
            in: NSRect(x: textX, y: 19, width: textWidth, height: 17),
            withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .regular),
                             .foregroundColor: titleColor,
                             .paragraphStyle: titleStyle])

        var pieces: [String] = []
        if !instance.workspace.isEmpty { pieces.append(instance.workspace) }
        pieces.append("PID \(instance.pid)")
        pieces.append(instance.memoryLabel)

        let subtitleStyle = NSMutableParagraphStyle()
        subtitleStyle.lineBreakMode = .byTruncatingTail
        (pieces.joined(separator: "  \u{00B7}  ") as NSString).draw(
            in: NSRect(x: textX, y: 4, width: textWidth, height: 14),
            withAttributes: [.font: NSFont.systemFont(ofSize: 10.5),
                             .foregroundColor: subtitleColor,
                             .paragraphStyle: subtitleStyle])
    }
}
