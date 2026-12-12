import AppKit

/// Creates a blank file in the folder Finder is showing.
@MainActor
enum NewFileCreator {
    /// Entry point from the menu-bar menu. The caller has already established
    /// that the user came from Finder; this only finds the folder, writes the
    /// file and hands the result back to Finder.
    static func create(_ type: NewFileType, finderContext: NSRunningApplication?) {
        guard finderContext?.bundleIdentifier == "com.apple.finder" else {
            NSSound.beep()
            return
        }

        let location = FinderSelection.location()
        guard let directory = directory(from: location) else {
            showAlert(
                message: L("Open a Finder window to a folder you can write to, then try again.")
            )
            return
        }

        create(
            type,
            in: directory,
            // Putting a Desktop file on screen would open a Finder window even
            // though the desktop is already visible.
            reveal: !isDesktop(directory)
        )
    }

    /// Entry point for the Finder extension, which already knows the folder the
    /// user right-clicked (the desktop included) but cannot write there itself.
    /// It never reveals: Finder is already showing that folder, and activating
    /// it only steals focus (and opens a Desktop window for a Desktop file).
    static func create(_ type: NewFileType, in directory: URL) {
        create(type, in: directory, reveal: false)
    }

    private static func create(_ type: NewFileType, in directory: URL, reveal: Bool) {
        guard isDirectory(directory.path),
              FileManager.default.isWritableFile(atPath: directory.path) else {
            showAlert(
                message: "\(directory.path)\n\n"
                    + L("Open a Finder window to a folder you can write to, then try again.")
            )
            return
        }

        do {
            let url = try write(type, in: directory)
            AppDelegate.log("new file: \(url.path)")
            if reveal {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        } catch {
            showAlert(message: "\(directory.path)\n\n\(error.localizedDescription)")
        }
    }

    private static func isDesktop(_ directory: URL) -> Bool {
        guard let desktop = FileManager.default.urls(
            for: .desktopDirectory,
            in: .userDomainMask
        ).first else { return false }

        return directory.standardizedFileURL.path == desktop.standardizedFileURL.path
    }

    // MARK: - Destination

    /// Finder’s own `insertion location` comes first: it is exactly where Finder
    /// would put a File › New Folder, including the desktop when the desktop is
    /// the active surface and no window is in front. The front window’s target
    /// and the selection are fallbacks for virtual locations.
    private static func directory(from location: FinderSelection.Location) -> URL? {
        var candidates: [String] = []
        if let insertion = location.insertionPath { candidates.append(insertion) }
        candidates.append(contentsOf: location.target.paths)

        for path in location.selection.paths {
            if isDirectory(path) {
                candidates.append(path)
            } else {
                candidates.append((path as NSString).deletingLastPathComponent)
            }
        }

        let fileManager = FileManager.default
        for path in candidates {
            guard isDirectory(path),
                  fileManager.isWritableFile(atPath: path) else { continue }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return nil
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(
            atPath: path,
            isDirectory: &isDirectory
        ) && isDirectory.boolValue
    }

    // MARK: - Writing

    /// “Untitled.md”, then “Untitled 2.md”, … — Finder’s own naming habit.
    /// `.withoutOverwriting` makes the name check race-free: if the file
    /// appears between the existence check and the write, try the next number.
    private static func write(_ type: NewFileType, in directory: URL) throws -> URL {
        let base = L("Untitled")

        for index in 1...999 {
            let name = index == 1
                ? "\(base).\(type.fileExtension)"
                : "\(base) \(index).\(type.fileExtension)"
            let url = directory.appendingPathComponent(name)

            if FileManager.default.fileExists(atPath: url.path) { continue }

            do {
                try type.contents.write(to: url, options: .withoutOverwriting)
                return url
            } catch let error as NSError where error.code == NSFileWriteFileExistsError {
                continue
            }
        }

        throw NSError(
            domain: "ApocheNewFile",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: L("There are too many files with that name.")]
        )
    }

    // MARK: - Failure

    private static func showAlert(message: String) {
        AppActivation.activate()

        let alert = NSAlert()
        alert.messageText = L("Could Not Create File")
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: L("OK"))
        alert.runModal()
    }
}
