import AppKit

/// Where a folder opened from a bookmark or from the copied-path history goes.
/// URLs are unaffected: the browser decides what a new page means.
enum OpenMode: String, CaseIterable, Identifiable {
    case newWindow
    case newTab

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newWindow: return L("New window")
        case .newTab: return L("New tab")
        }
    }

    /// The other container, for ⌥↩ and the context menus.
    var other: OpenMode {
        self == .newWindow ? .newTab : .newWindow
    }
}

enum OpenPreference {
    static let defaultsKey = "openFoldersInNewTabs"

    /// New window unless the user chose tabs in Settings.
    static var mode: OpenMode {
        OpenMode(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "")
            ?? .newWindow
    }

    static func set(_ mode: OpenMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: defaultsKey)
    }
}

@MainActor
enum BookmarkOpener {
    /// Returns whether something was actually opened. A missing path shows its
    /// recovery alert and reports `false`, so the caller does not count it as
    /// a use for ranking.
    @discardableResult
    static func open(
        _ bookmark: Bookmark,
        mode: OpenMode? = nil,
        onEdit: (() -> Void)? = nil,
        onRemove: (() -> Void)? = nil
    ) -> Bool {
        open(
            path: bookmark.path,
            title: bookmark.title,
            mode: mode,
            onEdit: onEdit,
            onRemove: onRemove
        )
    }

    @discardableResult
    static func open(
        path: String,
        title: String? = nil,
        mode: OpenMode? = nil,
        onEdit: (() -> Void)? = nil,
        onRemove: (() -> Void)? = nil
    ) -> Bool {
        if let url = URL(string: path),
           let scheme = url.scheme?.lowercased() {
            if scheme == "http" || scheme == "https" {
                NSWorkspace.shared.open(url)
                return true
            }
            // A network share is opened as a URL so Finder can mount it (and
            // ask for credentials) when it is not connected right now.
            if Bookmark.networkSchemes.contains(scheme) {
                NSWorkspace.shared.open(url)
                return true
            }
        }

        let url = URL(fileURLWithPath: path)
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(
            atPath: path,
            isDirectory: &isDirectory
        )

        guard exists else {
            showMissing(path: path, title: title, onEdit: onEdit, onRemove: onRemove)
            return false
        }

        if isDirectory.boolValue {
            // A tab needs an existing Finder window (and Accessibility to drive
            // Finder's New Tab command). Fall back to a window otherwise — not
            // opening at all would be worse than the wrong container.
            if (mode ?? OpenPreference.mode) == .newTab,
               FinderActuator.openFolderInNewTab(url) {
                return true
            }
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        return true
    }

    private static func showMissing(
        path: String,
        title: String?,
        onEdit: (() -> Void)?,
        onRemove: (() -> Void)?
    ) {
        AppActivation.activate()

        let alert = NSAlert()
        alert.messageText = L("Path Not Found")
        alert.informativeText = String(
            format: L("“%@” doesn’t exist."),
            title ?? path
        )
        alert.alertStyle = .warning

        if onEdit != nil {
            alert.addButton(withTitle: L("Edit Bookmark"))
        }
        if onRemove != nil {
            alert.addButton(withTitle: L("Remove Bookmark"))
        }
        alert.addButton(withTitle: L("Cancel"))

        let response = alert.runModal()
        if onEdit != nil, response == .alertFirstButtonReturn {
            onEdit?()
            return
        }
        if onRemove != nil {
            let removeResponse: NSApplication.ModalResponse = onEdit != nil
                ? .alertSecondButtonReturn
                : .alertFirstButtonReturn
            if response == removeResponse {
                onRemove?()
            }
        }
    }
}
