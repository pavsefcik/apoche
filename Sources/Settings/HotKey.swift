import AppKit
import Carbon.HIToolbox

/// Thin wrapper around Carbon's global hot key API. Carbon still gives us
/// system-wide shortcuts without accessibility permissions and without
/// swallowing the key from other apps when we are not interested.
final class GlobalHotKey {
    /// False when Carbon refused the combination (usually because another app
    /// already owns it). Callers surface that instead of silently keeping a
    /// shortcut that does nothing.
    private(set) var isRegistered = false
    private static var nextID: UInt32 = 1

    private var hotKeyRef: EventHotKeyRef?
    private let id: UInt32
    private let action: () -> Void

    private static var installed = false
    private static var actions: [UInt32: () -> Void] = [:]

    init(combo: KeyCombo, action: @escaping () -> Void) {
        self.action = action
        self.id = GlobalHotKey.nextID
        GlobalHotKey.nextID += 1
        GlobalHotKey.installHandlerIfNeeded()
        GlobalHotKey.actions[id] = action
        register(combo)
    }

    deinit {
        unregister()
        GlobalHotKey.actions[id] = nil
    }

    func update(combo: KeyCombo) {
        unregister()
        register(combo)
    }

    private func register(_ combo: KeyCombo) {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x41434444), id: id) // 'ACDD'
        let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers, hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr {
            hotKeyRef = ref
            isRegistered = true
        } else {
            isRegistered = false
        }
    }

    private func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        isRegistered = false
    }

    /// Self-test hook: can a global hot key with this combination be registered
    /// right now? An already-registered combination counts as available – it is
    /// then held by a running copy of this app.
    static func isAvailable(_ combo: KeyCombo) -> Bool {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x41434D48), id: UInt32.max)
        let status = RegisterEventHotKey(combo.keyCode, combo.carbonModifiers, hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            UnregisterEventHotKey(ref)
            return true
        }
        return status == OSStatus(eventHotKeyExistsErr)
    }

    private static func installHandlerIfNeeded() {
        guard !installed else { return }
        installed = true
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event,
                                           EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID),
                                           nil,
                                           MemoryLayout<EventHotKeyID>.size,
                                           nil,
                                           &hotKeyID)
            guard status == noErr else { return OSStatus(eventNotHandledErr) }
            if let action = GlobalHotKey.actions[hotKeyID.id] {
                DispatchQueue.main.async { action() }
                return noErr
            }
            return OSStatus(eventNotHandledErr)
        }, 1, &eventType, nil, nil)
    }
}
