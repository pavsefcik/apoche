import AppKit
import Carbon.HIToolbox

// MARK: - Key combination

struct KeyCombo: Codable, Equatable {
    var keyCode: UInt32
    var carbonModifiers: UInt32

    static let launcherDefault = KeyCombo(keyCode: UInt32(kVK_ANSI_A),
                                          carbonModifiers: UInt32(cmdKey | optionKey))
    static let searchTriggerDefault = KeyCombo(keyCode: UInt32(kVK_ANSI_K),
                                               carbonModifiers: UInt32(cmdKey))
    static let searchTargetDefault = KeyCombo(keyCode: UInt32(kVK_ANSI_S),
                                              carbonModifiers: UInt32(cmdKey | optionKey | shiftKey))

    var cgFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if carbonModifiers & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
        if carbonModifiers & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
        if carbonModifiers & UInt32(shiftKey) != 0 { flags.insert(.maskShift) }
        if carbonModifiers & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
        return flags
    }

    var display: String {
        var parts = ""
        if carbonModifiers & UInt32(controlKey) != 0 { parts += "\u{2303}" }
        if carbonModifiers & UInt32(optionKey) != 0 { parts += "\u{2325}" }
        if carbonModifiers & UInt32(shiftKey) != 0 { parts += "\u{21E7}" }
        if carbonModifiers & UInt32(cmdKey) != 0 { parts += "\u{2318}" }
        return parts + KeyCombo.keyName(for: keyCode)
    }

    // MARK: Key names

    private static let specialNames: [UInt32: String] = [
        UInt32(kVK_Return): "\u{21A9}", UInt32(kVK_Tab): "\u{21E5}", UInt32(kVK_Space): "Space",
        UInt32(kVK_Delete): "\u{232B}", UInt32(kVK_Escape): "\u{238B}",
        UInt32(kVK_LeftArrow): "\u{2190}", UInt32(kVK_RightArrow): "\u{2192}",
        UInt32(kVK_UpArrow): "\u{2191}", UInt32(kVK_DownArrow): "\u{2193}",
        UInt32(kVK_Home): "\u{21F1}", UInt32(kVK_End): "\u{21F2}",
        UInt32(kVK_PageUp): "\u{21DE}", UInt32(kVK_PageDown): "\u{21DF}",
        UInt32(kVK_ForwardDelete): "\u{2326}",
        UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4",
        UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8",
        UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
    ]

    static func keyName(for keyCode: UInt32) -> String {
        if let special = specialNames[keyCode] { return special }
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return "Key\(keyCode)" }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> String in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return "Key\(keyCode)" }
            var deadKeyState: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 8)
            var length = 0
            let status = UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay),
                                        0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                        &deadKeyState, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return "Key\(keyCode)" }
            return String(utf16CodeUnits: chars, count: length).uppercased()
        }
    }

    /// Convert AppKit modifier flags into Carbon modifier mask.
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mods: UInt32 = 0
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        return mods
    }

    static let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
}

// MARK: - HUD preferences

/// User-facing HUD preferences from the Settings window. Defaults are also the
/// values a fresh install gets when the keys are absent.
enum HUDSettings {
    static let memoryRefreshKey = "apoche.memoryRefreshInterval"

    static let refreshIntervals: [Double] = [1, 2, 5, 10]

    static var memoryRefreshInterval: Double {
        let stored = UserDefaults.standard.double(forKey: memoryRefreshKey)
        return refreshIntervals.contains(stored) ? stored : 2
    }

    static func setMemoryRefreshInterval(_ value: Double) {
        UserDefaults.standard.set(value, forKey: memoryRefreshKey)
    }
}

// MARK: - Persistent settings

/// Shortcut storage shared by the HUD hot key and Archicad's search remap.
final class Settings {
    static let shared = Settings()

    private let defaults = UserDefaults.standard

    var launcher: KeyCombo {
        didSet { save(launcher, "launcherCombo") }
    }

    var searchTrigger: KeyCombo {
        didSet { save(searchTrigger, "searchTriggerCombo") }
    }

    /// Whether the ⌘K → Archicad search remap runs at all. On by default, the
    /// way it has always behaved; Settings can turn it off.
    var searchRemapEnabled: Bool {
        didSet { defaults.set(searchRemapEnabled, forKey: "apoche.searchRemapEnabled") }
    }

    private init() {
        launcher = Settings.load("launcherCombo", default: .launcherDefault)
        searchTrigger = Settings.load("searchTriggerCombo", default: .searchTriggerDefault)
        if defaults.object(forKey: "apoche.searchRemapEnabled") == nil {
            searchRemapEnabled = true
        } else {
            searchRemapEnabled = defaults.bool(forKey: "apoche.searchRemapEnabled")
        }
    }

    private static func load(_ key: String, default fallback: KeyCombo) -> KeyCombo {
        guard let data = UserDefaults.standard.data(forKey: key),
              let combo = try? JSONDecoder().decode(KeyCombo.self, from: data)
        else { return fallback }
        return combo
    }

    private func save(_ combo: KeyCombo, _ key: String) {
        if let data = try? JSONEncoder().encode(combo) {
            defaults.set(data, forKey: key)
        }
    }
}

// MARK: - Shortcut validation

/// What a recorder must refuse. Both rules are user-visible dead ends: a
/// combination another app owns never fires, and Copy Path's combination is
/// registered outside the Settings window, so handing it out here would make
/// the loser of that registration race silently do nothing.
enum HotKeyValidation {
    static var copyPathCombo: KeyCombo {
        KeyCombo(keyCode: ShortcutSettings.copyPath.keyCode,
                 carbonModifiers: ShortcutSettings.copyPath.modifiers)
    }

    static func conflict(for candidate: KeyCombo) -> String? {
        if candidate == copyPathCombo {
            return "Copy Path already uses that."
        }
        if candidate.carbonModifiers == 0 {
            return "Add a modifier."
        }
        if !GlobalHotKey.isAvailable(candidate) {
            return "Another app already uses that."
        }
        return nil
    }

    /// The Archicad remap is an event tap, not a registered hot key, so it only
    /// has to avoid the two combinations that would fight it: no modifier at
    /// all, and the HUD's own launcher (the tap would swallow it before the
    /// launcher saw it while Archicad is frontmost).
    static func searchRemapConflict(for candidate: KeyCombo) -> String? {
        if candidate.carbonModifiers == 0 {
            return "Add a modifier."
        }
        if candidate == Settings.shared.launcher {
            return "The HUD already uses that."
        }
        return nil
    }
}
