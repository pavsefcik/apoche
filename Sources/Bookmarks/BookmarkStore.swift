import Foundation

@MainActor
final class BookmarkStore: ObservableObject {
    static let shared = BookmarkStore()

    @Published private(set) var bookmarks: [Bookmark] = []
    @Published private(set) var lastError: String?

    let fileURL: URL

    private var loadFailed = false

    /// Cap on **unpinned** saved paths: copied paths land here automatically,
    /// pinned entries (added bookmarks included) are exempt.
    static let maxUnpinned = 250

    init(fileURL: URL = BookmarkStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    nonisolated static var defaultFileURL: URL {
        AppPaths.file("bookmarks.json")
    }

    var dataFolderURL: URL {
        fileURL.deletingLastPathComponent()
    }

    func load() {
        do {
            bookmarks = try read()
            loadFailed = false
            lastError = nil
        } catch {
            bookmarks = []
            loadFailed = true
            lastError = "Could not read saved paths at \(fileURL.path).\n\n\(error.localizedDescription)"
        }
    }

    func upsert(_ bookmark: Bookmark) throws -> Bool {
        var updated = bookmarks

        if let index = updated.firstIndex(where: { $0.path == bookmark.path }) {
            updated[index] = bookmark
            try save(updated)
            bookmarks = updated
            return true
        }

        // Newest first: the list is what `Search Bookmarks` shows, and the
        // thing you just added is the thing you are most likely to look for.
        // Existing entries keep their position (editing must not reorder).
        updated.insert(bookmark, at: 0)
        updated = trimmed(updated)
        try save(updated)
        bookmarks = updated
        return false
    }

    /// Rewrites the entry stored at `originalPath` in place. Editing a bookmark
    /// and correcting its path must update that bookmark, not add a second one
    /// while the stale one stays behind.
    func replace(originalPath: String, with bookmark: Bookmark) throws {
        var updated = bookmarks

        if let index = updated.firstIndex(where: { $0.path == originalPath }) {
            updated[index] = bookmark
            updated = trimmed(updated)
            try save(updated)
            bookmarks = updated
        } else {
            _ = try upsert(bookmark)
        }
    }

    /// Records copied paths in the unified saved-paths list.
    ///
    /// - A new path becomes an unpinned entry with its automatic title.
    /// - A pinned entry keeps its position and gets a refreshed date.
    /// - An unpinned entry moves to the top with a refreshed date.
    /// - Title, description and pin are never overwritten by a copy.
    /// - Only unpinned entries count against `maxUnpinned`.
    func record(paths: [String]) {
        let normalized = paths.compactMap(Bookmark.normalizedPath)
        guard !normalized.isEmpty else { return }

        var updated = bookmarks
        for path in normalized.reversed() {
            if let index = updated.firstIndex(where: { $0.path == path }) {
                if updated[index].pinned {
                    updated[index].date = Date()
                } else {
                    var entry = updated.remove(at: index)
                    entry.date = Date()
                    updated.insert(entry, at: 0)
                }
            } else {
                updated.insert(
                    Bookmark(
                        path: path,
                        title: Bookmark.automaticTitle(for: path),
                        description: "",
                        date: Date()
                    ),
                    at: 0
                )
            }
        }

        updated = trimmed(updated)
        do {
            try save(updated)
            bookmarks = updated
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func remove(paths: Set<String>) throws {
        guard !paths.isEmpty else { return }
        let updated = bookmarks.filter { !paths.contains($0.path) }
        try save(updated)
        bookmarks = updated
    }

    /// Used by Settings and Clear All: removes every **unpinned** entry,
    /// keeping pinned ones exactly where they are.
    func clear() throws {
        let updated = bookmarks.filter(\.pinned)
        try save(updated)
        bookmarks = updated
    }

    func hasPath(_ path: String) -> Bool {
        bookmarks.contains { $0.path == path }
    }

    /// Records a successful open, which is what the relevance ranking learns
    /// from. The array order stays untouched; ordering happens at display time
    /// in `BookmarkRanker`.
    func markOpened(path: String) {
        guard let index = bookmarks.firstIndex(where: { $0.path == path }) else {
            return
        }

        var updated = bookmarks
        updated[index].lastOpenedAt = Date()
        updated[index].openCount += 1

        do {
            try save(updated)
            bookmarks = updated
        } catch {
            lastError = error.localizedDescription
        }
    }

    func setPinned(_ pinned: Bool, path: String) {
        guard let index = bookmarks.firstIndex(where: { $0.path == path }) else {
            return
        }
        guard bookmarks[index].pinned != pinned else { return }

        var updated = bookmarks
        updated[index].pinned = pinned
        if !pinned {
            updated = trimmed(updated)
        }

        do {
            try save(updated)
            bookmarks = updated
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Enforces `maxUnpinned` over unpinned entries only; pinned rows stay.
    private func trimmed(_ entries: [Bookmark]) -> [Bookmark] {
        var unpinned = 0
        var keep: [Bookmark] = []
        keep.reserveCapacity(entries.count)
        for entry in entries {
            if entry.pinned {
                keep.append(entry)
                continue
            }
            unpinned += 1
            if unpinned <= Self.maxUnpinned {
                keep.append(entry)
            }
        }
        return keep
    }

    private func read() throws -> [Bookmark] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }

        let data = try Data(contentsOf: fileURL)
        if data.isEmpty {
            return []
        }

        return try JSONDecoder().decode([Bookmark].self, from: data)
    }

    private func save(_ entries: [Bookmark]) throws {
        if loadFailed {
            throw StoreError.refusesToOverwrite
        }

        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        let data = try encoder.encode(entries)
        try data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fileURL.path
        )
    }
}

enum StoreError: LocalizedError {
    case refusesToOverwrite

    var errorDescription: String? {
        switch self {
        case .refusesToOverwrite:
            return "The bookmark file could not be read, so Apoché will not overwrite it."
        }
    }
}
