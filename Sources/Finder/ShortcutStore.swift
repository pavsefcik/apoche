import AppKit

/// Registers the three global Finder shortcuts. Menu key equivalents only fire
/// while a menu is open (and a Finder context menu ignores them entirely), so
/// these are real Carbon hot keys.
@MainActor
final class ShortcutStore {
    static let shared = ShortcutStore()

    private(set) var settings = ShortcutSettings.standard
    private var hotKeys: [GlobalHotKey] = []

    private init() {}

    func start() {
        settings = ShortcutConfig.load()
        register()
    }

    func apply(_ newSettings: ShortcutSettings) {
        settings = newSettings
        ShortcutConfig.save(newSettings)
        register()
    }

    func reset() {
        apply(.standard)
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
    }

    private func combo(_ shortcut: Shortcut) -> KeyCombo {
        KeyCombo(keyCode: shortcut.keyCode, carbonModifiers: shortcut.modifiers)
    }
}
