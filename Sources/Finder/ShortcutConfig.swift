import AppKit
import Carbon.HIToolbox
import Foundation

/// The shortcut Apoché registers for Copy Path.
///
/// One fixed combination: `⌥⌘C`, macOS's own Copy as Pathname. It is not
/// configurable any more — the Settings window records only the HUD launcher —
/// so the old `shortcuts.json`, the recorder and the distributed-notification
/// cache between app and extension are gone with it. The extension still shows
/// the combination in its context menu, which is why this type stays shared.
struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var key: String

    var display: String {
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "\u{2303}" }
        if modifiers & UInt32(optionKey) != 0 { text += "\u{2325}" }
        if modifiers & UInt32(shiftKey) != 0 { text += "\u{21E7}" }
        if modifiers & UInt32(cmdKey) != 0 { text += "\u{2318}" }
        return text + key
    }

    var eventModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        return flags
    }
}

enum ShortcutSettings {
    /// Registered globally, shown in the HUD footer's Finder row.
    static let copyPath = Shortcut(
        keyCode: UInt32(kVK_ANSI_C),
        modifiers: UInt32(cmdKey | optionKey),
        key: "C"
    )

    /// Finder's own: the HUD does not register it, it just lists it.
    static let goToPath = Shortcut(
        keyCode: UInt32(kVK_ANSI_G),
        modifiers: UInt32(cmdKey | shiftKey),
        key: "G"
    )
}

/// Finder extension → app handoff for Add Bookmark when the app is already
/// running. The URL scheme is still used to launch a cold app.
enum AddBookmarkNotification {
    static let name = Notification.Name("com.pavel.apoche.addBookmark")
}
