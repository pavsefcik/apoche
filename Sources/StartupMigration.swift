import Foundation

/// One-time import from Alt Right, per SPEC §9. Copies — never moves — the
/// three data files, brings over the panel face and last picked path from Alt
/// Right's defaults domain, and records what happened in the data directory.
///
/// Idempotent: `apoche.migrated` short-circuits every later launch. The files
/// are still never overwritten if they already exist.
enum StartupMigration {
    static let migratedKey = "apoche.migrated"

    private static let files = ["bookmarks.json", "history.json", "copy-history.json"]
    private static let altRightDomain = "com.pavel.altright"

    static func runIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: migratedKey) else { return }

        let fileManager = FileManager.default
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let source = support.appendingPathComponent("Alt Right", isDirectory: true)
        let target = support.appendingPathComponent("Apoché", isDirectory: true)

        var log: [String] = []
        do {
            try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        } catch {
            log.append("could not create \(target.path): \(error.localizedDescription)")
        }

        for name in files {
            let from = source.appendingPathComponent(name)
            let to = target.appendingPathComponent(name)
            if !fileManager.fileExists(atPath: from.path) {
                log.append("skip \(name): no source")
            } else if fileManager.fileExists(atPath: to.path) {
                log.append("skip \(name): target exists")
            } else {
                do {
                    try fileManager.copyItem(at: from, to: to)
                    log.append("copy \(name)")
                } catch {
                    log.append("FAIL \(name): \(error.localizedDescription)")
                }
            }
        }

        let altRight = UserDefaults(suiteName: altRightDomain)
        if defaults.string(forKey: HUDModel.modeDefaultsKey) == nil,
           let raw = altRight?.string(forKey: "quickPanelMode"),
           let mode = migratedMode(raw) {
            defaults.set(mode, forKey: HUDModel.modeDefaultsKey)
            log.append("import quickPanelMode \(raw) -> \(mode)")
        }
        if defaults.string(forKey: "lastPickedPath") == nil,
           let path = altRight?.string(forKey: "lastPickedPath") {
            defaults.set(path, forKey: "lastPickedPath")
            log.append("import lastPickedPath")
        }

        if log.contains(where: { $0.hasPrefix("FAIL") }) {
            log.append("incomplete: will retry next launch")
        } else {
            defaults.set(true, forKey: migratedKey)
            log.append("done")
        }

        for line in log {
            AppDelegate.appendLogLine("migration: \(line)", to: "migration-log.txt")
        }
        NSLog("Apoché migration: \(log.joined(separator: "; "))")
    }

    /// Alt Right stored the panel face as `bookmarks`/`history`/`copy-history`;
    /// the HUD names the same faces `bookmarks`/`paths`/`copies`.
    private static func migratedMode(_ raw: String) -> String? {
        switch raw {
        case "bookmarks": return HUDModel.Mode.bookmarks.rawValue
        case "history": return HUDModel.Mode.paths.rawValue
        case "copy-history": return HUDModel.Mode.copies.rawValue
        default: return nil
        }
    }
}
