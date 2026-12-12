import AppKit

/// Everything the HUD reacts to on the keyboard. Mode keys are routed through
/// the same enum so the controller owns the policy (search-field rule, etc.).
enum HUDKey {
    case up, down, first, last, commit, cancel, reload
    case number(Int)
    case mode(HUDModel.Mode)
    case saveBookmark
}

/// The one panel. Borderless and non-activating so opening the HUD never turns
/// the menu-bar app into a regular app, but it can still become key to receive
/// the search field's input and the HUD key shortcuts.
final class HUDPanel: NSPanel {
    var keyHandler: ((HUDKey) -> Void)?

    /// True while a search field or the bookmark editor owns typing. Single
    /// letters then type instead of switching modes; ⌥-letters still command.
    var isTextEditing = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let commandLetter = flags.contains(.option) && !flags.contains(.command) && !flags.contains(.control)

        if let characters = event.charactersIgnoringModifiers?.lowercased(), characters.count == 1 {
            if let mode = HUDPanel.mode(for: characters), commandLetter || !isTextEditing {
                keyHandler?(.mode(mode))
                return
            }
            if characters == "s", commandLetter || !isTextEditing {
                keyHandler?(.saveBookmark)
                return
            }
            if !commandLetter {
                switch characters {
                case "j":
                    keyHandler?(.down)
                    return
                case "k":
                    keyHandler?(.up)
                    return
                case "r":
                    keyHandler?(.reload)
                    return
                default:
                    break
                }
                if !isTextEditing, let digit = Int(characters), (1...9).contains(digit) {
                    keyHandler?(.number(digit - 1))
                    return
                }
            }
        }

        switch event.keyCode {
        case 126: keyHandler?(.up)
        case 125: keyHandler?(.down)
        case 115: keyHandler?(.first)
        case 119: keyHandler?(.last)
        case 36, 76: keyHandler?(.commit)
        case 53: keyHandler?(.cancel)
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        keyHandler?(.cancel)
    }

    private static func mode(for character: String) -> HUDModel.Mode? {
        switch character {
        case "a": return .archicad
        case "b": return .bookmarks
        case "p": return .paths
        case "c": return .copies
        default: return nil
        }
    }
}
