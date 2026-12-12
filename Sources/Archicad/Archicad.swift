import AppKit
import ApplicationServices

// MARK: - Model

struct ACInstance: Identifiable {
    let pid: pid_t
    let bundleID: String
    let project: String
    let workspace: String
    let detail: String
    let isActive: Bool
    let isHidden: Bool
    let readable: Bool
    var memoryBytes: UInt64

    var id: pid_t { pid }

    /// RAM as shown in the list: "4.78 GB RAM", or a dash while unknown.
    var memoryLabel: String {
        memoryBytes > 0 ? ProcessMemory.format(memoryBytes) + " RAM" : "\u{2013}"
    }
}

// MARK: - Discovery / activation

enum Archicad {
    /// Titles of Archicad's floating palettes – never the document window we want.
    private static let paletteTitles: Set<String> = [
        "profil-manager", "navigator", "eigenschaften", "info-box", "info box",
        "werkzeugkasten", "toolbox", "koordinaten", "steuerung", "control box",
        "navigator-vorschau", "vorschau", "schnellauswahl", "paletten",
    ]

    /// Every running Archicad, regardless of version or vendor bundle details.
    static func runningApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { app in
            guard app.activationPolicy == .regular, !app.isTerminated else { return false }
            guard (app.bundleURL?.pathExtension ?? "") == "app" else { return false }
            let name = (app.localizedName ?? "").lowercased()
            let id = (app.bundleIdentifier ?? "").lowercased()
            guard !id.contains("helper") else { return false }
            return name.contains("archicad") || id.hasPrefix("com.graphisoft.archicad")
        }
    }

    static func instances() -> [ACInstance] {
        let trusted = AXIsProcessTrusted()
        let screenAccess = screenRecordingGranted
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let apps = runningApps()
        let memory = ProcessMemory.totals(forRoots: apps.map { $0.processIdentifier })
        var result: [ACInstance] = []

        for app in apps {
            let pid = app.processIdentifier

            // Window titles only exist for windows on the current Space through
            // the Accessibility API. Other Spaces are covered by the window
            // server (needs Screen Recording) and by a small title cache.
            var title = ""
            var sawWindows = false
            if trusted {
                let windows = windowInfo(pid: pid)
                sawWindows = !windows.isEmpty
                title = documentTitle(in: windows)
            }
            if title.isEmpty && screenAccess {
                let windows = cgWindows(pid: pid)
                sawWindows = sawWindows || !windows.isEmpty
                title = documentTitle(in: windows)
            }
            let live = !title.isEmpty

            // An empty title only means "no project" when we could actually
            // see all of the instance's windows; otherwise it sits on another
            // Space and the cache is the best we have.
            let seeEverything = sawWindows || screenAccess

            if live {
                TitleCache.shared.remember(title, for: app)
            } else if sawWindows {
                // Visible here, but no document window: the project was
                // closed. Do not resurrect a stale name from the cache.
                TitleCache.shared.forget(for: app)
            } else if let cached = TitleCache.shared.title(for: app) {
                title = cached
            }

            var project = title
            var workspace = ""
            if let bracket = title.range(of: " [", options: .backwards) {
                project = String(title[..<bracket.lowerBound])
                workspace = String(title[bracket.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "]"))
                workspace = workspace.replacingOccurrences(of: ", Nutzer: ", with: " \u{00B7} ")
                workspace = workspace.replacingOccurrences(of: ", User: ", with: " \u{00B7} ")
            }
            if project.isEmpty {
                if !trusted {
                    project = "Accessibility missing"
                } else if seeEverything {
                    project = "No project open"
                } else {
                    project = "Project on another desktop"
                }
            }
            let detail = workspace.isEmpty ? "PID \(pid)" : "\(workspace)  \u{00B7}  PID \(pid)"

            result.append(ACInstance(pid: pid,
                                     bundleID: app.bundleIdentifier ?? "",
                                     project: project,
                                     workspace: workspace,
                                     detail: detail,
                                     isActive: pid == frontPID,
                                     isHidden: app.isHidden,
                                     readable: live,
                                     memoryBytes: memory[pid] ?? 0))
        }

        result.sort { lhs, rhs in
            if lhs.project == rhs.project { return lhs.pid < rhs.pid }
            return lhs.project.localizedStandardCompare(rhs.project) == .orderedAscending
        }
        return result
    }

    // MARK: - Cross-Space titles

    static var screenRecordingGranted: Bool { CGPreflightScreenCaptureAccess() }

    private static func cgWindows(pid: pid_t) -> [WindowInfo] {
        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        return list.compactMap { window in
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (window[kCGWindowLayer as String] as? Int) == 0
            else { return nil }
            let bounds = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
            let width = (bounds["Width"] as? NSNumber).map { CGFloat(truncating: $0) } ?? 0
            let height = (bounds["Height"] as? NSNumber).map { CGFloat(truncating: $0) } ?? 0
            return WindowInfo(title: window[kCGWindowName as String] as? String ?? "",
                              area: max(width, 0) * max(height, 0),
                              element: nil)
        }
    }

    private static func isPalette(_ title: String) -> Bool {
        let lower = title.lowercased()
        if paletteTitles.contains(lower) { return true }
        return lower.hasSuffix("palette") || lower.hasSuffix("paletten")
    }

    private struct WindowInfo {
        let title: String
        let area: CGFloat
        let element: AXUIElement?
    }

    /// The document window is always the largest window of an instance –
    /// palettes and dialogs are smaller, so their titles never win. An empty
    /// result means there is no document window at all.
    private static func documentTitle(in windows: [WindowInfo]) -> String {
        windows
            .filter { !isPalette($0.title) }
            .max(by: { $0.area < $1.area })?
            .title ?? ""
    }

    private static func documentWindow(in windows: [WindowInfo]) -> WindowInfo? {
        windows.filter { !isPalette($0.title) }.max(by: { $0.area < $1.area })
    }

    private static func windowInfo(pid: pid_t) -> [WindowInfo] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.6)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement]
        else { return [] }

        return windows.map { window in
            var titleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef)
            return WindowInfo(title: (titleRef as? String) ?? "",
                              area: windowArea(window),
                              element: window)
        }
    }

    private static func windowArea(_ window: AXUIElement) -> CGFloat {
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let sizeRef, CFGetTypeID(sizeRef) == AXValueGetTypeID()
        else { return 0 }
        var size = CGSize.zero
        guard AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) else { return 0 }
        return max(size.width, 0) * max(size.height, 0)
    }

    /// Bring an instance to the front, unhide it and raise its document window.
    static func activate(pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        if app.isHidden { app.unhide() }
        // Asking for all windows makes macOS follow the instance to the Space
        // that actually contains it.
        if #available(macOS 14.0, *) {
            app.activate(options: [.activateAllWindows])
        } else {
            app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        }

        // Give the window server a moment, then raise the main document window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
            raiseMainWindow(pid: pid)

            if let app = NSRunningApplication(processIdentifier: pid) {
                let title = documentTitle(in: windowInfo(pid: pid))
                if !title.isEmpty { TitleCache.shared.remember(title, for: app) }
            }
        }
    }

    private static func raiseMainWindow(pid: pid_t) {
        let windows = windowInfo(pid: pid)
        guard let target = documentWindow(in: windows) ?? windows.first,
              let element = target.element
        else { return }
        AXUIElementSetMessagingTimeout(element, 0.6)
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
    }

    /// The AX-exposed document path of an instance, for the Save as Bookmark
    /// prefill. `nil` when the instance has no document window or Accessibility
    /// is missing.
    static func documentPath(pid: pid_t) -> String? {
        let windows = windowInfo(pid: pid)
        guard let window = documentWindow(in: windows) ?? windows.first,
              let element = window.element else { return nil }

        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXDocumentAttribute as CFString, &value) == .success,
              let document = value as? String,
              !document.isEmpty else { return nil }

        if let url = URL(string: document), url.isFileURL {
            let path = url.path(percentEncoded: false)
            return path.isEmpty ? nil : path
        }
        return document.hasPrefix("/") ? document : nil
    }

    /// Whether an Archicad installation exists on disk. This – not "is running" –
    /// decides if the Archicad face and its footer button exist.
    static func isInstalled() -> Bool {
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.graphisoft.archicad") != nil {
            return true
        }
        let fileManager = FileManager.default
        var roots = [URL(fileURLWithPath: "/Applications", isDirectory: true)]
        if let userApplications = fileManager.urls(for: .applicationDirectory, in: .userDomainMask).first {
            roots.append(userApplications)
        }
        return roots.contains { containsArchicadApp(in: $0, depth: 2) }
    }

    // GRAPHISOFT installs into a vendor folder on some machines, so look one
    // level below /Applications but never descend into bundles.
    private static func containsArchicadApp(in directory: URL, depth: Int) -> Bool {
        guard depth >= 0,
              let entries = try? FileManager.default.contentsOfDirectory(
                  at: directory,
                  includingPropertiesForKeys: [.isDirectoryKey],
                  options: [.skipsHiddenFiles])
        else { return false }

        for entry in entries {
            let name = entry.lastPathComponent.lowercased()
            if name.hasSuffix(".app") {
                if name.contains("archicad") { return true }
                continue
            }
            let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDirectory, depth > 0, containsArchicadApp(in: entry, depth: depth - 1) { return true }
        }
        return false
    }

    /// Currently frontmost app is one of our Archicad instances?
    static func frontmostIsArchicad() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        return runningApps().contains(where: { $0.processIdentifier == front.processIdentifier })
    }
}
