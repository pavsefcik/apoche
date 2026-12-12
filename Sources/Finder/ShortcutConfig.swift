import AppKit
import Carbon.HIToolbox
import Foundation

/// The one command Apoché registers as a *global* shortcut.
///
/// Everything else a user can press is either macOS's own (⇧⌘G for Go to
/// Folder, ⌃⌥⌘C for Copy as Pathname) or lives inside the HUD, which needs no
/// registration and therefore cannot fight another app for a combination.
/// `⌃⌥⌘C` is macOS's standard Copy as Pathname, so Apoché matches the system
/// instead of teaching a second muscle memory — it just also records the copy
/// in Copy History.
enum ShortcutAction: String, CaseIterable, Codable, Hashable {
    case copyPath

    var title: String {
        switch self {
        case .copyPath: return L("Copy Path")
        }
    }
}

/// Finder extension → app handoff for Add Bookmark when the app is already
/// running. The URL scheme is still used to launch a cold app.
enum AddBookmarkNotification {
    static let name = Notification.Name("com.pavel.apoche.addBookmark")
}

/// One key combination, stored in Carbon terms because that is what the global
/// hot-key registration uses. `key` is only for display and menu equivalents.
struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var key: String

    func matches(_ other: Shortcut) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }

    var display: String {
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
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

struct ShortcutSettings: Codable, Equatable {
    var copyPath: Shortcut

    static let standard = ShortcutSettings(
        copyPath: Shortcut(
            keyCode: UInt32(kVK_ANSI_C),
            modifiers: UInt32(cmdKey | optionKey | controlKey),
            key: "C"
        )
    )

    /// Commands the HUD handles itself: shown as footer hints, never registered
    /// globally. Go to Path is Finder's own ⇧⌘G, Merge All Finders has no system
    /// shortcut, so the panel gives it ⌃⌘M.
    static let goToPath = Shortcut(
        keyCode: UInt32(kVK_ANSI_G),
        modifiers: UInt32(cmdKey | shiftKey),
        key: "G"
    )

    static let mergeWindows = Shortcut(
        keyCode: UInt32(kVK_ANSI_M),
        modifiers: UInt32(cmdKey | controlKey),
        key: "M"
    )

    init(copyPath: Shortcut) {
        self.copyPath = copyPath
    }

    private enum CodingKeys: String, CodingKey {
        case copyPath
    }

    /// Tolerant decoding: Alt Right's file carried six commands and older
    /// Apoché files carried three. Unknown keys are ignored rather than
    /// throwing the file away, so an upgrade keeps the user's Copy Path.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        copyPath = try container.decodeIfPresent(Shortcut.self, forKey: .copyPath)
            ?? ShortcutSettings.standard.copyPath
    }

    subscript(action: ShortcutAction) -> Shortcut {
        get {
            switch action {
            case .copyPath: return copyPath
            }
        }
        set {
            switch action {
            case .copyPath: copyPath = newValue
            }
        }
    }

    func action(using shortcut: Shortcut) -> ShortcutAction? {
        copyPath.matches(shortcut) ? .copyPath : nil
    }
}

/// Reads and writes the shortcut settings.
///
/// The Finder extension is sandboxed and cannot see the app's Application
/// Support folder, so the app also broadcasts the settings over the distributed
/// notification centre. The extension keeps the last broadcast in its own
/// defaults and falls back to the standard shortcuts until it hears from the
/// app.
enum ShortcutConfig {
    static let cacheKey = "shortcuts"
    static let changedNotification = "com.pavel.apoche.shortcutsChanged"
    static let requestNotification = "com.pavel.apoche.shortcutsRequest"

    static func appURL() -> URL {
        AppPaths.file("shortcuts.json")
    }

    /// The combination Apoché 0.1 registered as Copy Path. It was a default,
    /// not a choice, so it is migrated once to the macOS-standard ⌃⌥⌘C instead
    /// of being mistaken for a user preference.
    static let legacyCopyPath = Shortcut(
        keyCode: UInt32(kVK_ANSI_C),
        modifiers: UInt32(cmdKey | optionKey),
        key: "C"
    )

    static let adoptedStandardKey = "apoche.shortcuts.standardAdopted"

    static func load() -> ShortcutSettings {
        if let settings = decode(at: appURL()) {
            return adoptStandardIfStillDefault(settings)
        }
        if let data = UserDefaults.standard.data(forKey: cacheKey),
           let settings = try? JSONDecoder().decode(ShortcutSettings.self, from: data) {
            return adoptStandardIfStillDefault(settings)
        }
        return .standard
    }

    /// One-time nudge from the old hardcoded default to macOS's own Copy as
    /// Pathname. Anything the user actually recorded is left alone.
    private static func adoptStandardIfStillDefault(_ settings: ShortcutSettings) -> ShortcutSettings {
        guard !UserDefaults.standard.bool(forKey: adoptedStandardKey) else { return settings }
        UserDefaults.standard.set(true, forKey: adoptedStandardKey)
        guard settings.copyPath.matches(legacyCopyPath) else { return settings }
        var migrated = settings
        migrated.copyPath = ShortcutSettings.standard.copyPath
        save(migrated)
        NSLog("Apoché: Copy Path moved from \(legacyCopyPath.display) to \(migrated.copyPath.display)")
        return migrated
    }

    static func save(_ settings: ShortcutSettings) {
        write(settings, to: appURL())
        broadcast(settings)
    }

    /// App side: answer the extension's request and announce the current
    /// settings once at launch, so an extension that started first catches up.
    static func startServingChanges() {
        let center = DistributedNotificationCenter.default()
        center.addObserver(
            forName: NSNotification.Name(requestNotification),
            object: nil,
            queue: .main
        ) { _ in
            broadcast(load())
        }
        broadcast(load())
    }

    /// Extension side: remember every broadcast locally. UserDefaults inside
    /// the extension container survives restarts of the Finder extension.
    static func startObservingChanges() {
        let center = DistributedNotificationCenter.default()
        center.addObserver(
            forName: NSNotification.Name(changedNotification),
            object: nil,
            queue: .main
        ) { notification in
            guard let json = notification.userInfo?["settings"] as? String,
                  let data = json.data(using: .utf8),
                  (try? JSONDecoder().decode(ShortcutSettings.self, from: data)) != nil
            else {
                return
            }
            UserDefaults.standard.set(data, forKey: cacheKey)
        }

        center.postNotificationName(
            NSNotification.Name(requestNotification),
            object: nil
        )
    }

    private static func broadcast(_ settings: ShortcutSettings) {
        guard let data = try? JSONEncoder().encode(settings),
              let json = String(data: data, encoding: .utf8) else {
            return
        }

        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name(changedNotification),
            object: nil,
            userInfo: ["settings": json],
            deliverImmediately: true
        )
    }

    private static func decode(at url: URL) -> ShortcutSettings? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ShortcutSettings.self, from: data)
    }

    private static func write(_ settings: ShortcutSettings, to url: URL) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            let data = try encoder.encode(settings)
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("Apoché: could not save shortcuts to \(url.path): \(error)")
        }
    }
}
