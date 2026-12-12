import AppKit

// MARK: - Finder selection

/// Reads the selection and the displayed folder of Finder’s front window. This
/// is what “Add Bookmark” prefills when it is invoked from the menu bar or its
/// hot key, so the item the user just clicked in Finder is the one that gets
/// saved.
///
/// Finder reports sidebar picks and unmounted network shares differently from
/// ordinary file selections, and one unreadable item used to throw away the
/// whole result. The script therefore records every candidate separately and
/// never lets one failure abort the rest.
@MainActor
enum FinderSelection {
    struct Items {
        var paths: [String] = []
        var urls: [String] = []
        var names: [String] = []

        var isEmpty: Bool { paths.isEmpty && urls.isEmpty && names.isEmpty }
    }

    struct Location {
        let selection: Items
        let target: Items
        /// Finder’s `insertion location`: where its own File › New commands
        /// would create something. Unlike the front window’s target this also
        /// resolves to the desktop when the desktop is the active surface.
        let insertionPath: String?
        let raw: [String]
        /// The path or URL the editor should start with, if there is one.
        let path: String?
        /// Where `path` came from, for the log.
        let source: String
        /// What Finder reported as selected, and the first error it raised while
        /// reading the selection. A selection that cannot be read and a
        /// selection that is empty are different failures, and the log has to
        /// say which one happened.
        var selectionCount: Int? = nil
        var selectionIssue: String? = nil
    }

    static func location() -> Location {
        let source = """
        set output to {}
        tell application "Finder"
            -- Outside every try: an Automation denial must surface as an error
            -- instead of quietly looking like an empty selection.
            set finderName to name
            -- The selection is read on its own first, so a coercion failure names
            -- itself in the log instead of looking like "nothing selected".
            try
                set selectionCount to (count of (selection))
                set end of output to "SC|" & (selectionCount as text)
            on error errMsg number errNum
                set selectionCount to 0
                set end of output to "SE|" & (errNum as text) & "|" & errMsg
            end try
            if selectionCount > 0 then
                try
                    set seen to 0
                    repeat with anItem in (selection)
                        set seen to seen + 1
                        if seen > 8 then exit repeat
                        try
                            set end of output to "SP|" & (POSIX path of (anItem as alias))
                        on error errMsg number errNum
                            set end of output to "SX|" & (seen as text) & "|" & (errNum as text) & "|" & errMsg
                        end try
                        try
                            set end of output to "SU|" & (URL of anItem as text)
                        end try
                        try
                            set end of output to "SN|" & (name of anItem as text)
                        end try
                    end repeat
                on error errMsg number errNum
                    set end of output to "SE|" & (errNum as text) & "|" & errMsg
                end try
            end if
            try
                set wTarget to target of front Finder window
                try
                    set end of output to "TP|" & (POSIX path of (wTarget as alias))
                end try
                try
                    set end of output to "TU|" & (URL of wTarget as text)
                end try
                try
                    set end of output to "TN|" & (name of wTarget as text)
                end try
            end try
            try
                set end of output to "IL|" & (POSIX path of (insertion location as alias))
            end try
        end tell
        return output
        """

        guard let script = NSAppleScript(source: source) else {
            return Location(selection: Items(), target: Items(), insertionPath: nil, raw: [], path: nil, source: "script unavailable")
        }

        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)

        if let error {
            // -1743: Automation not allowed. -1728: no selection or window.
            // Neither is worth an alert; the editor stays empty.
            AppDelegate.log("Finder location unavailable: \(error)")
            return Location(selection: Items(), target: Items(), insertionPath: nil, raw: [], path: nil, source: "unavailable")
        }

        var selection = Items()
        var target = Items()
        var insertionPath: String?
        var raw: [String] = []
        var selectionCount: Int?
        var selectionIssue: String?

        if result.numberOfItems > 0 {
            for index in 1...result.numberOfItems {
                guard let line = result.atIndex(index)?.stringValue, line.count > 3 else { continue }
                raw.append(line)

                let tag = String(line.prefix(3))
                let value = String(line.dropFirst(3))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { continue }

                switch tag {
                case "SP|": selection.paths.append(value)
                case "SU|": selection.urls.append(value)
                case "SN|": selection.names.append(value)
                case "TP|": target.paths.append(value)
                case "TU|": target.urls.append(value)
                case "TN|": target.names.append(value)
                case "IL|": if insertionPath == nil { insertionPath = value }
                case "SC|": selectionCount = Int(value)
                case "SE|", "SX|": if selectionIssue == nil { selectionIssue = "\(tag) \(value)" }
                default: break
                }
            }
        }

        // AppleScript's selection is empty whenever Finder is not frontmost,
        // which is always the case while the HUD is up. Fall back to the
        // accessibility tree, which sees the rows regardless of activation.
        var usedAccessibility = false
        if selection.isEmpty {
            let ax = FinderAX.selection()
            usedAccessibility = !ax.urls.isEmpty || !ax.names.isEmpty

            // Rows without an AXURL are known by name only; they sit directly in
            // the window's folder, so that is where the path comes from. On the
            // desktop there is no window, and `insertion location` is what says
            // which folder the icons belong to.
            let folder = target.paths.compactMap(Bookmark.normalizedPath).first
                ?? insertionPath.flatMap(Bookmark.normalizedPath)
            let folderName = folder.map { ($0 as NSString).lastPathComponent }
            for url in ax.urls {
                if url.isFileURL {
                    selection.paths.append(url.path)
                } else {
                    selection.urls.append(url.absoluteString)
                }
                raw.append("AS|\(url.absoluteString)")
            }
            for name in ax.names {
                raw.append("AN|\(name)")
                guard let folder else {
                    selection.names.append(name)
                    continue
                }
                let path = (folder as NSString).appendingPathComponent(name)
                // Finder's sidebar highlights the folder the window is already
                // showing. Read as a selection it is that folder's own name
                // *inside itself*, which is not a real entry — and it would win
                // over the actual row the user picked.
                if name == folderName, !FileManager.default.fileExists(atPath: path) {
                    raw.append("AXD|\(path)")
                    continue
                }
                selection.paths.append(path)
            }

            // A candidate that is not on disk must not beat one that is: an
            // unresolved row, or a stale path next to a real selection.
            if selection.paths.count > 1 {
                let onDisk = selection.paths.filter {
                    Bookmark.normalizedPath($0).map {
                        FileManager.default.fileExists(atPath: $0)
                    } ?? false
                }
                if !onDisk.isEmpty, onDisk.count != selection.paths.count {
                    raw.append("AXF|kept \(onDisk.count) of \(selection.paths.count) on disk")
                    selection.paths = onDisk
                }
            }

            // A pick in the sidebar (or Finder's own "current folder" row)
            // points at the window's folder. When the file list has a selection
            // too, that is the one the user chose, so drop the folder itself.
            if let folder, selection.paths.count > 1 {
                let named = selection.paths.filter {
                    Bookmark.normalizedPath($0) != folder
                }
                if !named.isEmpty { selection.paths = named }
            }

            if !usedAccessibility {
                raw.append("AX|no selected rows (scanned \(ax.scannedNodes) nodes)")
            }
            raw.append(contentsOf: ax.debug.map { "AXW|\($0)" })
        }

        let chosen = choose(selection: selection, target: target, insertionPath: insertionPath)
        // The source string is what the log shows; say when the rows came from
        // accessibility instead of AppleScript.
        let chosenSource = usedAccessibility && chosen.source.hasPrefix("Finder selection")
            ? "\(chosen.source) (accessibility)"
            : chosen.source
        return Location(
            selection: selection,
            target: target,
            insertionPath: insertionPath,
            raw: raw,
            path: chosen.path,
            source: chosenSource,
            selectionCount: selectionCount,
            selectionIssue: selectionIssue
        )
    }

    /// The selection is the truth. Only when it has nothing usable is the
    /// window’s own location used — which is what makes a folder picked in the
    /// sidebar and a server picked in the server list work.
    private static func choose(
        selection: Items,
        target: Items,
        insertionPath: String? = nil
    ) -> (path: String?, source: String) {
        let server = serverInfo(from: target)

        // 1. A normal selection. A missing `/Volumes/…` path inside a server
        //    window means the share is not mounted: keep it as a URL instead
        //    of a path that cannot be opened.
        for raw in selection.paths {
            guard let path = Bookmark.normalizedPath(raw) else { continue }
            if let server,
               path.hasPrefix("/Volumes/"),
               !FileManager.default.fileExists(atPath: path) {
                let name = URL(fileURLWithPath: path).lastPathComponent
                if let url = networkShareURL(scheme: server.scheme, host: server.host, name: name) {
                    return (url, "rebuilt from an unmounted /Volumes selection")
                }
            }
            return (path, "Finder selection")
        }

        // 2. Finder sometimes exposes a URL where it refuses a POSIX path.
        for raw in selection.urls {
            if let url = Bookmark.networkURL(raw) { return (url, "Finder selection URL") }
            if let path = Bookmark.normalizedPath(raw) { return (path, "Finder selection URL") }
        }

        // 3. A share selected in a server browser window: its name is the
        //    share, the window’s URL or title is the server.
        if let server, let name = selection.names.first,
           let url = networkShareURL(scheme: server.scheme, host: server.host, name: name) {
            return (url, "rebuilt share URL from the selection name")
        }

        // 4. Nothing selected: use the folder the front window is showing
        //    (a sidebar pick leaves the content selection empty).
        for raw in target.paths {
            guard let path = Bookmark.normalizedPath(raw) else { continue }
            if FileManager.default.fileExists(atPath: path) {
                return (path, "Finder window")
            }
        }

        // 5. The window itself is a network location.
        for raw in target.urls {
            if let url = Bookmark.networkURL(raw) { return (url, "Finder window URL") }
            if let path = Bookmark.normalizedPath(raw) { return (path, "Finder window URL") }
        }

        // 6. The displayed folder is on a volume that is not mounted right now.
        for raw in target.paths {
            if let path = Bookmark.normalizedPath(raw) { return (path, "Finder window") }
        }

        // 7. A server window with nothing selected: bookmark the server.
        if let server,
           let url = networkShareURL(scheme: server.scheme, host: server.host, name: nil) {
            return (url, "server from the Finder window")
        }

        // 8. No window at all — the desktop is the active surface. Its
        //    `insertion location` is the Desktop folder (or the folder shown
        //    when Finder has no window).
        if let insertionPath, let path = Bookmark.normalizedPath(insertionPath),
           FileManager.default.fileExists(atPath: path) {
            return (path, "Finder insertion location")
        }

        return (nil, "none")
    }

    /// The server a Finder browser window points at. Its URL is authoritative;
    /// the window title is the fallback, but only when it is an IP address — a
    /// folder called `example.com` must not turn into an SMB bookmark.
    private static func serverInfo(from items: Items) -> (scheme: String, host: String)? {
        for raw in items.urls {
            guard let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(),
                  Bookmark.networkSchemes.contains(scheme),
                  let host = url.host,
                  !host.isEmpty else { continue }
            return (scheme, host)
        }

        for raw in items.names {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if isIPv4(name) { return ("smb", name) }
        }

        return nil
    }

    private static func networkShareURL(scheme: String, host: String, name: String?) -> String? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        if let name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                components.path = "/" + trimmed
            }
        }
        return components.string
    }

    private static func isIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }

        return parts.allSatisfy { part in
            guard !part.isEmpty,
                  part.count <= 3,
                  part.allSatisfy({ $0.isNumber }),
                  let value = Int(part) else { return false }
            return value <= 255
        }
    }
}
