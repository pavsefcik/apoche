import Cocoa
import FinderSync

/// Skeleton Finder Sync extension. The full context menu (New File, Copy Path,
/// Paste Path, Merge All Windows, Connect to Server) is ported in a later stage;
/// the plumbing Finder needs to load and register the extension is already here.
final class FinderSync: FIFinderSync {
    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [
            URL(fileURLWithPath: "/", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser,
        ]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let menu = NSMenu(title: "Apoché")
        menu.autoenablesItems = false

        let item = NSMenuItem(title: "Apoché: New File…", action: #selector(newFile(_:)), keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: "doc.badge.plus", accessibilityDescription: nil)
        menu.addItem(item)
        return menu
    }

    @objc private func newFile(_ sender: AnyObject?) {
        NSSound.beep()
    }
}
