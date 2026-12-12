import AppKit
import Carbon.HIToolbox
import Foundation

/// The Finder commands whose shortcuts stay after the merge. `⌥⌘C` (Copy Path)
/// is also the fixed key equivalent in Finder's menu; Paste Path and Merge All
/// Windows are configurable.
enum ShortcutAction: String, CaseIterable, Codable, Hashable {
    case copyPath
    case pastePath
    case mergeWindows

    var title: String {
        switch self {
        case .copyPath: return L("Copy Path")
        case .pastePath: return L("Paste Path")
        case .mergeWindows: return L("Merge All Windows")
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
    var pastePath: Shortcut
    var mergeWindows: Shortcut

    static let standard = ShortcutSettings(
        copyPath: Shortcut(
            keyCode: UInt32(kVK_ANSI_C),
            modifiers: UInt32(cmdKey | optionKey),
            key: "C"
        ),
        pastePath: Shortcut(
            keyCode: UInt32(kVK_ANSI_G),
            modifiers: UInt32(cmdKey | optionKey | shiftKey),
            key: "G"
        ),
        mergeWindows: Shortcut(
            keyCode: UInt32(kVK_ANSI_M),
            modifiers: UInt32(cmdKey | controlKey),
            key: "M"
        )
    )

    init(copyPath: Shortcut, pastePath: Shortcut, mergeWindows: Shortcut) {
        self.copyPath = copyPath
        self.pastePath = pastePath
        self.mergeWindows = mergeWindows
    }

    private enum CodingKeys: String, CodingKey {
        case copyPath
        case pastePath
        case mergeWindows
    }

    /// Tolerant decoding: an Alt Right file carried six commands, and older
    /// files may miss the newer names. Missing keys fall back to the standard
    /// combination instead of throwing the file away.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let standard = ShortcutSettings.standard
        copyPath = try container.decodeIfPresent(Shortcut.self, forKey: .copyPath)
            ?? standard.copyPath
        pastePath = try container.decodeIfPresent(Shortcut.self, forKey: .pastePath)
            ?? standard.pastePath
        mergeWindows = try container.decodeIfPresent(Shortcut.self, forKey: .mergeWindows)
            ?? standard.mergeWindows
    }

    subscript(action: ShortcutAction) -> Shortcut {
        get {
            switch action {
            case .copyPath: return copyPath
            case .pastePath: return pastePath
            case .mergeWindows: return mergeWindows
            }
        }
        set {
            switch action {
            case .copyPath: copyPath = newValue
            case .pastePath: pastePath = newValue
            case .mergeWindows: mergeWindows = newValue
            }
        }
    }

    func action(using shortcut: Shortcut) -> ShortcutAction? {
        ShortcutAction.allCases.first { self[$0].matches(shortcut) }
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
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)

        return base
            .appendingPathComponent("Apoché", isDirectory: true)
            .appendingPathComponent("shortcuts.json", isDirectory: false)
    }

    static func load() -> ShortcutSettings {
        if let settings = decode(at: appURL()) {
            return settings
        }
        if let data = UserDefaults.standard.data(forKey: cacheKey),
           let settings = try? JSONDecoder().decode(ShortcutSettings.self, from: data) {
            return settings
        }
        return .standard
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
