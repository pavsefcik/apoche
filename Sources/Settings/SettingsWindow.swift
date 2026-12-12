import AppKit
import ServiceManagement
import SwiftUI

/// The menu-bar menu's Settings… window. Onboarding lives in its own window;
/// this one is the durable place to reopen it and to toggle Launch at Login.
struct SettingsView: View {
    let onShowOnboarding: () -> Void

    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?
    @State private var accessibility = Permissions.hasAccessibility

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 18, weight: .semibold))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Apoché")
                        .font(.system(size: 15, weight: .semibold))
                    Text("v0.1.0 (1)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            HStack(spacing: 8) {
                Image(systemName: accessibility ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(accessibility ? .green : .orange)
                Text(accessibility ? "Accessibility granted" : "Accessibility required")
                    .font(.system(size: 12))
                Spacer()
                Button("Show Onboarding…", action: onShowOnboarding)
                    .controlSize(.small)
            }

            Toggle("Launch at Login", isOn: $launchAtLogin)
                .toggleStyle(.switch)
                .controlSize(.small)
                .onChange(of: launchAtLogin) { _, enabled in
                    updateLoginItem(enabled: enabled)
                }
            if let loginItemError {
                Text(loginItemError)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.red)
            }

            Divider()

            HStack(spacing: 8) {
                Text("Data folder")
                    .font(.system(size: 12))
                Spacer()
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([AppDelegate.dataDirectoryURL()])
                }
                .controlSize(.small)
            }
        }
        .padding(22)
        .frame(width: 420)
        .onAppear {
            accessibility = Permissions.hasAccessibility
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accessibility = Permissions.hasAccessibility
            launchAtLogin = SMAppService.mainApp.status == .enabled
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
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?

    func show(onShowOnboarding: @escaping () -> Void) {
        if window == nil {
            let root = SettingsView(onShowOnboarding: onShowOnboarding)
            let hosting = NSHostingController(rootView: root)
            let window = NSWindow(contentViewController: hosting)
            window.title = "Apoché Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            hosting.view.layoutSubtreeIfNeeded()
            window.setContentSize(hosting.view.fittingSize)
            window.center()
            self.window = window
        }
        AppActivation.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}
