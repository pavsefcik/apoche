import AppKit
import ApplicationServices

enum Permissions {
    static var hasAccessibility: Bool {
        AXIsProcessTrusted()
    }

    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static let accessibilitySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    )

    static let extensionsSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.FinderSync"
    )

    static let screenRecordingSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    )

    static let automationSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
    )

    /// macOS 13+ moved login items to their own Settings extension pane.
    static let loginItemsSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
    )

    static func openAccessibilitySettings() {
        if let url = accessibilitySettingsURL {
            NSWorkspace.shared.open(url)
        }
    }

    /// Where the Finder extension is switched on (macOS 13+ moved it out of
    /// Extensions into Login Items & Extensions).
    static func openExtensionsSettings() {
        if let url = extensionsSettingsURL {
            NSWorkspace.shared.open(url)
        }
    }

    static func openScreenRecordingSettings() {
        if let url = screenRecordingSettingsURL {
            NSWorkspace.shared.open(url)
        }
    }

    static func openAutomationSettings() {
        if let url = automationSettingsURL {
            NSWorkspace.shared.open(url)
        }
    }

    static func openLoginItemsSettings() {
        if let url = loginItemsSettingsURL {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Live Automation → Finder status. `AEDeterminePermissionToAutomateTarget`
/// with `askUserIfNeeded: false` never prompts, so calling it on a timer is
/// safe; the answer flips as soon as the user grants the permission.
enum FinderAutomationPermission {
    static let bundleIdentifier = "com.apple.finder"

    static var status: String {
        var address = AEAddressDesc()
        let bytes = Array(bundleIdentifier.utf8)
        let created: OSErr = bytes.withUnsafeBytes { raw in
            AECreateDesc(DescType(typeApplicationBundleID), raw.baseAddress, raw.count, &address)
        }
        guard created == noErr else { return "Unknown (\(created))" }
        defer { AEDisposeDesc(&address) }

        let result = AEDeterminePermissionToAutomateTarget(
            &address,
            AEEventClass(kAECoreSuite),
            AEEventID(kAEGetData),
            false
        )
        if result == noErr { return "Granted" }
        if result == OSStatus(errAEEventWouldRequireUserConsent) { return "Not asked" }
        if result == OSStatus(errAEEventNotPermitted) { return "Denied" }
        if result == OSStatus(procNotFound) { return "Finder not running" }
        return "Unknown (\(result))"
    }

}
