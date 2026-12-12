import AppKit
import ApplicationServices

/// Global event tap that turns ⌘K into Archicad's search shortcut, but only
/// while Archicad itself is frontmost. The original keypress is consumed, the
/// remapped shortcut is re-posted at the HID layer (which Archicad accepts).
final class SearchKeyTap {
    static let shared = SearchKeyTap()

    /// Set while the launcher HUD (or settings) is visible so typing ⌘K into
    /// our own UI never triggers Archicad.
    var suspended = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private let magic: Int64 = 0x41434444 // marks events we injected

    private init() {}

    var isRunning: Bool { tap != nil }

    func start() {
        guard tap == nil else { return }
        guard AXIsProcessTrusted() else { return }

        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<SearchKeyTap>.fromOpaque(refcon).takeUnretainedValue()
            return tap.handle(type: type, event: event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                           place: .headInsertEventTap,
                                           options: .defaultTap,
                                           eventsOfInterest: mask,
                                           callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return }

        tap = port
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        CGEvent.tapEnable(tap: port, enable: true)
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        guard type == .keyDown, !suspended else { return pass }
        guard event.getIntegerValueField(.eventSourceUserData) != magic else { return pass }

        let settings = Settings.shared
        let combo = settings.searchTrigger
        guard UInt32(event.getIntegerValueField(.keyboardEventKeycode)) == combo.keyCode else { return pass }
        let flags = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        guard flags == combo.cgFlags else { return pass }
        guard Archicad.frontmostIsArchicad() else { return pass }

        post(.searchTargetDefault)
        return nil // consume ⌘K
    }

    /// Post a shortcut globally. Archicad only reacts to HID-level events
    /// (postToPid is ignored by its event loop).
    func post(_ combo: KeyCombo) {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source,
                                      virtualKey: CGKeyCode(combo.keyCode),
                                      keyDown: isDown) else { continue }
            event.flags = combo.cgFlags
            event.setIntegerValueField(.eventSourceUserData, value: magic)
            event.post(tap: .cghidEventTap)
            usleep(15_000)
        }
    }
}
