import AppKit
import Foundation

/// One piece of text the user copied anywhere in macOS — the clipboard
/// history, kept the same way `HistoryStore` keeps copied paths.
struct CopyEntry: Codable, Identifiable, Hashable {
    var text: String
    var date: Date
    /// Pinned entries are exempt from the cap and from Clear All, and keep
    /// their position when the same text is copied again. Older files have no
    /// `pinned` key, so decoding it is optional and defaults to false.
    var pinned: Bool = false
    /// Free-text note the user adds to a saved copy; optional on older files.
    var description: String = ""
    /// When this copy was last used (copied from the HUD) or pinned. Drives the
    /// decaying boost pinned entries get: pinning or using it puts it on top,
    /// leaving it unused lets it sink back a little.
    var lastUsedAt: Date?

    init(
        text: String,
        date: Date,
        pinned: Bool = false,
        description: String = "",
        lastUsedAt: Date? = nil
    ) {
        self.text = text
        self.date = date
        self.pinned = pinned
        self.description = description
        self.lastUsedAt = lastUsedAt
    }

    private enum CodingKeys: String, CodingKey {
        case text, date, pinned, description, lastUsedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        date = try container.decode(Date.self, forKey: .date)
        pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        lastUsedAt = try container.decodeIfPresent(Date.self, forKey: .lastUsedAt)
    }

    /// The text *is* the identity: copying the same thing twice moves the
    /// existing row to the top instead of adding a duplicate.
    var id: String { text }
}

/// A stored copy plus everything the panel derives from it.
///
/// The derivations are what used to make a long history slow: the filter folded
/// and compared the full text on every keystroke, and every row rebuilt its
/// preview from its entire 20 000-character allowance on every redraw. Each of
/// them is now computed once, on first use, and kept. Nothing here is
/// persisted — the file on disk stays `CopyEntry` only.
@MainActor
final class CopyRow: Identifiable {
    let entry: CopyEntry

    /// `String.count` walks the whole string, so count once instead of once per
    /// redraw. Also the budget unit for the background fold.
    let characterCount: Int

    private var folded: Data?
    private var _preview: CopyPreview?
    private var _color: ColorLiteral?
    private var colorResolved = false
    private var _dateText: String?

    init(entry: CopyEntry) {
        self.entry = entry
        self.characterCount = entry.text.count
    }

    nonisolated var id: String { entry.id }
    var text: String { entry.text }
    var date: Date { entry.date }
    var pinned: Bool { entry.pinned }
    var note: String { entry.description }

    /// The filter's haystack: the text lowercased with diacritics stripped, as
    /// UTF-8 bytes.
    ///
    /// Bytes, because every string-level search of the full text is slow.
    /// `range(of:options: [.caseInsensitive, .diacriticInsensitive])` goes
    /// through ICU collation at roughly 12 MB/s — ~400 ms per keystroke on a
    /// full 200 × 20 000-character history — and even `String.contains` on
    /// pre-folded text costs ~100 ms there, since it walks grapheme clusters.
    /// `Data.range(of:)` is a byte search: ~1.5 ms for the same corpus.
    ///
    /// A UTF-8 needle only ever matches at a scalar boundary inside valid UTF-8,
    /// so the byte search cannot report a match the string search would not.
    /// Folded from `askText`, so a colour is also found by its name, hex,
    /// notation or nearest RAL without the model.
    var searchBytes: Data {
        if let folded { return folded }
        let value = Self.foldToBytes(askText)
        folded = value
        return value
    }

    /// The stored text plus derived colour terms (empty for non-colours). Used
    /// for search and as the material for ask-mode candidate snippets.
    var askText: String {
        var parts: [String] = []
        if !entry.description.isEmpty {
            parts.append(entry.description)
        }
        parts.append(entry.text)
        if let color {
            parts.append(color.searchTerms)
        }
        return parts.joined(separator: " ")
    }

    var isSearchTextReady: Bool { folded != nil }

    /// Lowercased with diacritics stripped, as UTF-8. Used for both the needle
    /// and the haystack, so `Café` matches `cafe` in either direction.
    nonisolated static func foldToBytes(_ text: String) -> Data {
        let folded = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        )
        return Data(folded.utf8)
    }

    var preview: CopyPreview {
        if let _preview { return _preview }
        let value = CopyPreview(text: entry.text)
        _preview = value
        return value
    }

    var color: ColorLiteral? {
        if !colorResolved {
            _color = ColorLiteral.parse(entry.text)
            colorResolved = true
        }
        return _color
    }

    var dateText: String {
        if let _dateText { return _dateText }
        let value = entry.date.formatted(date: .abbreviated, time: .shortened)
        _dateText = value
        return value
    }

    var characterText: String {
        characterCount == 1
            ? L("1 character")
            : String(format: L("%d characters"), characterCount)
    }
}

/// Display-only flattening of a copied text for its row: the first line is the
/// headline, the rest follows it flattened onto one line. Every run of
/// whitespace — spaces, tabs, non-breaking spaces, any line break — collapses
/// to a single space and blank lines disappear, so the row stays tidy. Nothing
/// here touches the stored entry: copying the row writes the original text back
/// to the pasteboard unchanged.
///
/// Only the first `sourceLimit` characters are considered: a row shows at most
/// a headline and two detail lines, so flattening a 20 000-character log —
/// hundreds of lines — to get there is work nobody ever sees.
struct CopyPreview {
    static let sourceLimit = 2_000

    let title: String
    let detail: String?

    init(text: String) {
        let source = text.count > Self.sourceLimit
            ? String(text.prefix(Self.sourceLimit))
            : text

        let lines = source
            .components(separatedBy: .newlines)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }

        title = lines.first ?? source
        detail = lines.count > 1
            ? lines.dropFirst().joined(separator: " ")
            : nil
    }
}

@MainActor
final class CopyHistoryStore: ObservableObject {
    static let shared = CopyHistoryStore()

    @Published private(set) var rows: [CopyRow] = []
    @Published private(set) var lastError: String?

    var entries: [CopyEntry] { rows.map(\.entry) }
    var count: Int { rows.count }

    let fileURL: URL
    /// Cap on **unpinned** entries: pinned rows are exempt, so the file can
    /// hold `limit` unpinned rows plus however many the user pinned.
    private let limit = 200

    /// Anything longer than this (a whole file, a wall of logs) is not
    /// something anyone pastes from a menu, and it would bloat the JSON.
    nonisolated static let maxLength = 20_000

    /// Writing goes through one serial queue: the main thread only encodes (a
    /// millisecond), and the order of writes still matches the order of copies.
    private static let writeQueue = DispatchQueue(
        label: "com.pavel.apoche.copy-history.write",
        qos: .utility
    )

    init(fileURL: URL = CopyHistoryStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    nonisolated static var defaultFileURL: URL {
        AppPaths.file("copy-history.json")
    }

    func load() {
        do {
            var loaded = try read()
            // rc5 entries pinned before use tracking existed start their decay
            // clock now, so a pinned copy still shows up at the top once.
            var backfilled = false
            for index in loaded.indices where loaded[index].pinned && loaded[index].lastUsedAt == nil {
                loaded[index].lastUsedAt = Date()
                backfilled = true
            }
            rows = loaded.map(CopyRow.init(entry:))
            if backfilled {
                persist()
            }
            lastError = nil
        } catch {
            rows = []
            lastError = "Could not read copy history.\n\n\(error.localizedDescription)"
        }
    }

    /// Records a copy, newest first. Whitespace-only text is ignored — it is
    /// never what the user meant to keep.
    func record(text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.count <= Self.maxLength else {
            return
        }

        if let index = rows.firstIndex(where: { $0.text == text }) {
            let existing = rows[index].entry
            if existing.pinned {
                // The same text was copied again: refresh the date but leave
                // the pinned row where it is.
                rows[index] = CopyRow(entry: CopyEntry(
                    text: text,
                    date: Date(),
                    pinned: true,
                    description: existing.description,
                    lastUsedAt: existing.lastUsedAt
                ))
            } else {
                rows.remove(at: index)
                rows.insert(CopyRow(entry: CopyEntry(
                    text: text,
                    date: Date(),
                    description: existing.description,
                    lastUsedAt: existing.lastUsedAt
                )), at: 0)
            }
        } else {
            rows.insert(CopyRow(entry: CopyEntry(text: text, date: Date())), at: 0)
        }

        trimUnpinned()
        persist()
    }

    /// Pin or unpin one entry without moving it. Unpinning can put the list over
    /// the cap, so the oldest unpinned rows go.
    func setPinned(text: String, pinned: Bool) {
        guard let index = rows.firstIndex(where: { $0.text == text }) else { return }
        var entry = rows[index].entry
        guard entry.pinned != pinned else { return }
        entry.pinned = pinned
        if pinned {
            entry.lastUsedAt = Date()
        }
        rows[index] = CopyRow(entry: entry)
        trimUnpinned()
        persist()
    }

    /// Records that a saved copy was actually used (copied from the HUD).
    func markUsed(text: String) {
        guard let index = rows.firstIndex(where: { $0.text == text }) else { return }
        var entry = rows[index].entry
        entry.lastUsedAt = Date()
        rows[index] = CopyRow(entry: entry)
        persist()
    }

    static let maxDescriptionLength = 500

    enum EditError: LocalizedError {
        case notFound
        case empty
        case tooLong
        case duplicate

        var errorDescription: String? {
            switch self {
            case .notFound: return "The copy could not be found."
            case .empty: return "The copy cannot be empty."
            case .tooLong: return "The copy is longer than \(CopyHistoryStore.maxLength) characters."
            case .duplicate: return "Another saved copy already has this text."
            }
        }
    }

    /// Edits the stored copy's text and/or description in place: date, pin and
    /// position are preserved. The text is the identity, so two entries may not
    /// end up with the same text.
    func updateEntry(oldText: String, newText: String, description: String) throws {
        guard let index = rows.firstIndex(where: { $0.text == oldText }) else {
            throw EditError.notFound
        }
        guard !newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw EditError.empty
        }
        guard newText.count <= Self.maxLength else {
            throw EditError.tooLong
        }
        if newText != oldText,
           rows.contains(where: { $0.text == newText }) {
            throw EditError.duplicate
        }

        var entry = rows[index].entry
        entry.text = newText
        entry.description = String(
            description
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(Self.maxDescriptionLength)
        )
        rows[index] = CopyRow(entry: entry)
        persist()
    }

    func remove(texts: Set<String>) {
        guard !texts.isEmpty else { return }
        rows.removeAll { texts.contains($0.text) }
        persist()
    }

    /// Clear All leaves pinned entries alone.
    func clear() {
        rows = rows.filter { $0.entry.pinned }
        persist()
    }

    /// Enforces the cap over unpinned rows only, keeping pinned rows where they
    /// are (the list stays newest-first for the unpinned ones).
    private func trimUnpinned() {
        var unpinned = 0
        var keep: [CopyRow] = []
        keep.reserveCapacity(rows.count)
        for row in rows {
            if row.entry.pinned {
                keep.append(row)
                continue
            }
            unpinned += 1
            if unpinned <= limit {
                keep.append(row)
            }
        }
        if keep.count != rows.count {
            rows = keep
        }
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            // Compact, not pretty-printed: the pretty form re-indents every
            // line of every multi-line copy, which is most of the encode cost
            // and a third of the file size for no reader's benefit.
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            let data = try encoder.encode(rows.map(\.entry))
            let url = fileURL

            lastError = nil

            Self.writeQueue.async {
                do {
                    try data.write(to: url, options: .atomic)
                    try? FileManager.default.setAttributes(
                        [.posixPermissions: 0o600],
                        ofItemAtPath: url.path
                    )
                } catch {
                    Task { @MainActor in
                        CopyHistoryStore.shared.lastError = error.localizedDescription
                    }
                }
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func read() throws -> [CopyEntry] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }

        let data = try Data(contentsOf: fileURL)
        if data.isEmpty {
            return []
        }

        let decoded = try JSONDecoder().decode([CopyEntry].self, from: data)
        var unpinned = 0
        return decoded.filter { entry in
            if entry.pinned { return true }
            unpinned += 1
            return unpinned <= limit
        }
    }
}

/// Puts text on the general pasteboard — the one ⌘V reads.
@MainActor
enum ClipboardWriter {
    static func write(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        // Do not let the copy we just made count as a new copy of its own, or
        // re-using an old entry would silently reorder the list.
        PasteboardWatcher.shared.noteOwnWrite()
    }
}
