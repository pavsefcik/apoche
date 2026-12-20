import Foundation

/// One-time merge of legacy `bookmarks.json` + `path-history.json` into the
/// unified saved-paths file, which is now `bookmarks.json` itself.
///
/// Rules:
/// - `saved-paths.json` (the rc5 name) is renamed to `bookmarks.json` when the
///   latter is absent; it is already unified, so no merging happens then.
/// - A legacy bookmark file (no `date` field on any entry) is merged with
///   `path-history.json` and replaced by the unified `bookmarks.json`.
/// - `path-history.json` is left untouched.
/// - If a legacy file exists but cannot be decoded, nothing is written: the
///   next launch tries again instead of silently dropping data.
/// - The obsolete `shortcuts.json` (written by old builds, never read now) is
///   removed.
enum SavedPathsMigration {
    private struct LegacyBookmark: Decodable {
        var path: String
        var title: String?
        var description: String?
        var lastOpenedAt: Date?
        var openCount: Int?
        var pinned: Bool?
    }

    private struct LegacyHistory: Decodable {
        var path: String
        var date: Date?
        var pinned: Bool?
        var description: String?
    }

    @discardableResult
    static func migrate(
        in directory: URL = AppPaths.supportDirectory,
        log: (String) -> Void = { _ in }
    ) -> Bool {
        let fm = FileManager.default
        let unified = directory.appendingPathComponent("bookmarks.json")
        let priorUnified = directory.appendingPathComponent("saved-paths.json")
        let legacyHistory = directory.appendingPathComponent("path-history.json")

        // Obsolete file from older builds: no code reads or writes it any more.
        let staleShortcuts = directory.appendingPathComponent("shortcuts.json")
        if fm.fileExists(atPath: staleShortcuts.path) {
            do {
                try fm.removeItem(at: staleShortcuts)
                log("removed obsolete shortcuts.json")
            } catch {
                log("FAIL remove shortcuts.json: \(error.localizedDescription)")
            }
        }

        // rc5 wrote saved-paths.json; the unified file is named bookmarks.json
        // now. Moving it needs no merge — it already has the unified schema.
        if fm.fileExists(atPath: priorUnified.path) {
            if !fm.fileExists(atPath: unified.path) {
                do {
                    try fm.moveItem(at: priorUnified, to: unified)
                    log("renamed saved-paths.json → bookmarks.json")
                    return true
                } catch {
                    log("FAIL rename saved-paths.json: \(error.localizedDescription)")
                    return false
                }
            } else if looksUnified(unified) {
                // Both exist and bookmarks.json is already unified: keep it.
                log("skip saved-paths.json: bookmarks.json is already unified")
                return false
            } else {
                // bookmarks.json is legacy, saved-paths.json is unified: the
                // unified file wins.
                do {
                    try fm.removeItem(at: unified)
                    try fm.moveItem(at: priorUnified, to: unified)
                    log("replaced legacy bookmarks.json with unified saved-paths.json")
                    return true
                } catch {
                    log("FAIL replace legacy bookmarks.json: \(error.localizedDescription)")
                    return false
                }
            }
        }

        // Already migrated (or a fresh unified file from the store): nothing to do.
        if fm.fileExists(atPath: unified.path), looksUnified(unified) {
            return false
        }

        let hasLegacyBookmarks = fm.fileExists(atPath: unified.path)
        let hasHistory = fm.fileExists(atPath: legacyHistory.path)
        guard hasLegacyBookmarks || hasHistory else { return false }

        // 1. Decode both files. A failure aborts before writing anything.
        do {
            let oldBookmarks: [LegacyBookmark] = hasLegacyBookmarks
                ? try decode(unified)
                : []
            let oldHistory: [LegacyHistory] = hasHistory
                ? try decode(legacyHistory)
                : []

            // 2. Merge. Curated bookmarks stay (pinned, never evicted); history
            // entries join unpinned unless the same path is already a bookmark.
            var merged: [Bookmark] = []
            var indexByPath: [String: Int] = [:]

            for legacy in oldBookmarks where !legacy.path.isEmpty {
                guard indexByPath[legacy.path] == nil else { continue }
                let bookmark = Bookmark(
                    path: legacy.path,
                    title: legacy.title ?? Bookmark.automaticTitle(for: legacy.path),
                    description: legacy.description ?? "",
                    lastOpenedAt: legacy.lastOpenedAt,
                    openCount: legacy.openCount ?? 0,
                    pinned: true,
                    date: nil
                )
                indexByPath[legacy.path] = merged.count
                merged.append(bookmark)
            }

            for entry in oldHistory where !entry.path.isEmpty {
                if let index = indexByPath[entry.path] {
                    if merged[index].description.isEmpty,
                       let description = entry.description,
                       !description.isEmpty {
                        merged[index].description = description
                    }
                    if merged[index].date == nil {
                        merged[index].date = entry.date
                    }
                } else {
                    let bookmark = Bookmark(
                        path: entry.path,
                        title: Bookmark.automaticTitle(for: entry.path),
                        description: entry.description ?? "",
                        lastOpenedAt: nil,
                        openCount: 0,
                        pinned: entry.pinned ?? false,
                        date: entry.date
                    )
                    indexByPath[entry.path] = merged.count
                    merged.append(bookmark)
                }
            }

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            let data = try encoder.encode(merged)
            try data.write(to: unified, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unified.path)
            log("migrated \(oldBookmarks.count) bookmarks + \(oldHistory.count) paths → bookmarks.json (\(merged.count) entries)")
            return true
        } catch {
            log("FAIL saved-paths migration (old files untouched): \(error.localizedDescription)")
            return false
        }
    }

    /// A unified file always came from either the rc5 store or the migration
    /// below; both write a `date` key on path-history entries. Legacy
    /// bookmark-only files have no `date` key anywhere.
    private static func looksUnified(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return false }
        return array.contains { $0["date"] != nil }
    }

    private static func decode<T: Decodable>(_ url: URL) throws -> [T] {
        let data = try Data(contentsOf: url)
        if data.isEmpty { return [] }
        return try JSONDecoder().decode([T].self, from: data)
    }
}
