import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

/// The app's real Settings window: the HUD shortcut, HUD preferences,
/// permission rows shared with onboarding, and About. The window title already
/// says Apoché Settings, so the content does not repeat it.
struct SettingsView: View {
    let onShowOnboarding: () -> Void
    let onSettingsChanged: () -> Void
    let onShowBookmarks: () -> Void

    @StateObject private var permissions = OnboardingModel()
    @State private var launcher = Settings.shared.launcher

    @State private var restoreLastFace = HUDSettings.restoreLastFace
    @State private var refreshInterval = HUDSettings.memoryRefreshInterval
    @State private var launchAtLogin = SettingsView.loginItemIsOn
    @State private var openMode = OpenPreference.mode
    @State private var loginItemError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(title: "HUD Shortcut") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("Open the HUD")
                            .font(.system(size: 11, weight: .medium))
                        Spacer(minLength: 8)
                        LauncherRecorder(combo: $launcher) { [self] in
                            applyLauncher()
                        }
                    }
                    Text("The only shortcut Apoché records. Copy Path is \u{2325}\u{2318}C \u{2014} macOS's own \u{2014} and appears in the HUD footer.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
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

            SettingsCard(title: "Opening") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Open folders from bookmarks and path history in")
                        .font(.system(size: 12))
                    Picker("", selection: $openMode) {
                        ForEach(OpenMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .onChange(of: openMode) { _, mode in
                        OpenPreference.set(mode)
                        onSettingsChanged()
                    }
                    Text(Permissions.hasAccessibility
                         ? "New tabs open in the front Finder window. \u{2318}\u{21A9} always asks for the other one."
                         : "New tabs need Accessibility access. Without it, folders open in a new window.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            SettingsCard(title: "Bookmarks") {
                VStack(spacing: 6) {
                    dataRow(count(for: .bookmarks), "bookmark", "Manage") {
                        onShowBookmarks()
                    }
                    Divider()
                    dataRow(count(for: .paths), "copied path", "Clear All") {
                        clear(.paths)
                    }
                    Divider()
                    dataRow(count(for: .copies), "copy", "Clear All") {
                        clear(.copies)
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

    // MARK: Data rows

    private enum DataKind { case bookmarks, paths, copies }

    private func count(for kind: DataKind) -> Int {
        switch kind {
        case .bookmarks: return BookmarkStore.shared.bookmarks.count
        case .paths: return HistoryStore.shared.entries.count
        case .copies: return CopyHistoryStore.shared.rows.count
        }
    }

    private func dataRow(_ count: Int, _ noun: String, _ action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text("\(count) \(noun)\(count == 1 ? "" : "s")")
                .font(.system(size: 12))
            Spacer(minLength: 8)
            Button(action, action: perform)
                .controlSize(.small)
                .disabled(count == 0)
        }
    }

    private func clear(_ kind: DataKind) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        switch kind {
        case .bookmarks:
            alert.messageText = "Delete all bookmarks?"
            alert.informativeText = "\(count(for: .bookmarks)) entries. The files themselves are not touched."
        case .paths:
            alert.messageText = "Clear the path history?"
            alert.informativeText = "\(count(for: .paths)) entries."
        case .copies:
            alert.messageText = "Clear the copy history?"
            alert.informativeText = "\(count(for: .copies)) entries."
        }
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        switch kind {
        case .bookmarks: try? BookmarkStore.shared.clearAll()
        case .paths: HistoryStore.shared.clear()
        case .copies: CopyHistoryStore.shared.clear()
        }
        // Redraw the counts (they are read straight from the stores).
        refresh()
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
        openMode = OpenPreference.mode
        launcher = Settings.shared.launcher
    }

    /// A registered item that macOS still wants approved is on, not off —
    /// showing Off there made the toggle throw "already registered".
    private static var loginItemIsOn: Bool {
        switch SMAppService.mainApp.status {
        case .enabled, .requiresApproval: return true
        default: return false
        }
    }

    private func applyLauncher() {
        Settings.shared.launcher = launcher
        AppDelegate.shared?.reloadHotKeys()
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

// MARK: - Launcher recorder

/// Records the HUD combination. Separate from the old Finder recorders because
/// there is exactly one combination to record and it lives in `Settings`, next
/// to the global hot key that uses it.
private struct LauncherRecorder: View {
    @Binding var combo: KeyCombo
    let onChange: () -> Void

    @State private var recording = false
    @State private var monitor: Any?
    @State private var message: String?

    var body: some View {
        HStack(spacing: 6) {
            if let message {
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
            Button {
                recording ? stopRecording() : startRecording()
            } label: {
                Text(recording ? "Press keys…" : combo.display)
                    .font(.system(size: 10.5, design: .monospaced))
                    .frame(minWidth: 76)
            }
            .controlSize(.small)
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(recording ? Color.accentColor : Color.clear, lineWidth: 1.5)
            )
            .help("Click, then press the new combination. Escape cancels.")
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        stopRecording()
        recording = true
        message = nil
        // The registered hot key must not fire for the combination being typed.
        AppDelegate.shared?.suspendHotKeys()

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }

            var flags: UInt32 = 0
            if event.modifierFlags.contains(.command) { flags |= UInt32(cmdKey) }
            if event.modifierFlags.contains(.option) { flags |= UInt32(optionKey) }
            if event.modifierFlags.contains(.control) { flags |= UInt32(controlKey) }
            if event.modifierFlags.contains(.shift) { flags |= UInt32(shiftKey) }
            guard flags != 0,
                  let characters = event.charactersIgnoringModifiers,
                  characters.count == 1 else {
                NSSound.beep()
                return nil
            }

            let candidate = KeyCombo(
                keyCode: UInt32(event.keyCode),
                carbonModifiers: flags
            )

            if let conflict = HotKeyValidation.conflict(for: candidate) {
                message = conflict
                NSSound.beep()
                return nil
            }

            combo = candidate
            stopRecording()
            onChange()
            return nil
        }
    }

    private func stopRecording() {
        guard recording || monitor != nil else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        AppDelegate.shared?.resumeHotKeys()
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
            onSettingsChanged: {},
            onShowBookmarks: {}
        )
        let width = window.contentViewController?.view.fittingSize.width ?? 0
        return window.styleMask.contains(.titled)
            && window.styleMask.contains(.closable)
            && !window.isReleasedWhenClosed
            && abs(width - 520) < 1
    }

    func show(onShowOnboarding: @escaping () -> Void,
              onSettingsChanged: @escaping () -> Void,
              onShowBookmarks: @escaping () -> Void) {
        if window == nil {
            let window = makeWindow(
                onShowOnboarding: onShowOnboarding,
                onSettingsChanged: onSettingsChanged,
                onShowBookmarks: onShowBookmarks
            )
            window.center()
            self.window = window
        }
        AppActivation.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    private func makeWindow(onShowOnboarding: @escaping () -> Void,
                            onSettingsChanged: @escaping () -> Void,
                            onShowBookmarks: @escaping () -> Void) -> NSWindow {
        let root = SettingsView(onShowOnboarding: onShowOnboarding,
                                onSettingsChanged: onSettingsChanged,
                                onShowBookmarks: onShowBookmarks)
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
