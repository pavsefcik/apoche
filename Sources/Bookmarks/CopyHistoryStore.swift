import AppKit
import Foundation

/// One piece of text the user copied anywhere in macOS — the clipboard
/// history, kept the same way `HistoryStore` keeps copied paths.
struct CopyEntry: Codable, Identifiable, Hashable {
    var text: String
    var date: Date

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
    var searchBytes: Data {
        if let folded { return folded }
        let value = Self.foldToBytes(entry.text)
        folded = value
        return value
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
    private let limit = 200

    /// Anything longer than this (a whole file, a wall of logs) is not
    /// something anyone pastes from a menu, and it would bloat the JSON.
    static let maxLength = 20_000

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
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)

        return base
            .appendingPathComponent("Apoché", isDirectory: true)
            .appendingPathComponent("copy-history.json", isDirectory: false)
    }

    func load() {
        do {
            rows = try read().map(CopyRow.init(entry:))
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

        rows.removeAll { $0.text == text }
        rows.insert(CopyRow(entry: CopyEntry(text: text, date: Date())), at: 0)

        if rows.count > limit {
            rows = Array(rows.prefix(limit))
        }

        persist()
    }

    func remove(texts: Set<String>) {
        guard !texts.isEmpty else { return }
        rows.removeAll { texts.contains($0.text) }
        persist()
    }

    func clear() {
        rows = []
        persist()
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
        return Array(decoded.prefix(limit))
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
