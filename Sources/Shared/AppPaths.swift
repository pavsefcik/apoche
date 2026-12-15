import Foundation

/// The one place that knows where the app keeps its files.
///
/// Every store used to rebuild `~/Library/Application Support/Apoché` by hand;
/// a rename or a sandbox container would have had to be repeated in six files.
enum AppPaths {
    static let supportDirectory: URL = {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)

        return base.appendingPathComponent("Apoché", isDirectory: true)
    }()

    static func file(_ name: String) -> URL {
        supportDirectory.appendingPathComponent(name, isDirectory: false)
    }

    /// Renames the path history written by older builds (`history.json`) to the
    /// name it carries now (`path-history.json`). Moves, never copies, and only
    /// when the new file is absent: if both exist the new one already has the
    /// history and the old file is left for the owner to inspect.
    ///
    /// Returns true when a rename happened. `log` records the decision.
    @discardableResult
    static func migrateLegacyHistoryFile(in directory: URL = supportDirectory,
                                         log: (String) -> Void = { _ in }) -> Bool {
        let fileManager = FileManager.default
        let legacy = directory.appendingPathComponent("history.json")
        let current = directory.appendingPathComponent("path-history.json")
        guard fileManager.fileExists(atPath: legacy.path) else { return false }
        guard !fileManager.fileExists(atPath: current.path) else {
            log("skip history.json: path-history.json already exists")
            return false
        }
        do {
            try fileManager.moveItem(at: legacy, to: current)
            log("renamed history.json to path-history.json")
            return true
        } catch {
            log("FAIL rename history.json: \(error.localizedDescription)")
            return false
        }
    }
}
