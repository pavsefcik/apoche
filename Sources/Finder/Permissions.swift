import AppKit
import ApplicationServices

// MARK: - Vocabulary

/// macOS renamed the pane that holds Apoché's most important grant twice without
/// touching a single API: 26 calls it *Accessibility*, 27.0–27.2 split it into
/// *Device Control and Data Access*, 27.3 merged both into *System & App
/// Protection Override*. The TCC service (`kTCCServiceAccessibility`), every AX
/// call and the deep-link scheme are unchanged, so this is a vocabulary layer —
/// one table, resolved at runtime, never a second build.
enum PermissionCatalog {
    enum AccessibilityPane: String {
        case accessibility
        case deviceAccess
        case protectionOverride
    }

    static var runningVersion: (major: Int, minor: Int) {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return (version.majorVersion, version.minorVersion)
    }

    static func pane(forMajor major: Int, minor: Int) -> AccessibilityPane {
        if major > 27 { return .protectionOverride }
        if major == 27 { return minor >= 3 ? .protectionOverride : .deviceAccess }
        return .accessibility
    }

    static var pane: AccessibilityPane { pane(forMajor: runningVersion.major, minor: runningVersion.minor) }

    static func accessibilityTitle(forMajor major: Int, minor: Int) -> String {
        switch pane(forMajor: major, minor: minor) {
        case .accessibility: return "Accessibility"
        case .deviceAccess: return "Device Control & Data Access"
        case .protectionOverride: return "System & App Protection Override"
        }
    }

    static var accessibilityTitle: String {
        accessibilityTitle(forMajor: runningVersion.major, minor: runningVersion.minor)
    }

    /// What the grant buys, in the pane's own terms.
    static var accessibilityWhy: String {
        switch pane {
        case .accessibility:
            return "Required for ⌘⌥A, Archicad window titles and the Finder selection."
        case .deviceAccess:
            return "Required for ⌘⌥A, Archicad window titles and the Finder commands. macOS 27 splits this grant from Data Access."
        case .protectionOverride:
            return "Required for ⌘⌥A, Archicad window titles and the Finder commands. macOS asks whether Apoché may control all apps or only some."
        }
    }

    /// 27.3 replaced the one-switch Accessibility list with an override list plus
    /// a per-app consent sheet, and its pane anchor is not `Privacy_Accessibility`.
    /// Until the exact anchor is confirmed on the machine, open Privacy & Security
    /// itself rather than a link that lands nowhere.
    static func accessibilitySettingsURL(forMajor major: Int, minor: Int) -> URL? {
        switch pane(forMajor: major, minor: minor) {
        case .protectionOverride:
            return URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")
        case .accessibility, .deviceAccess:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        }
    }

    static var accessibilitySettingsURL: URL? {
        accessibilitySettingsURL(forMajor: runningVersion.major, minor: runningVersion.minor)
    }
}

// MARK: - Permissions

enum Permissions {
    static var hasAccessibility: Bool {
        AXIsProcessTrusted()
    }

    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static var accessibilitySettingsURL: URL? { PermissionCatalog.accessibilitySettingsURL }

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

// MARK: - How much of that grant Apoché actually got

/// `AXIsProcessTrusted()` is one bit, but macOS 27.3 can grant the override to a
/// chosen subset of apps. In that state the bit is true while AX calls to the
/// apps that were not picked fail with `.apiDisabled` — so trust alone would
/// make the UI lie. These probes answer the question the app actually cares
/// about: can I read Finder's menu bar, and can I read Archicad's windows?
enum AccessibilityScope {
    struct Probe: Equatable {
        var trusted: Bool
        /// nil: that app is not running, so it is not a signal either way.
        var finderReachable: Bool?
        var archicadReachable: Bool?

        /// True when the grant exists but at least one running app is out of
        /// reach — the "Choose Apps" outcome on macOS 27.3.
        var isLimited: Bool {
            trusted && (finderReachable == false || archicadReachable == false)
        }

        var blockedApps: [String] {
            var names: [String] = []
            if finderReachable == false { names.append("Finder") }
            if archicadReachable == false { names.append("Archicad") }
            return names
        }
    }

    static func probe() -> Probe {
        let trusted = Permissions.hasAccessibility
        guard trusted else { return Probe(trusted: false, finderReachable: nil, archicadReachable: nil) }
        return Probe(
            trusted: true,
            finderReachable: canReadWindows(of: finderProcess()),
            archicadReachable: canReadWindows(of: Archicad.runningApps().first)
        )
    }

    private static func finderProcess() -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }
    }

    /// nil means "not running" rather than "denied".
    private static func canReadWindows(of app: NSRunningApplication?) -> Bool? {
        guard let app else { return nil }

        let element = AXUIElementCreateApplication(app.processIdentifier)
        // A hung target must not stall the onboarding tick; the call is cheap,
        // the timeout only caps the pathological case.
        AXUIElementSetMessagingTimeout(element, 0.2)

        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXWindowsAttribute as CFString, &value)
        return status == .success
    }
}

// MARK: - Automation → Finder

/// Live and *requestable* Automation → Finder status.
///
/// `AEDeterminePermissionToAutomateTarget` with `askUserIfNeeded: false` never
/// prompts, so polling on a timer is safe — but that also means the status can
/// sit at "Not asked" forever: macOS only creates the Automation entry once the
/// app has actually asked. `request()` is that ask, and it is the only place in
/// the app allowed to pass `true`.
enum FinderAutomationPermission {
    static let bundleIdentifier = "com.apple.finder"

    enum State: Equatable {
        case granted
        case notAsked
        case denied
        case finderNotRunning
        case unknown(OSStatus)

        var isGranted: Bool { self == .granted }

        var label: String {
            switch self {
            case .granted: return "Granted"
            case .notAsked: return "Not asked"
            case .denied: return "Denied"
            case .finderNotRunning: return "Finder not running"
            case .unknown(let status): return "Unknown (\(status))"
            }
        }

        /// The one-shot handshake already happened; asking again shows no dialog.
        var needsResetToAskAgain: Bool { self == .denied }
    }

    /// Pure mapping, so `--selftest` can prove the branches without prompting.
    static func state(from status: OSStatus) -> State {
        if status == noErr { return .granted }
        if status == OSStatus(errAEEventWouldRequireUserConsent) { return .notAsked }
        if status == OSStatus(errAEEventNotPermitted) { return .denied }
        if status == OSStatus(procNotFound) { return .finderNotRunning }
        return .unknown(status)
    }

    /// Blocking. With `askUserIfNeeded: true` this returns only after the user
    /// answered macOS's consent sheet (or immediately, when it was answered
    /// before — the answer is sticky and `denied` never asks again).
    static func state(askUserIfNeeded: Bool) -> State {
        var address = AEAddressDesc()
        let bytes = Array(bundleIdentifier.utf8)
        let created: OSErr = bytes.withUnsafeBytes { raw in
            AECreateDesc(DescType(typeApplicationBundleID), raw.baseAddress, raw.count, &address)
        }
        guard created == noErr else { return .unknown(OSStatus(created)) }
        defer { AEDisposeDesc(&address) }

        let result = AEDeterminePermissionToAutomateTarget(
            &address,
            AEEventClass(kAECoreSuite),
            AEEventID(kAEGetData),
            askUserIfNeeded
        )
        return state(from: result)
    }

    /// Status only; never prompts.
    static var current: State { state(askUserIfNeeded: false) }

    static var status: String { current.label }

    /// Asks macOS for the grant. Off the main thread: it parks until a human
    /// clicks the sheet, and Apoché's own UI must keep drawing meanwhile.
    static func request() async -> State {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: state(askUserIfNeeded: true))
            }
        }
    }
}
