import AppKit

/// Menu-bar shell: the status item toggles the HUD on left click, shows the
/// classic menu on right click, and owns the global hot key, Archicad's global
/// search remap and the one-time startup migration.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    nonisolated static let urlScheme = "apoche"
    static weak var shared: AppDelegate?

    private let hud = HUDController(demoRows: LaunchOptions.demoRows)
    private let onboarding = OnboardingWindowController()
    private let settingsWindow = SettingsWindowController()
    private var statusItem: NSStatusItem?
    private var hotKey: GlobalHotKey?
    private var copyPathHotKey: GlobalHotKey?
    private var keyTapTimer: Timer?
    private var launchComplete = false
    private var pendingURLs: [String] = []

    override init() {
        super.init()
        Self.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        StartupMigration.runIfNeeded()

        NSApp.setActivationPolicy(.accessory)

        hud.onShowSettings = { [weak self] in self?.openSettings() }
        BookmarkCoordinator.shared.hud = hud
        BookmarkCoordinator.shared.start()
        PasteboardWatcher.shared.start()

        installURLEventHandler()
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleAddBookmarkNotification(_:)),
            name: AddBookmarkNotification.name,
            object: nil
        )
        installStatusItem()
        registerHotKey()
        registerFinderHotKey()
        startSearchKeyTap()

        launchComplete = true
        for raw in pendingURLs {
            handleURLString(raw)
        }
        pendingURLs.removeAll()

        if let mode = LaunchOptions.showMode {
            hud.show(mode: mode)
            if let query = LaunchOptions.testQuery {
                hud.applySearchQuery(query)
            }
            if !LaunchOptions.testKeys.isEmpty {
                hud.performTestKeys(LaunchOptions.testKeys)
            }
        } else if !LaunchOptions.suppressOnboarding, !OnboardingState.isComplete {
            onboarding.show()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        keyTapTimer?.invalidate()
        SearchKeyTap.shared.stop()
        DistributedNotificationCenter.default().removeObserver(self)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    // MARK: - Finder extension handoff

    /// URL events can arrive before `applicationDidFinishLaunching` (cold launch
    /// from Finder). Registering in `willFinish` and queueing until the stores
    /// are loaded keeps those events instead of dropping them.
    func applicationWillFinishLaunching(_ notification: Notification) {
        installURLEventHandler()
    }

    private func installURLEventHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc private func handleAddBookmarkNotification(_ notification: Notification) {
        guard let value = notification.userInfo?["data"] as? String,
              let paths = PathPayload.decode(value) else {
            return
        }
        BookmarkCoordinator.shared.handleAdd(paths: paths)
    }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor,
                                         withReplyEvent reply: NSAppleEventDescriptor) {
        let raw = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue ?? "<none>"
        guard launchComplete else {
            pendingURLs.append(raw)
            return
        }
        handleURLString(raw)
    }

    private func handleURLString(_ raw: String) {
        guard let url = URL(string: raw),
              url.scheme == Self.urlScheme,
              let host = url.host else {
            Self.log("unhandled url \(raw)")
            return
        }

        if let command = BookmarkCommand(rawValue: host) {
            handleBookmarkCommand(command, url: url)
            return
        }

        if host == "new-file" {
            handleNewFile(url: url)
            return
        }

        guard let action = FinderAction(rawValue: host) else {
            Self.log("unhandled url \(raw)")
            return
        }
        Self.log("handling url \(raw)")
        FinderActuator.perform(action)
    }

    private func handleBookmarkCommand(_ command: BookmarkCommand, url: URL) {
        switch command {
        case .searchBookmarks:
            if let paths = paths(from: url) {
                BookmarkCoordinator.shared.rememberLastPath(paths)
            }
            BookmarkCoordinator.shared.showSearch()

        case .openHistory:
            if let paths = paths(from: url) {
                BookmarkCoordinator.shared.rememberLastPath(paths)
            }
            BookmarkCoordinator.shared.showHistory()

        case .recordHistory:
            if let paths = paths(from: url) {
                BookmarkCoordinator.shared.recordHistory(paths: paths)
            }

        case .addBookmark:
            guard let paths = paths(from: url) else {
                NSSound.beep()
                return
            }
            BookmarkCoordinator.shared.handleAdd(paths: paths)
        }
    }

    private func paths(from url: URL) -> [String]? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let value = components.queryItems?.first(where: { $0.name == "data" })?.value,
              let paths = PathPayload.decode(value) else {
            return nil
        }
        return paths
    }

    /// The Finder extension cannot write files itself (it is sandboxed), so it
    /// sends the folder it right-clicked plus the chosen extension.
    private func handleNewFile(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let typeValue = components.queryItems?.first(where: { $0.name == "type" })?.value,
              let type = NewFileType(fileExtension: typeValue),
              let path = paths(from: url)?.first else {
            Self.log("new file url rejected: \(url.absoluteString)")
            NSSound.beep()
            return
        }

        Self.log("new file: type=\(type.fileExtension) directory=\(path)")
        NewFileCreator.create(
            type,
            in: URL(fileURLWithPath: path, isDirectory: true)
        )
    }

    // MARK: - Logging

    nonisolated static func dataDirectoryURL() -> URL {
        AppPaths.supportDirectory
    }

    static func log(_ message: String) {
        NSLog("Apoché: \(message)")
        recordEvent("· \(message)")
    }

    static func recordEvent(_ event: String) {
        appendLogLine(event, to: "event-log.txt")
    }

    static func recordDismissal(_ reason: String) {
        NSLog("Apoché: closePanel: \(reason)")
        recordEvent("closed: \(reason)")
    }

    /// Appends one timestamped line to a log in the data directory, trimmed to
    /// the last 200 lines so it cannot grow without bound.
    nonisolated static func appendLogLine(_ event: String, to fileName: String) {
        let directory = dataDirectoryURL()
        let file = directory.appendingPathComponent(fileName)
        let stamp = ISO8601DateFormatter().string(from: Date())

        var lines = (try? String(contentsOf: file, encoding: .utf8))?
            .split(separator: "\n")
            .map(String.init) ?? []
        lines.append("\(stamp)  \(event)")
        if lines.count > 200 {
            lines.removeFirst(lines.count - 200)
        }

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? (lines.joined(separator: "\n") + "\n")
            .write(to: file, atomically: true, encoding: .utf8)
    }

    // MARK: - Hot key

    private func registerHotKey() {
        hotKey = GlobalHotKey(combo: Settings.shared.launcher) { [weak self] in
            self?.hud.toggle()
        }
    }

    /// Re-registers the global combinations after Settings changed one. Carbon
    /// has no "change" call: the old hot key must be released first.
    func reloadHotKeys() {
        hotKey = nil
        copyPathHotKey = nil
        registerHotKey()
        registerFinderHotKey()
        Self.log("hot keys reloaded: HUD \(Settings.shared.launcher.display), Copy Path \(ShortcutSettings.copyPath.display)")
    }

    /// While a recorder is listening, the registered combinations must not fire
    /// for the keys being pressed.
    func suspendHotKeys() {
        hotKey = nil
        copyPathHotKey = nil
    }

    func resumeHotKeys() {
        registerHotKey()
        registerFinderHotKey()
    }

    /// Copy Path: the one Finder command Apoché still owns a global combination
    /// for. Fixed, not user-editable — Settings records only the HUD launcher.
    private func registerFinderHotKey() {
        let combo = KeyCombo(
            keyCode: ShortcutSettings.copyPath.keyCode,
            carbonModifiers: ShortcutSettings.copyPath.modifiers
        )
        copyPathHotKey = GlobalHotKey(combo: combo) {
            Task { @MainActor in FinderActuator.perform(.copyPath) }
        }
        if copyPathHotKey?.isRegistered == false {
            Self.log("Copy Path \(ShortcutSettings.copyPath.display) is already taken by another app")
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
            // ArchiHUD's status item: the plain template symbol, sized by the
            // menu bar itself. A pointSize override made it visibly too big.
            let image = NSImage(systemSymbolName: "square.stack.3d.up.fill",
                                accessibilityDescription: "Apoché")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Apoché"
        }

        // A real NSStatusItem menu rather than `popUp(positioning:at:in:)`: the
        // manual popUp made macOS draw its menu chrome into the row the first
        // item occupies, so "Open the HUD" arrived as a bare chevron.
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
    }

    /// Called for every presentation, so the first item always says what the
    /// click will do and only the four items exist.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let toggle = NSMenuItem(title: hud.isVisible ? "Hide the HUD" : "Open the HUD",
                                action: #selector(toggleHUD),
                                keyEquivalent: "a")
        toggle.keyEquivalentModifierMask = [.option, .command]
        toggle.target = self
        menu.addItem(toggle)

        menu.addItem(.separator())

        let settings = NSMenuItem(title: "Settings\u{2026}", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let updates = NSMenuItem(title: "Check for Updates\u{2026}",
                                 action: #selector(checkForUpdates),
                                 keyEquivalent: "")
        updates.target = self
        menu.addItem(updates)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit Apoché", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    // MARK: - Menu

    /// QA hook (`--press menu`): opens the status menu the way a click does.
    func showStatusMenu() {
        statusItem?.button?.performClick(nil)
    }

    @objc private func toggleHUD() {
        hud.toggle()
    }

    @objc private func checkForUpdates() {
        UpdateCheck.shared.run()
    }

    /// Entry point for FinderAction.openSettings.
    func showSettings() {
        openSettings()
    }

    @objc private func openSettings() {
        settingsWindow.show(
            onShowOnboarding: { [weak self] in self?.onboarding.show() },
            onSettingsChanged: { [weak self] in self?.hud.applySettings() },
            onShowBookmarks: { [weak self] in self?.hud.show(mode: .bookmarks) }
        )
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

/// Commands the Finder extension and the URL scheme can ask the app for.
enum BookmarkCommand: String {
    case addBookmark = "add-bookmark"
    case openHistory = "open-history"
    case searchBookmarks = "search-bookmarks"
    case recordHistory = "record-history"
}
