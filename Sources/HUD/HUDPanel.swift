import AppKit

/// The one panel. Borderless and non-activating so opening the HUD never turns
/// the menu-bar app into a regular app, but it can still become key to receive
/// the search field's input and the HUD key shortcuts.
final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
