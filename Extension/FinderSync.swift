import Cocoa
import FinderSync

/// The Finder Sync extension. It contributes the “Apoché” submenu, copies
/// paths itself and hands everything that needs a non-sandboxed process to the
/// main app over the URL scheme (plus a distributed notification for Add
/// Bookmark, so an already-running app reacts instantly).
final class FinderSync: FIFinderSync {
    /// The menu Finder asked for. New File’s action runs after the menu has
    /// closed, and only an item right-click may use the selection as the
    /// folder — a container right-click can also report the container itself
    /// as “selected”, whose parent would be the folder above it.
    private var lastMenuKind: FIMenuKind = .toolbarItemMenu

    private enum Command: String {
        case pastePath = "paste-path"
        case addBookmark = "add-bookmark"
        case recordHistory = "record-history"
        case mergeWindows = "merge-windows"
        case newFile = "new-file"
    }

    private static let appURLScheme = "apoche"

    override init() {
        super.init()

        ShortcutConfig.startObservingChanges()
        updateMonitoredDirectories()

        // Drives come and go while Finder is running (SMB shares, USB sticks,
        // disk images), and each one is its own root as far as Finder is
        // concerned, so the list has to be refreshed on every mount and unmount.
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self,
            selector: #selector(volumesChanged(_:)),
            name: NSWorkspace.didMountNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(volumesChanged(_:)),
            name: NSWorkspace.didUnmountNotification,
            object: nil
        )
    }

    @objc private func volumesChanged(_ notification: Notification) {
        updateMonitoredDirectories()
    }

    /// Finder only offers a Finder Sync extension's menu inside the folders it
    /// was told about. `/` is just the startup disk, so every mounted volume has
    /// to be listed separately — network shares such as `/Volumes/p-server`
    /// included.
    private func updateMonitoredDirectories() {
        var directories: Set<URL> = [URL(fileURLWithPath: "/", isDirectory: true)]
        directories.insert(FileManager.default.homeDirectoryForCurrentUser)

        if let volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: nil,
            options: [.skipHiddenVolumes]
        ) {
            directories.formUnion(volumes)
        }

        FIFinderSyncController.default().directoryURLs = directories

        NSLog("Apoché: monitoring \(directories.map(\.path).sorted().joined(separator: ", "))")
    }

    // MARK: - Menu

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        lastMenuKind = menuKind

        let root = NSMenu(title: FinderMenu.title)
        root.autoenablesItems = false

        let parent = NSMenuItem(title: FinderMenu.title, action: nil, keyEquivalent: "")
        parent.image = appIcon()

        let submenu = NSMenu(title: FinderMenu.title)
        submenu.autoenablesItems = false
        let shortcuts = ShortcutConfig.load()

        add(submenu, descriptor: FinderMenu.copyPath, shortcut: shortcuts.copyPath)
        // Go to Path and Merge All Finders have no registered shortcut any more;
        // showing one here would promise a key that only works inside the HUD.
        add(submenu, descriptor: FinderMenu.pastePath)
        submenu.addItem(.separator())
        add(submenu, descriptor: FinderMenu.addBookmark)
        add(submenu, descriptor: FinderMenu.mergeWindows)
        addNewFile(to: submenu)

        parent.submenu = submenu
        root.addItem(parent)
        return root
    }

    private func add(
        _ menu: NSMenu,
        descriptor: FinderMenuItem,
        shortcut: Shortcut? = nil
    ) {
        let item = NSMenuItem(
            title: L(descriptor.title),
            action: selector(for: descriptor.action),
            keyEquivalent: shortcut?.key.lowercased() ?? ""
        )
        item.target = self
        item.tag = descriptor.tag
        item.image = NSImage(systemSymbolName: descriptor.symbol, accessibilityDescription: nil)
        if let shortcut {
            item.keyEquivalentModifierMask = shortcut.eventModifiers
        }
        menu.addItem(item)
    }

    /// Same four formats as the menu-bar menu; the actual writing happens in
    /// the main app, because a Finder extension is sandboxed.
    private func addNewFile(to menu: NSMenu) {
        let descriptor = FinderMenu.newFile
        let parent = NSMenuItem(
            title: L(descriptor.title),
            action: nil,
            keyEquivalent: ""
        )
        parent.image = NSImage(systemSymbolName: descriptor.symbol, accessibilityDescription: nil)

        let submenu = NSMenu(title: L(descriptor.title))
        submenu.autoenablesItems = false
        for child in descriptor.children {
            let item = NSMenuItem(
                title: L(child.title),
                action: #selector(newFile(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = child.tag
            item.image = NSImage(systemSymbolName: child.symbol, accessibilityDescription: nil)
            submenu.addItem(item)
        }

        parent.submenu = submenu
        menu.addItem(parent)
    }

    private func selector(for action: FinderMenuAction) -> Selector {
        switch action {
        case .copyPath: return #selector(copyPath(_:))
        case .pastePath: return #selector(pastePath(_:))
        case .addBookmark: return #selector(addBookmark(_:))
        case .mergeWindows: return #selector(mergeWindows(_:))
        case .newFile: return #selector(newFile(_:))
        }
    }

    // MARK: - Actions

    @objc private func copyPath(_ sender: AnyObject?) {
        let urls = targets()
        guard !urls.isEmpty else {
            NSSound.beep()
            return
        }

        let paths = urls.map(Self.displayPath)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(paths.joined(separator: "\n"), forType: .string)

        if let data = Self.encodePaths(paths) {
            send(.recordHistory, data: data, activates: false)
        }
    }

    @objc private func pastePath(_ sender: AnyObject?) {
        send(.pastePath)
    }

    @objc private func mergeWindows(_ sender: AnyObject?) {
        send(.mergeWindows)
    }

    @objc private func newFile(_ sender: NSMenuItem) {
        let types = NewFileType.allCases
        guard sender.tag >= 0, sender.tag < types.count,
              let directory = newFileDirectory(),
              let data = Self.encodePaths([Self.displayPath(for: directory)]) else {
            NSSound.beep()
            return
        }
        send(.newFile, data: data, type: types[sender.tag].fileExtension)
    }

    /// The folder the new file belongs in: the container of a right-clicked
    /// item, or the container menu’s own folder — which is `~/Desktop` when the
    /// desktop is what was right-clicked.
    private func newFileDirectory() -> URL? {
        let controller = FIFinderSyncController.default()
        let selected = controller.selectedItemURLs() ?? []
        let targeted = controller.targetedURL()

        let directory: URL?
        if lastMenuKind == .contextualMenuForItems, let first = selected.first {
            directory = first.deletingLastPathComponent()
        } else {
            directory = targeted
        }

        NSLog(
            "Apoché: new file kind=\(lastMenuKind) selected=\(selected.map(\.path)) "
                + "targeted=\(targeted?.path ?? "-") -> \(directory?.path ?? "-")"
        )
        return directory
    }

    @objc private func addBookmark(_ sender: AnyObject?) {
        let paths = clickedTargets().map(Self.displayPath)
        guard !paths.isEmpty, let data = Self.encodePaths(paths) else {
            NSSound.beep()
            return
        }

        // The URL scheme is how a cold app launch receives the paths. When the
        // app is already running, the distributed notification gets there
        // instantly and does not depend on the Apple-event handler staying
        // installed.
        DistributedNotificationCenter.default().postNotificationName(
            AddBookmarkNotification.name,
            object: nil,
            userInfo: ["data": data],
            deliverImmediately: true
        )
        send(.addBookmark, data: data)
    }

    private func send(
        _ command: Command,
        data: String? = nil,
        type: String? = nil,
        activates: Bool = true
    ) {
        var components = URLComponents()
        components.scheme = Self.appURLScheme
        components.host = command.rawValue

        var queryItems: [URLQueryItem] = []
        if let data {
            queryItems.append(URLQueryItem(name: "data", value: data))
        }
        if let type {
            queryItems.append(URLQueryItem(name: "type", value: type))
        }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }

        guard let url = components.url else { return }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activates
        NSWorkspace.shared.open(url, configuration: configuration, completionHandler: nil)
    }

    // MARK: - Helpers

    private static func encodePaths(_ paths: [String]) -> String? {
        guard let data = try? JSONEncoder().encode(paths) else { return nil }
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// `path` on a directory URL keeps a trailing slash; Finder's ⌥⌘C does not.
    private static func displayPath(for url: URL) -> String {
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    /// The item(s) the user acted on. Selection, not `targetedURL()`, is the
    /// truth for a right-click on an item: Finder selects the item before
    /// showing the menu.
    private func clickedTargets() -> [URL] {
        let controller = FIFinderSyncController.default()
        let selected = controller.selectedItemURLs() ?? []

        if !selected.isEmpty { return selected }
        if let targeted = controller.targetedURL() { return [targeted] }
        return []
    }

    private func targets() -> [URL] {
        let controller = FIFinderSyncController.default()

        if let selected = controller.selectedItemURLs(), !selected.isEmpty {
            return selected
        }
        if let targeted = controller.targetedURL() {
            return [targeted]
        }
        return []
    }

    /// The stack glyph, like the menu-bar item and the app icon.
    private func appIcon() -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        let image = NSImage(
            systemSymbolName: "square.stack.3d.up.fill",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(configuration)
        image?.isTemplate = true
        return image
    }
}
