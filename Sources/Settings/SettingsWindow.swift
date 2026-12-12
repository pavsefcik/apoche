import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

/// The app's real Settings window: Finder shortcuts, HUD preferences,
/// permission rows shared with onboarding, and About. Opened from the menu-bar
/// menu and the HUD gear.
struct SettingsView: View {
    let onShowOnboarding: () -> Void
    let onSettingsChanged: () -> Void

    @ObservedObject private var shortcuts = ShortcutStore.shared
    @StateObject private var permissions = OnboardingModel()

    @State private var restoreLastFace = HUDSettings.restoreLastFace
    @State private var refreshInterval = HUDSettings.memoryRefreshInterval
    @State private var launchAtLogin = SettingsView.loginItemIsOn
    @State private var loginItemError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            SettingsCard(title: "Finder Shortcuts") {
                VStack(spacing: 6) {
                    ForEach(ShortcutAction.allCases, id: \.self) { action in
                        ShortcutRecorderRow(action: action, store: shortcuts)
                    }
                    if let conflict = shortcuts.conflict {
                        Text(conflict)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack(spacing: 8) {
                        Text("Click a shortcut and press the new key combination.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 8)
                        Button("Restore Defaults") { shortcuts.reset() }
                            .controlSize(.small)
                    }
                }
            }

            SettingsCard(title: "HUD") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Restore the last face", isOn: $restoreLastFace)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .onChange(of: restoreLastFace) { _, value in
                            HUDSettings.setRestoreLastFace(value)
                            onSettingsChanged()
                        }
                    Text("When off, the HUD opens the Archicad face, or Bookmarks when Archicad is not installed.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Divider()

                    HStack(spacing: 8) {
                        Text("Archicad RAM refresh")
                            .font(.system(size: 12))
                        Spacer(minLength: 8)
                        Picker("", selection: $refreshInterval) {
                            ForEach(HUDSettings.refreshIntervals, id: \.self) { seconds in
                                Text("\(Int(seconds)) s").tag(seconds)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                        .onChange(of: refreshInterval) { _, value in
                            HUDSettings.setMemoryRefreshInterval(value)
                            onSettingsChanged()
                        }
                    }

                    HStack(spacing: 8) {
                        Text("Launch at Login")
                            .font(.system(size: 12))
                        Spacer(minLength: 8)
                        Toggle("", isOn: $launchAtLogin)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .onChange(of: launchAtLogin) { _, enabled in
                                updateLoginItem(enabled: enabled)
                            }
                    }
                    if SMAppService.mainApp.status == .requiresApproval {
                        Text("Allowed in System Settings, but macOS still wants you to confirm it in Login Items & Extensions.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let loginItemError {
                        Text(loginItemError)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.red)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Permissions".uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                PermissionRows(model: permissions)
                HStack(spacing: 10) {
                    Button("Finder Extensions…") {
                        Permissions.openExtensionsSettings()
                    }
                    .controlSize(.small)
                    .help("Enable Apoché's Finder extension in Login Items & Extensions")
                    Spacer()
                    Button("Show Onboarding…", action: onShowOnboarding)
                        .controlSize(.small)
                }
            }

            SettingsCard(title: "About") {
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(versionString)
                            .font(.system(size: 12, weight: .semibold))
                        Text(bundleIdentifier)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer(minLength: 8)
                    Button("Reveal Data Folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([AppDelegate.dataDirectoryURL()])
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(22)
        .frame(width: 520)
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 18, weight: .semibold))
            Text("Apoché Settings")
                .font(.system(size: 18, weight: .semibold))
        }
    }

    private var versionString: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "Apoché \(version) (\(build))"
    }

    private var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? "com.pavel.apoche"
    }

    private func refresh() {
        permissions.refresh()
        launchAtLogin = Self.loginItemIsOn
        restoreLastFace = HUDSettings.restoreLastFace
        refreshInterval = HUDSettings.memoryRefreshInterval
    }

    /// A registered item that macOS still wants approved is on, not off —
    /// showing Off there made the toggle throw "already registered".
    private static var loginItemIsOn: Bool {
        switch SMAppService.mainApp.status {
        case .enabled, .requiresApproval: return true
        default: return false
        }
    }

    private func updateLoginItem(enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemError = nil
        } catch {
            loginItemError = "Could not update Login Items: \(error.localizedDescription)"
            launchAtLogin = Self.loginItemIsOn
        }
    }
}

// MARK: - Shortcut recorder

private struct ShortcutRecorderRow: View {
    let action: ShortcutAction
    @ObservedObject var store: ShortcutStore

    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 14)

            Text(action.title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)

            Spacer(minLength: 8)

            Button {
                recording ? stopRecording() : startRecording()
            } label: {
                Text(recording ? "Press keys…" : store.settings[action].display)
                    .font(.system(size: 10.5, design: .monospaced))
                    .frame(minWidth: 76)
            }
            .controlSize(.small)
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(recording ? Color.accentColor : Color.clear, lineWidth: 1.5)
            )
        }
        .onDisappear { stopRecording() }
    }

    private var symbol: String {
        switch action {
        case .copyPath: return "doc.on.doc"
        case .pastePath: return "doc.on.clipboard"
        case .mergeWindows: return "rectangle.on.rectangle"
        }
    }

    private func startRecording() {
        stopRecording()
        recording = true
        store.suspend()

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Escape cancels without changing anything.
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }

            guard let shortcut = Shortcut(event: event) else {
                NSSound.beep()
                return nil
            }

            if store.set(shortcut, for: action) {
                stopRecording()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stopRecording() {
        guard recording || monitor != nil else { return }
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        recording = false
        store.resume()
    }
}

// MARK: - Cards

private struct SettingsCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.secondary)

            content
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
        }
    }
}

// MARK: - Window

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?

    /// Builds the window without ordering it in, for `--selftest`.
    func isConfigured() -> Bool {
        let window = makeWindow(
            onShowOnboarding: {},
            onSettingsChanged: {}
        )
        let width = window.contentViewController?.view.fittingSize.width ?? 0
        return window.styleMask.contains(.titled)
            && window.styleMask.contains(.closable)
            && !window.isReleasedWhenClosed
            && abs(width - 520) < 1
    }

    func show(onShowOnboarding: @escaping () -> Void,
              onSettingsChanged: @escaping () -> Void) {
        if window == nil {
            let window = makeWindow(
                onShowOnboarding: onShowOnboarding,
                onSettingsChanged: onSettingsChanged
            )
            window.center()
            self.window = window
        }
        AppActivation.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    private func makeWindow(onShowOnboarding: @escaping () -> Void,
                            onSettingsChanged: @escaping () -> Void) -> NSWindow {
        let root = SettingsView(onShowOnboarding: onShowOnboarding,
                                onSettingsChanged: onSettingsChanged)
        let hosting = NSHostingController(rootView: root)
        let window = NSWindow(contentViewController: hosting)
        window.title = "Apoché Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        hosting.view.layoutSubtreeIfNeeded()
        window.setContentSize(hosting.view.fittingSize)
        return window
    }
}
