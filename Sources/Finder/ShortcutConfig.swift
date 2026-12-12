import AppKit
import Carbon.HIToolbox
import Foundation

/// The shortcut Finder uses for Copy Path.
///
/// `⌥⌘C` is macOS's own *Copy as Pathname*, so Apoché neither registers it
/// globally nor runs it from the HUD: the footer only lists it, and Finder runs
/// it. The extension still shows the combination in its context menu, which is
/// why this type stays shared. Not configurable — Settings records only the
/// HUD launcher.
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
    /// Finder's own, shown in the footer and in the extension's menu. Apoché
    /// does not register it globally (it used to, and that stole the
    /// combination from every app, Archicad included).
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
