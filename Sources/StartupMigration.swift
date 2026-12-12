import Foundation

/// One-time import from Alt Right, per SPEC §9 and §10. Copies — never moves —
/// the three data files, brings over the panel face and last picked path from
/// Alt Right's defaults domain, and records every decision in the data
/// directory.
///
/// Hardening rules:
/// - `apoche.migrated` is set only when every copy succeeded. A failed copy
///   leaves the flag unset so the next launch retries.
/// - A missing or partly corrupt Alt Right folder is tolerated: absent files
///   are skipped, unreadable files fail the copy (and retry), a file that is
///   not valid JSON is copied as-is for recovery and noted in the log.
/// - Idempotent: existing targets are never overwritten.
enum StartupMigration {
    static let migratedKey = "apoche.migrated"
    static let logFileName = "migration-log.txt"

    private static let files = ["bookmarks.json", "history.json", "copy-history.json"]
    private static let altRightDomain = "com.pavel.altright"

    struct Outcome {
        var decisions: [String] = []
        var copiesFailed = 0
        var completed = false
    }

    static var defaultSource: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Alt Right", isDirectory: true)
    }

    static var defaultTarget: URL {
        AppDelegate.dataDirectoryURL()
    }

    static func runIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: migratedKey) else { return }

        let outcome = migrate(
            defaults: defaults,
            altRightDefaults: UserDefaults(suiteName: altRightDomain),
            source: defaultSource,
            target: defaultTarget
        )

        for line in outcome.decisions {
            AppDelegate.appendLogLine("migration: \(line)", to: logFileName)
        }
        NSLog("Apoché migration: \(outcome.decisions.joined(separator: "; "))")
    }

    /// Runs one migration pass. The injectable defaults and paths are what the
    /// `--selftest` fixtures drive; production calls it through `runIfNeeded`.
    static func migrate(defaults: UserDefaults,
                        altRightDefaults: UserDefaults?,
                        source: URL,
                        target: URL) -> Outcome {
        var outcome = Outcome()
        let fileManager = FileManager.default

        var isDirectory: ObjCBool = false
        let sourceExists = fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory)
        if !sourceExists {
            outcome.decisions.append("skip: Alt Right folder not found at \(source.path)")
        } else if !isDirectory.boolValue {
            outcome.decisions.append("skip: \(source.path) is not a folder")
        }

        do {
            try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        } catch {
            outcome.decisions.append("FAIL create \(target.path): \(error.localizedDescription)")
            outcome.copiesFailed += 1
            outcome.decisions.append("incomplete: target folder unavailable; will retry next launch")
            return outcome
        }

        if sourceExists && isDirectory.boolValue {
            for name in files {
                let from = source.appendingPathComponent(name)
                let to = target.appendingPathComponent(name)
                if !fileManager.fileExists(atPath: from.path) {
                    outcome.decisions.append("skip \(name): no source")
                    continue
                }
                if fileManager.fileExists(atPath: to.path) {
                    outcome.decisions.append("skip \(name): target exists")
                    continue
                }
                if let problem = sourceProblem(from) {
                    outcome.decisions.append("warn \(name): \(problem); copied as-is")
                }
                do {
                    try fileManager.copyItem(at: from, to: to)
                    outcome.decisions.append("copy \(name)")
                } catch {
                    outcome.decisions.append("FAIL \(name): \(error.localizedDescription)")
                    outcome.copiesFailed += 1
                }
            }
        }

        importDefault(key: HUDModel.modeDefaultsKey,
                      altRightKey: "quickPanelMode",
                      label: "hudMode",
                      defaults: defaults,
                      altRightDefaults: altRightDefaults,
                      transform: migratedMode,
                      into: &outcome)

        importDefault(key: "lastPickedPath",
                      altRightKey: "lastPickedPath",
                      label: "lastPickedPath",
                      defaults: defaults,
                      altRightDefaults: altRightDefaults,
                      transform: { $0 },
                      into: &outcome)

        if outcome.copiesFailed == 0 {
            defaults.set(true, forKey: migratedKey)
            outcome.decisions.append("done")
            outcome.completed = true
        } else {
            outcome.decisions.append("incomplete: \(outcome.copiesFailed) copy failure(s); will retry next launch")
        }
        return outcome
    }

    private static func sourceProblem(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return "source unreadable" }
        if data.isEmpty { return "source is empty" }
        guard (try? JSONSerialization.jsonObject(with: data)) != nil else {
            return "source is not valid JSON"
        }
        return nil
    }

    private static func importDefault(key: String,
                                      altRightKey: String,
                                      label: String,
                                      defaults: UserDefaults,
                                      altRightDefaults: UserDefaults?,
                                      transform: (String) -> String?,
                                      into outcome: inout Outcome) {
        if let existing = defaults.string(forKey: key) {
            outcome.decisions.append("keep \(label): \(existing)")
            return
        }
        guard let raw = altRightDefaults?.string(forKey: altRightKey) else {
            outcome.decisions.append("skip \(label): not set in Alt Right")
            return
        }
        guard let value = transform(raw) else {
            outcome.decisions.append("skip \(label): unsupported value '\(raw)'")
            return
        }
        defaults.set(value, forKey: key)
        outcome.decisions.append("import \(label) '\(raw)' -> '\(value)'")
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
