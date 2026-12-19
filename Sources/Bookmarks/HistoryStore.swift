import AppKit
import Foundation

struct HistoryEntry: Codable, Identifiable, Hashable {
    var path: String
    var date: Date
    /// Pinned entries are exempt from the cap and from Clear All, and keep
    /// their position when the same path is copied again. Older files have no
    /// `pinned` key, so decoding it is optional and defaults to false.
    var pinned: Bool = false

    init(path: String, date: Date, pinned: Bool = false) {
        self.path = path
        self.date = date
        self.pinned = pinned
    }

    private enum CodingKeys: String, CodingKey {
        case path, date, pinned
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        date = try container.decode(Date.self, forKey: .date)
        pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
    }

    var id: String { path }
}

@MainActor
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()

    @Published private(set) var entries: [HistoryEntry] = []
    @Published private(set) var lastError: String?

    let fileURL: URL
    /// Cap on **unpinned** entries: pinned rows are exempt.
    private let limit = 250

    init(fileURL: URL = HistoryStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    nonisolated static var defaultFileURL: URL {
        AppPaths.file("path-history.json")
    }

    func load() {
        do {
            entries = try read()
            lastError = nil
        } catch {
            entries = []
            lastError = "Could not read copied-path history.\n\n\(error.localizedDescription)"
        }
    }

    func record(paths: [String]) {
        let normalized = paths.compactMap(Bookmark.normalizedPath)
        guard !normalized.isEmpty else { return }

        // Add in reverse so a multi-line copy keeps its original order at the top.
        // A pinned path keeps its position; its date still refreshes.
        for path in normalized.reversed() {
            if let index = entries.firstIndex(where: { $0.path == path }) {
                if entries[index].pinned {
                    entries[index].date = Date()
                } else {
                    entries.remove(at: index)
                    entries.insert(HistoryEntry(path: path, date: Date()), at: 0)
                }
            } else {
                entries.insert(HistoryEntry(path: path, date: Date()), at: 0)
            }
        }

        trimUnpinned()
        persist()
    }

    /// Pin or unpin one entry without moving it. Unpinning can put the list over
    /// the cap, so the oldest unpinned rows go.
    func setPinned(path: String, pinned: Bool) {
        guard let index = entries.firstIndex(where: { $0.path == path }) else { return }
        guard entries[index].pinned != pinned else { return }
        entries[index].pinned = pinned
        trimUnpinned()
        persist()
    }

    func remove(paths: Set<String>) {
        guard !paths.isEmpty else { return }
        entries.removeAll { paths.contains($0.path) }
        persist()
    }

    /// Clear All leaves pinned entries alone.
    func clear() {
        entries = entries.filter(\.pinned)
        persist()
    }

    /// Enforces the cap over unpinned rows only, keeping pinned rows where they
    /// are.
    private func trimUnpinned() {
        var unpinned = 0
        var keep: [HistoryEntry] = []
        keep.reserveCapacity(entries.count)
        for entry in entries {
            if entry.pinned {
                keep.append(entry)
                continue
            }
            unpinned += 1
            if unpinned <= limit {
                keep.append(entry)
            }
        }
        if keep.count != entries.count {
            entries = keep
        }
    }

    private func persist() {
        do {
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
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func read() throws -> [HistoryEntry] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }

        let data = try Data(contentsOf: fileURL)
        if data.isEmpty {
            return []
        }

        let decoded = try JSONDecoder().decode([HistoryEntry].self, from: data)
        var unpinned = 0
        return decoded.filter { entry in
            if entry.pinned { return true }
            unpinned += 1
            return unpinned <= limit
        }
    }
}
