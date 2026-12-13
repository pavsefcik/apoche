import AppKit
import ApplicationServices

/// One row of the Apps face: a window, or an Archicad instance (which is a
/// document window with a project name instead of a raw title).
struct AppWindow: Identifiable {
    let id: String
    let pid: pid_t
    let appName: String
    let icon: NSImage?
    let title: String
    let detail: String
    var memoryBytes: UInt64
    let isActive: Bool
    let isHidden: Bool
    let isArchicad: Bool
    let isMinimized: Bool

    /// RAM as shown in the list: "4.78 GB RAM", or a dash while unknown.
    var memoryLabel: String {
        memoryBytes > 0 ? ProcessMemory.format(memoryBytes) + " RAM" : "\u{2013}"
    }
}

/// Lists every ordinary app's windows and switches to one of them.
///
/// Accessibility is the source of truth for window titles and for raising a
/// specific window; the window server supplies the front-to-back order and the
/// windows AX cannot see (another Space, a hung app). Archicad keeps its own
/// discovery so project names, workspaces and its document-window activation
/// stay exactly as they were.
enum AppWindows {
    // MARK: - Discovery

    static func scan() -> [AppWindow] {
        let apps = runningApps()
        guard !apps.isEmpty else { return [] }

        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let memory = ProcessMemory.totals(forRoots: apps.map(\.processIdentifier))
        let entries = windowServerEntries(for: Set(apps.map(\.processIdentifier)))

        let archicadPids = Set(Archicad.runningApps().map(\.processIdentifier))
        let byPID = Dictionary(uniqueKeysWithValues: apps.map { ($0.processIdentifier, $0) })

        var result: [AppWindow] = []

        // Archicad first, exactly as the face always ordered it.
        if !archicadPids.isEmpty {
            for instance in Archicad.instances() {
                result.append(AppWindow(
                    id: "ac:\(instance.pid)",
                    pid: instance.pid,
                    appName: "ArchiCAD",
                    icon: byPID[instance.pid]?.icon,
                    title: instance.project,
                    detail: instance.detail,
                    memoryBytes: instance.memoryBytes,
                    isActive: instance.isActive,
                    isHidden: instance.isHidden,
                    isArchicad: true,
                    isMinimized: false
                ))
            }
        }

        // Everything else front-to-back. An app's position is its frontmost
        // window's position in the window-server list, so "the app you just
        // left" sits near the top.
        let firstIndex = firstWindowIndex(entries)
        let others = apps
            .filter { !archicadPids.contains($0.processIdentifier) }
            .sorted { lhs, rhs in
                let left = firstIndex[lhs.processIdentifier] ?? Int.max
                let right = firstIndex[rhs.processIdentifier] ?? Int.max
                if left != right { return left < right }
                return (lhs.localizedName ?? "")
                    .localizedStandardCompare(rhs.localizedName ?? "") == .orderedAscending
            }

        for app in others {
            result.append(contentsOf: rows(
                for: app,
                memory: memory[app.processIdentifier] ?? 0,
                front: front,
                entries: entries
            ))
        }
        return result
    }

    /// Every regular app except Apoché itself and helper processes.
    private static func runningApps() -> [NSRunningApplication] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.filter { app in
            guard app.activationPolicy == .regular,
                  !app.isTerminated,
                  app.processIdentifier != ownPID else { return false }
            let bundleID = (app.bundleIdentifier ?? "").lowercased()
            return !bundleID.contains("helper")
        }
    }

    // MARK: - Window server

    private struct WindowServerEntry {
        let number: Int
        let pid: pid_t
        let name: String
        /// Position in the front-to-back list; smaller is closer to the front.
        let index: Int
    }

    private static func windowServerEntries(for pids: Set<pid_t>) -> [WindowServerEntry] {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionAll, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else { return [] }

        var entries: [WindowServerEntry] = []
        for (index, window) in list.enumerated() {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pids.contains(pid),
                  let number = (window[kCGWindowNumber as String] as? NSNumber)?.intValue
            else { continue }

            let bounds = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
            let width = (bounds["Width"] as? NSNumber).map { CGFloat(truncating: $0) } ?? 0
            let height = (bounds["Height"] as? NSNumber).map { CGFloat(truncating: $0) } ?? 0
            // Skip tooltips, shadows and other slivers that still sit at layer 0.
            guard width >= 60, height >= 40 else { continue }

            entries.append(WindowServerEntry(
                number: number,
                pid: pid,
                // Present only with Screen Recording; a bonus, never required.
                name: window[kCGWindowName as String] as? String ?? "",
                index: index
            ))
        }
        return entries
    }

    private static func firstWindowIndex(_ entries: [WindowServerEntry]) -> [pid_t: Int] {
        var result: [pid_t: Int] = [:]
        for entry in entries {
            if let existing = result[entry.pid], existing <= entry.index { continue }
            result[entry.pid] = entry.index
        }
        return result
    }

    // MARK: - Accessibility

    private struct AXWindow {
        let title: String
        let role: String
        let minimized: Bool
        let standard: Bool
        let area: CGFloat
    }

    private static func axWindows(pid: pid_t) -> [AXWindow] {
        guard AXIsProcessTrusted() else { return [] }

        let application = AXUIElementCreateApplication(pid)
        // Short on purpose: one hung app must not hold up the whole face.
        AXUIElementSetMessagingTimeout(application, 0.15)

        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            application,
            kAXWindowsAttribute as CFString,
            &value
        ) == .success,
        let windows = value as? [AXUIElement]
        else { return [] }

        return windows.map { window in
            AXUIElementSetMessagingTimeout(window, 0.15)
            return AXWindow(
                title: string(window, kAXTitleAttribute) ?? "",
                role: string(window, kAXRoleAttribute) ?? "",
                minimized: flag(window, kAXMinimizedAttribute) ?? false,
                standard: (string(window, kAXSubroleAttribute) ?? "") == "AXStandardWindow",
                area: size(window, kAXSizeAttribute).map {
                    max($0.width, 0) * max($0.height, 0)
                } ?? 0
            )
        }
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute as CFString,
            &value
        ) == .success else { return nil }
        return value as? String
    }

    private static func flag(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute as CFString,
            &value
        ) == .success, let value else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    private static func size(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute as CFString,
            &value
        ) == .success,
        let value,
        CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }

        var size = CGSize.zero
        guard AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
        return size
    }

    // MARK: - Rows per app

    private static func rows(
        for app: NSRunningApplication,
        memory: UInt64,
        front: pid_t?,
        entries: [WindowServerEntry]
    ) -> [AppWindow] {
        let pid = app.processIdentifier
        let appName = app.localizedName ?? app.bundleIdentifier ?? "App"
        let icon = app.icon
        let appEntries = entries.filter { $0.pid == pid }

        let windows = axWindows(pid: pid).filter { $0.role == "AXWindow" }
        let preferred = windows.filter(\.standard)
        let usable = (preferred.isEmpty ? windows : preferred).filter { !$0.title.isEmpty }

        var rows: [AppWindow] = []
        var matchedNames: Set<String> = []

        for (index, window) in usable.prefix(25).enumerated() {
            let entry = appEntries.first { !$0.name.isEmpty && $0.name == window.title }
                ?? appEntries.first {
                    !$0.name.isEmpty
                        && $0.name.caseInsensitiveCompare(window.title) == .orderedSame
                }
            if let entry { matchedNames.insert(entry.name.lowercased()) }

            rows.append(AppWindow(
                id: entry.map { "cg:\($0.number)" } ?? "ax:\(pid):\(index)",
                pid: pid,
                appName: appName,
                icon: icon,
                title: window.title,
                detail: "\(appName)  \u{00B7}  PID \(pid)",
                memoryBytes: memory,
                isActive: pid == front,
                isHidden: app.isHidden,
                isArchicad: false,
                isMinimized: window.minimized
            ))
        }

        // Windows only the window server knows about (another Space, or an app
        // whose AX tree was not readable). Named ones are real rows; anonymous
        // ones would all read "Untitled window", so the app gets one row.
        let unnamedEntries = appEntries.filter {
            $0.name.isEmpty && !matchedNames.contains("")
        }
        let namedEntries = appEntries.filter {
            !$0.name.isEmpty && !matchedNames.contains($0.name.lowercased())
        }

        if !namedEntries.isEmpty {
            for entry in namedEntries.prefix(25) {
                rows.append(AppWindow(
                    id: "cg:\(entry.number)",
                    pid: pid,
                    appName: appName,
                    icon: icon,
                    title: entry.name,
                    detail: "\(appName)  \u{00B7}  PID \(pid)",
                    memoryBytes: memory,
                    isActive: pid == front,
                    isHidden: app.isHidden,
                    isArchicad: false,
                    isMinimized: false
                ))
            }
        } else if rows.isEmpty, !unnamedEntries.isEmpty {
            rows.append(appRow(app, memory: memory, front: front, appName: appName))
        }

        guard !rows.isEmpty else { return [] }

        // Front-to-back within the app; windows AX knows but the window server
        // does not (another Space) keep their order after them.
        let order = Dictionary(
            uniqueKeysWithValues: appEntries.map { ($0.number, $0.index) }
        )
        return rows.sorted { lhs, rhs in
            let left = cgNumber(lhs.id).flatMap { order[$0] } ?? Int.max
            let right = cgNumber(rhs.id).flatMap { order[$0] } ?? Int.max
            if left != right { return left < right }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    private static func appRow(
        _ app: NSRunningApplication,
        memory: UInt64,
        front: pid_t?,
        appName: String
    ) -> AppWindow {
        AppWindow(
            id: "app:\(app.processIdentifier)",
            pid: app.processIdentifier,
            appName: appName,
            icon: app.icon,
            title: appName,
            detail: "PID \(app.processIdentifier)",
            memoryBytes: memory,
            isActive: app.processIdentifier == front,
            isHidden: app.isHidden,
            isArchicad: false,
            isMinimized: false
        )
    }

    private static func cgNumber(_ id: String) -> Int? {
        guard id.hasPrefix("cg:") else { return nil }
        return Int(id.dropFirst(3))
    }

    // MARK: - Activation

    /// Bring the row's window to the front, unhiding the app and unminimizing
    /// the window first. Archicad keeps its document-window activation.
    static func activate(_ window: AppWindow) {
        if window.isArchicad {
            Archicad.activate(pid: window.pid)
            return
        }

        guard let app = NSRunningApplication(processIdentifier: window.pid) else { return }
        if app.isHidden { app.unhide() }
        if #available(macOS 14.0, *) {
            app.activate(options: [.activateAllWindows])
        } else {
            app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        }

        // Give the app a moment to come forward, then raise the exact window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
            raise(window)
        }
    }

    private static func raise(_ window: AppWindow) {
        guard AXIsProcessTrusted() else { return }

        let application = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(application, 0.6)

        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            application,
            kAXWindowsAttribute as CFString,
            &value
        ) == .success,
        let windows = value as? [AXUIElement],
        !windows.isEmpty
        else { return }

        let candidates = windows.map { element -> (element: AXUIElement, title: String, area: CGFloat) in
            AXUIElementSetMessagingTimeout(element, 0.6)
            return (
                element,
                string(element, kAXTitleAttribute) ?? "",
                size(element, kAXSizeAttribute).map { max($0.width, 0) * max($0.height, 0) } ?? 0
            )
        }

        let target: AXUIElement?
        if window.title == window.appName {
            // A row that only stands for the app: its largest window is the one
            // a switch should land on.
            target = candidates.max { $0.area < $1.area }?.element
        } else {
            target = candidates.first { $0.title == window.title }?.element
                ?? candidates.first {
                    $0.title.caseInsensitiveCompare(window.title) == .orderedSame
                }?.element
                ?? candidates.max { $0.area < $1.area }?.element
        }

        guard let target else { return }
        AXUIElementSetMessagingTimeout(target, 0.6)

        if flag(target, kAXMinimizedAttribute) == true {
            AXUIElementSetAttributeValue(
                target,
                kAXMinimizedAttribute as CFString,
                kCFBooleanFalse
            )
        }
        AXUIElementPerformAction(target, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
    }
}
