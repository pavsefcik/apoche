import AppKit

/// The app lives in the menu bar only; the HUD panel and its faces arrive in
/// later stages. Until then both mouse buttons show the menu so the status item
/// behaves like a real affordance rather than doing nothing.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installStatusItem()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = item.button else {
            statusItem = item
            return
        }

        let image = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: "Apoché")
        image?.isTemplate = true
        button.image = image
        button.toolTip = "Apoché"
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        statusItem = item
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        showMenu(from: sender)
    }

    private func showMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let placeholder = NSMenuItem(title: "Apoché HUD arrives in the next stage", action: nil, keyEquivalent: "")
        placeholder.isEnabled = false
        menu.addItem(placeholder)
        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit Apoché", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 5), in: button)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
