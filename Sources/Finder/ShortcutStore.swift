import AppKit
import Carbon.HIToolbox

/// Registers the three global Finder shortcuts and is the settings window's
/// model: it owns the editable combinations, conflict state and reset.
@MainActor
final class ShortcutStore: ObservableObject {
    static let shared = ShortcutStore()

    @Published private(set) var settings = ShortcutSettings.standard
    @Published private(set) var conflict: String?

    private var hotKeys: [GlobalHotKey] = []

    private init() {}

    func start() {
        settings = ShortcutConfig.load()
        register()
    }

    /// Applies a new combination. Returns false when another command already
    /// uses it; the recorder keeps listening so the user can press something
    /// else.
    @discardableResult
    func set(_ shortcut: Shortcut, for action: ShortcutAction) -> Bool {
        // The HUD launcher is registered outside this store; a recorder must not
        // hand out a combination that would then lose the registration race.
        let launcher = Settings.shared.launcher
        if shortcut.keyCode == launcher.keyCode,
           shortcut.modifiers == launcher.carbonModifiers {
            conflict = "The HUD shortcut \(launcher.display) already uses that combination."
            return false
        }

        if let owner = settings.action(using: shortcut), owner != action {
            conflict = "\(owner.title) already uses that shortcut."
            return false
        }

        conflict = nil
        settings[action] = shortcut
        ShortcutConfig.save(settings)
        register()
        return true
    }

    func reset() {
        settings = .standard
        conflict = nil
        ShortcutConfig.save(settings)
        register()
    }

    /// While a recorder is listening, the current global hot keys must not fire
    /// for the combination being pressed.
    func suspend() {
        hotKeys.removeAll()
    }

    func resume() {
        register()
    }

    private func register() {
        hotKeys.removeAll()

        hotKeys.append(GlobalHotKey(combo: combo(settings.copyPath)) {
            Task { @MainActor in FinderActuator.perform(.copyPath) }
        })
        hotKeys.append(GlobalHotKey(combo: combo(settings.pastePath)) {
            Task { @MainActor in FinderActuator.perform(.pastePath) }
        })
        hotKeys.append(GlobalHotKey(combo: combo(settings.mergeWindows)) {
            Task { @MainActor in FinderActuator.perform(.mergeWindows) }
        })

        // Carbon fails quietly when another app already owns a combination;
        // say so instead of leaving a shortcut that does nothing.
        if hotKeys.contains(where: { !$0.isRegistered }) {
            conflict = "One of these shortcuts is already used by another app."
        } else if conflict == "One of these shortcuts is already used by another app." {
            conflict = nil
        }
    }

    private func combo(_ shortcut: Shortcut) -> KeyCombo {
        KeyCombo(keyCode: shortcut.keyCode, carbonModifiers: shortcut.modifiers)
    }
}

extension Shortcut {
    /// The combination captured by a recorder. Returns nil for Escape,
    /// modifier-only presses and keys without a printable character.
    init?(event: NSEvent) {
        guard event.keyCode != UInt16(kVK_Escape) else { return nil }
        guard let characters = event.charactersIgnoringModifiers,
              characters.count == 1,
              let scalar = characters.unicodeScalars.first else {
            return nil
        }

        let key: String
        if CharacterSet.controlCharacters.contains(scalar) {
            // Control+letter arrives as a control character (⌃M as 0x0D, for
            // example). Map 0x01…0x1A back to A…Z so the usual modifier
            // combinations can be recorded.
            guard scalar.value >= 1, scalar.value <= 26,
                  let letter = UnicodeScalar(scalar.value + 64) else {
                return nil
            }
            key = String(Character(letter))
        } else {
            key = characters.uppercased()
        }

        let modifiers = Shortcut.carbonModifiers(event.modifierFlags)
        guard modifiers != 0 else { return nil }

        self.init(keyCode: UInt32(event.keyCode), modifiers: modifiers, key: key)
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var modifiers: UInt32 = 0
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        return modifiers
    }
}
