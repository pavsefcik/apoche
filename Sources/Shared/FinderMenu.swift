import Foundation

/// One command the Finder Sync menu can run. Raw values are the URL hosts and
/// the names `--menu-selftest` prints.
enum FinderMenuAction: String, CaseIterable {
    case copyPath = "copy-path"
    case pastePath = "paste-path"
    case addBookmark = "add-bookmark"
    case mergeWindows = "merge-windows"
    case newFile = "new-file"
}

/// A menu item as data. The extension turns this into `NSMenuItem`s with itself
/// as target; the app prints the same list from `--menu-selftest`. Keeping it in
/// one file compiled into both targets is what stops the two from drifting.
struct FinderMenuItem: Equatable {
    let title: String
    let action: FinderMenuAction
    let symbol: String
    let tag: Int
    var children: [FinderMenuItem] = []
}

enum FinderMenu {
    static let title = "Apoché"

    static let copyPath = FinderMenuItem(
        title: "Copy Path",
        action: .copyPath,
        symbol: "doc.on.clipboard",
        tag: 0
    )

    static let pastePath = FinderMenuItem(
        title: "Paste Path",
        action: .pastePath,
        symbol: "arrow.right.doc.on.clipboard",
        tag: 0
    )

    static let addBookmark = FinderMenuItem(
        title: "Add as Bookmark",
        action: .addBookmark,
        symbol: "bookmark",
        tag: 0
    )

    static let mergeWindows = FinderMenuItem(
        title: "Merge All Windows",
        action: .mergeWindows,
        symbol: "macwindow.on.rectangle",
        tag: 0
    )

    /// Same four text formats as the menu-bar menu; the app writes the file,
    /// because a Finder extension is sandboxed.
    static var newFile: FinderMenuItem {
        let children = NewFileType.allCases.enumerated().map { index, type in
            FinderMenuItem(
                title: type.menuTitle,
                action: .newFile,
                symbol: symbol(for: type),
                tag: index
            )
        }
        return FinderMenuItem(
            title: "New File",
            action: .newFile,
            symbol: "doc.badge.plus",
            tag: 0,
            children: children
        )
    }

    /// The submenu of the Finder context menu, in display order.
    static var items: [FinderMenuItem] {
        [copyPath, pastePath, addBookmark, mergeWindows, newFile]
    }

    static func symbol(for type: NewFileType) -> String {
        switch type {
        case .markdown: return "doc.text"
        case .plainText: return "doc.plaintext"
        case .richText: return "doc.richtext"
        case .csv: return "tablecells"
        }
    }
}
