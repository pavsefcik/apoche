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

    @StateObject private var permissions = OnboardingModel()
    @State private var launcher = Settings.shared.launcher
    @State private var searchRemap = Settings.shared.searchRemapEnabled
    @State private var searchTrigger = Settings.shared.searchTrigger
    @State private var archicadInstalled = Archicad.isInstalled()

    @State private var openMode = OpenPreference.mode

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(title: "Shortcuts") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("Open the HUD")
                            .font(.system(size: 11, weight: .medium))
                        Spacer(minLength: 8)
                        ShortcutRecorder(combo: $launcher,
                                         validate: { HotKeyValidation.conflict(for: $0) }) { [self] in
                            applyLauncher()
                        }
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("Search in ArchiCAD")
                                .font(.system(size: 11, weight: .medium))
                            Spacer(minLength: 8)
                            Toggle("", isOn: $searchRemap)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .onChange(of: searchRemap) { _, on in
                                    applySearchRemap(on)
                                }
                            ShortcutRecorder(combo: $searchTrigger,
                                             validate: { HotKeyValidation.searchRemapConflict(for: $0) }) { [self] in
                                applySearchTrigger()
                            }
                            .disabled(!searchRemap || !archicadInstalled)
                        }
                        Text(searchRemapExplanation)
                            .font(.system(size: 10.5))
                            .foregroundStyle(needsAccessibility ? Color.orange : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .disabled(!archicadInstalled)
                    .opacity(archicadInstalled ? 1 : 0.55)
                }
            }

            SettingsCard(title: "Opening") {
                HStack(spacing: 12) {
                    Text("Open folders in")
                        .font(.system(size: 12))
                    Spacer(minLength: 8)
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
                }
            }

            SettingsCard(title: "Bookmarks") {
                VStack(spacing: 6) {
                    dataRow(for: .savedPaths, noun: "path") {
                        clear(.savedPaths)
                    }
                    .help("Removes every unpinned saved path; pinned entries stay.")
                    Divider()
                    dataRow(for: .copies, noun: "copy") {
                        clear(.copies)
                    }
                    .help("Removes every unpinned copy; pinned entries stay.")
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Permissions".uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                PermissionRows(model: permissions)
                HStack(spacing: 10) {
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
                        Text("Created by Pavel \u{0160}ef\u{010D}\u{00ED}k")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Link("pavelsefcik.com",
                             destination: URL(string: "https://pavelsefcik.com")!)
                            .font(.system(size: 10.5))
                    }
                    Spacer(minLength: 8)
                    Button("Reveal Data Folder (for Export/Import)") {
                        NSWorkspace.shared.activateFileViewerSelecting([AppDelegate.dataDirectoryURL()])
                    }
                    .controlSize(.small)
                    .help("Copy the folder out to back up; copy the files back in to restore.")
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

    private enum DataKind { case savedPaths, copies }

    private func counts(for kind: DataKind) -> (total: Int, pinned: Int, unpinned: Int) {
        switch kind {
        case .savedPaths:
            let all = BookmarkStore.shared.bookmarks
            let pinned = all.filter(\.pinned).count
            return (all.count, pinned, all.count - pinned)
        case .copies:
            let all = CopyHistoryStore.shared.rows
            let pinned = all.filter { $0.entry.pinned }.count
            return (all.count, pinned, all.count - pinned)
        }
    }

    private func dataRow(
        for kind: DataKind,
        noun: String,
        perform: @escaping () -> Void
    ) -> some View {
        let counts = counts(for: kind)
        return HStack(spacing: 8) {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text("\(counts.total) \(plural(noun, count: counts.total)) · \(counts.pinned) pinned · \(counts.unpinned) unpinned")
                .font(.system(size: 12))
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("Clear All Unpinned", action: perform)
                .controlSize(.small)
                .disabled(counts.unpinned == 0)
        }
    }

    private func plural(_ noun: String, count: Int) -> String {
        switch noun {
        case "copy": return count == 1 ? "copy" : "copies"
        case "path": return count == 1 ? "path" : "paths"
        default: return count == 1 ? noun : noun + "s"
        }
    }

    /// Clearing a history is not destructive to anything but the history, so it
    /// happens on the click: a confirmation sheet for "throw away my clipboard
    /// log" only taught people to dismiss it.
    private func clear(_ kind: DataKind) {
        switch kind {
        case .savedPaths: try? BookmarkStore.shared.clear()
        case .copies: CopyHistoryStore.shared.clear()
        }
        // Redraw the counts (they are read straight from the stores).
        refresh()
    }

    private var versionString: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        return "Apoché \(version)"
    }

    private func refresh() {
        permissions.refresh()
        openMode = OpenPreference.mode
        launcher = Settings.shared.launcher
        searchRemap = Settings.shared.searchRemapEnabled
        searchTrigger = Settings.shared.searchTrigger
        archicadInstalled = Archicad.isInstalled()
    }

    private var needsAccessibility: Bool {
        archicadInstalled && searchRemap && !permissions.accessibility
    }

    private var searchRemapExplanation: String {
        guard archicadInstalled else {
            return L("ArchiCAD not found")
        }
        guard searchRemap else {
            return L("Off. Archicad's own search shortcut is left alone.")
        }
        let sentence = L("While Archicad is in front, \(searchTrigger.display) opens its search. Apoch\u{00E9} sends \(KeyCombo.searchTargetDefault.display) instead.")
        if needsAccessibility {
            return L("Needs Accessibility permission. ") + sentence
        }
        return sentence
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

    private func applySearchTrigger() {
        Settings.shared.searchTrigger = searchTrigger
        AppDelegate.shared?.updateSearchRemap()
    }

    private func applySearchRemap(_ enabled: Bool) {
        Settings.shared.searchRemapEnabled = enabled
        AppDelegate.shared?.updateSearchRemap()
    }

}

// MARK: - Shortcut recorder

/// Records one combination. The validation closure differs per target: the HUD
/// launcher refuses anything another registration owns, the Archicad remap only
/// avoids the launcher and a bare key.
private struct ShortcutRecorder: View {
    @Binding var combo: KeyCombo
    let validate: (KeyCombo) -> String?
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

            if let conflict = validate(candidate) {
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
    private var deactivationObserver: NSObjectProtocol?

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
        if let window {
            // Settings must open on top of whatever is in front, even when
            // macOS declines to activate the accessory app first. Floating
            // only while the app is active: switching away lowers it back so
            // it does not hover over other apps forever.
            window.level = .floating
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
        if deactivationObserver == nil {
            deactivationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.window?.level = .normal }
            }
        }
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
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hosting.view.layoutSubtreeIfNeeded()
        window.setContentSize(hosting.view.fittingSize)
        return window
    }
}
