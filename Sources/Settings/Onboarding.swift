import AppKit
import ServiceManagement
import SwiftUI

// MARK: - First-launch flag

/// `apoche.onboarded` gates the first-launch window. It is only set by
/// Continue, so closing the window early keeps the reminder for the next launch
/// while Accessibility is still missing.
enum OnboardingState {
    static let key = "apoche.onboarded"

    static var isComplete: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    static func complete() {
        UserDefaults.standard.set(true, forKey: key)
    }

    /// QA hook used by `--reset-onboarding`; never called from normal code.
    static func reset() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

// MARK: - Live permission state

@MainActor
final class OnboardingModel: ObservableObject {
    @Published private(set) var accessibility = Permissions.hasAccessibility
    @Published private(set) var scope = AccessibilityScope.Probe(
        trusted: false, finderReachable: nil, archicadReachable: nil
    )
    @Published private(set) var screenRecording = Archicad.screenRecordingGranted
    @Published private(set) var automation = FinderAutomationPermission.current
    @Published private(set) var automationAsking = false
    @Published private(set) var loginItem = SMAppService.mainApp.status

    var canContinue: Bool { accessibility }
    var automationGranted: Bool { automation.isGranted }

    /// macOS 27.3 can grant the override to only some apps; the row has to say
    /// so instead of claiming a full grant that Finder might not honour.
    var accessibilityLabel: String {
        guard accessibility else { return "Required" }
        return scope.isLimited ? "Limited" : "Granted"
    }

    var accessibilityWhy: String {
        let base = PermissionCatalog.accessibilityWhy
        let blocked = scope.blockedApps
        guard scope.isLimited, !blocked.isEmpty else { return base }
        return base + " Currently out of reach: " + blocked.joined(separator: " and ")
            + ". Choose all apps in the consent sheet, or pick Apoché in the pane."
    }

    /// Asks macOS for Automation → Finder once. This is the only caller that
    /// passes `askUserIfNeeded: true`; the refresh timer never does.
    func requestAutomation() {
        guard !automationAsking else { return }
        automationAsking = true
        Task { @MainActor in
            let state = await FinderAutomationPermission.request()
            automation = state
            automationAsking = false
        }
    }

    var loginItemLabel: String {
        switch loginItem {
        case .enabled: return "On"
        case .requiresApproval: return "Needs approval"
        case .notRegistered: return "Off"
        case .notFound: return "Unavailable"
        @unknown default: return "Unknown"
        }
    }

    func refresh() {
        accessibility = Permissions.hasAccessibility
        scope = AccessibilityScope.probe()
        screenRecording = Archicad.screenRecordingGranted
        // Never ask from a timer: the consent sheet is one-shot per target and
        // a stray tick would spend it.
        automation = FinderAutomationPermission.current
        loginItem = SMAppService.mainApp.status
    }
}

// MARK: - Permission rows

/// The four permission rows, shared by onboarding and Settings so the two
/// windows cannot drift apart.
struct PermissionRows: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        VStack(spacing: 0) {
            PermissionStatusRow(
                title: PermissionCatalog.accessibilityTitle,
                why: model.accessibilityWhy,
                status: model.accessibilityLabel,
                statusColor: model.scope.isLimited ? .orange : (model.accessibility ? .green : .orange),
                icon: model.accessibility
                    ? (model.scope.isLimited ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    : "exclamationmark.triangle.fill",
                iconColor: model.scope.isLimited ? .orange : (model.accessibility ? .green : .orange),
                actionTitle: "Open Settings",
                action: { Permissions.openAccessibilitySettings(scopeLimited: model.scope.isLimited) }
            )
            divider
            PermissionStatusRow(
                title: "Screen Recording",
                why: "Optional. Names Archicad projects whose windows are on another Space.",
                status: model.screenRecording ? "Granted" : "Optional",
                statusColor: model.screenRecording ? .green : .secondary,
                icon: model.screenRecording ? "checkmark.circle.fill" : "circle.dashed",
                iconColor: model.screenRecording ? .green : .secondary,
                actionTitle: "Open Settings",
                action: Permissions.openScreenRecordingSettings
            )
            divider
            PermissionStatusRow(
                title: "Automation → Finder",
                why: "Lets Apoché read the Finder selection so Add Bookmark can prefill it. macOS asks once, and only when you use the command.",
                status: model.automationAsking ? "Asking…" : model.automation.label,
                statusColor: model.automationGranted ? .green : .orange,
                icon: model.automationGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                iconColor: model.automationGranted ? .green : .orange,
                actionTitle: model.automationGranted ? "Open Settings" : "Connect Finder",
                action: {
                    if model.automationGranted {
                        Permissions.openAutomationSettings()
                    } else {
                        model.requestAutomation()
                    }
                },
                actionEnabled: !model.automationAsking,
                hint: automationHint
            )
            divider
            PermissionStatusRow(
                title: "Launch at Login",
                why: "Optional. Starts Apoché automatically when you log in.",
                status: model.loginItemLabel,
                statusColor: model.loginItem == .enabled ? .green : .secondary,
                icon: model.loginItem == .enabled ? "checkmark.circle.fill" : "circle.dashed",
                iconColor: model.loginItem == .enabled ? .green : .secondary,
                actionTitle: "Open Settings",
                action: Permissions.openLoginItemsSettings
            )
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    /// The only row whose grant cannot be flipped in System Settings first:
    /// macOS creates its entry when the app asks, and a denial is final until
    /// the record is reset.
    private var automationHint: String? {
        switch model.automation {
        case .denied:
            return "macOS will not ask again. Reset with: tccutil reset AppleEvents \(Bundle.main.bundleIdentifier ?? "com.pavel.apoche")"
        case .notAsked:
            return "macOS has not asked yet. Connect Finder triggers the consent sheet."
        default:
            return nil
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.07))
            .frame(height: 1)
            .padding(.leading, 38)
    }
}

struct PermissionStatusRow: View {
    let title: String
    let why: String
    let status: String
    let statusColor: Color
    let icon: String
    let iconColor: Color
    var actionTitle: String = "Open Settings"
    let action: () -> Void
    var actionEnabled: Bool = true
    var hint: String? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer(minLength: 4)
                    Text(status)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(statusColor)
                }
                Text(why)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let hint {
                    Text(hint)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button(actionTitle, action: action)
                .controlSize(.small)
                .fixedSize()
                .disabled(!actionEnabled)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

// MARK: - Onboarding window

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    let onContinue: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            rows
            footer
        }
        .padding(24)
        .frame(width: 460)
        .onAppear { model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 16, weight: .semibold))
                Text("Welcome to Apoché")
                    .font(.system(size: 18, weight: .semibold))
            }
            Text("Apoché lives in the menu bar. Grant these once; the app picks them up without a relaunch.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var rows: some View {
        PermissionRows(model: model)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Re-check status") { model.refresh() }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                Spacer()
                Button("Continue", action: onContinue)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canContinue)
            }
            Text(model.canContinue
                 ? "You can change all of this later in Settings and the menu-bar menu."
                 : "Accessibility is required to continue.")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
    }
}

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var model: OnboardingModel?
    private var refreshTimer: Timer?

    func show() {
        let window = ensureWindow()
        model?.refresh()
        startRefreshTimer()
        AppActivation.activate()
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    /// Permission ticks are polled only while the window is open; the system
    /// Settings round-trip does not notify an app when a grant changes.
    private func startRefreshTimer() {
        guard refreshTimer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.model?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    /// Builds the window without ordering it in, for `--selftest`.
    func isConfigured() -> Bool {
        let window = makeWindow()
        let width = window.contentViewController?.view.fittingSize.width ?? 0
        return window.styleMask.contains(.titled)
            && window.styleMask.contains(.closable)
            && !window.isReleasedWhenClosed
            && abs(width - 460) < 1
    }

    private func ensureWindow() -> NSWindow {
        if let window { return window }
        let window = makeWindow()
        self.window = window
        return window
    }

    private func makeWindow() -> NSWindow {
        let model = OnboardingModel()
        self.model = model
        let root = OnboardingView(model: model, onContinue: { [weak self] in
            OnboardingState.complete()
            self?.close()
        })
        let hosting = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: hosting)
        window.delegate = self
        window.title = "Apoché"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        hosting.view.layoutSubtreeIfNeeded()
        window.setContentSize(hosting.view.fittingSize)
        return window
    }
}
