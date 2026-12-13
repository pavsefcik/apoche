import AppKit
import Combine
import Foundation

/// State for the Apps face: every open window, Archicad's instances pinned on
/// top, with the filter, selection and scroll behaviour the other list faces
/// share.
@MainActor
final class AppsPanelModel: ObservableObject {
    @Published var query = "" {
        didSet { refresh() }
    }

    @Published private(set) var allRows: [AppWindow] = []
    @Published private(set) var rows: [AppWindow] = []
    @Published private(set) var selectedID: String?

    struct ScrollRequest: Equatable {
        let id: String
        let generation: Int
    }

    @Published private(set) var scrollRequest: ScrollRequest?
    private var scrollGeneration = 0

    let demoRows: Int?

    var openHandler: ((AppWindow) -> Void)?

    init(demoRows: Int? = nil) {
        self.demoRows = demoRows
    }

    var selected: AppWindow? {
        guard let selectedID else { return nil }
        return rows.first { $0.id == selectedID }
    }

    var isFiltering: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func reload() {
        allRows = demoRows.map(Self.demo) ?? AppWindows.scan()
        refresh()
    }

    func refresh() {
        rows = filtered(allRows)
        if let selectedID, rows.contains(where: { $0.id == selectedID }) {
            return
        }
        selectedID = rows.first?.id
    }

    private func filtered(_ source: [AppWindow]) -> [AppWindow] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return source }

        let words = needle.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard !words.isEmpty else { return source }

        return source.filter { row in
            let haystack = "\(row.appName) \(row.title) \(row.detail)".lowercased()
            return words.allSatisfy { FuzzyMatcher.wordMatches($0, in: haystack) }
        }
    }

    func moveSelection(_ delta: Int) {
        guard !rows.isEmpty else { return }
        let current = rows.firstIndex { $0.id == selectedID } ?? 0
        let next = min(max(current + delta, 0), rows.count - 1)
        selectedID = rows[next].id
        requestScroll(to: selectedID)
    }

    func selectFirst() {
        guard let first = rows.first else { return }
        selectedID = first.id
        requestScroll(to: first.id)
    }

    func selectLast() {
        guard let last = rows.last else { return }
        selectedID = last.id
        requestScroll(to: last.id)
    }

    func select(_ window: AppWindow) {
        selectedID = window.id
    }

    func commit() {
        guard let selected else {
            NSSound.beep()
            return
        }
        openHandler?(selected)
    }

    /// The 2 s timer only re-reads memory; scanning every app's windows that
    /// often would be wasteful, so the list itself is refreshed on show, on `R`
    /// and whenever the panel comes back to this face.
    func refreshMemory() {
        guard demoRows == nil, !allRows.isEmpty else { return }
        let pids = Set(allRows.map(\.pid))
        guard !pids.isEmpty else { return }

        let totals = ProcessMemory.totals(forRoots: Array(pids))
        var updated = allRows
        var changed = false
        for index in updated.indices {
            if let value = totals[updated[index].pid], updated[index].memoryBytes != value {
                updated[index].memoryBytes = value
                changed = true
            }
        }
        guard changed else { return }
        allRows = updated
        rows = filtered(updated)
    }

    private func requestScroll(to id: String?) {
        guard let id else { return }
        scrollGeneration += 1
        scrollRequest = ScrollRequest(id: id, generation: scrollGeneration)
    }

    // MARK: Demo data

    /// Synthetic rows for layout QA (`--demo-rows`): `count` Archicad instances
    /// plus two ordinary windows, so the icon/RAM row reads as intended even on
    /// a machine without Archicad. PIDs are fixed so SwiftUI can reuse rows.
    static func demo(_ count: Int) -> [AppWindow] {
        let projects = [
            "Ferienhaus Müller",
            "Wohnbau Ost",
            "Sanierung Rathaus",
            "Neubau Kita",
            "Umbau Werkstatt",
        ]
        let archicadIcon = appIcon("com.graphisoft.archicad")

        var rows = (0..<max(count, 0)).map { index in
            let workspace = "AP \(index + 3)"
            return AppWindow(
                id: "ac:demo\(index)",
                pid: pid_t(9000 + index),
                appName: "ArchiCAD",
                icon: archicadIcon,
                title: projects[index % projects.count],
                detail: "\(workspace)  \u{00B7}  PID \(9000 + index)",
                memoryBytes: UInt64(3_400_000_000 + index * 700_000_000),
                isActive: index == 0,
                isHidden: count > 2 && index == 2,
                isArchicad: true,
                isMinimized: false
            )
        }

        rows.append(AppWindow(
            id: "demo:finder",
            pid: 9100,
            appName: "Finder",
            icon: appIcon("com.apple.finder"),
            title: "Projekte",
            detail: "Finder  \u{00B7}  PID 9100",
            memoryBytes: 240_000_000,
            isActive: false,
            isHidden: false,
            isArchicad: false,
            isMinimized: false
        ))
        rows.append(AppWindow(
            id: "demo:safari",
            pid: 9101,
            appName: "Safari",
            icon: appIcon("com.apple.Safari"),
            title: "Apoch\u{00E9} \u{2014} SPEC",
            detail: "Safari  \u{00B7}  PID 9101",
            memoryBytes: 1_180_000_000,
            isActive: false,
            isHidden: false,
            isArchicad: false,
            isMinimized: false
        ))
        return rows
    }

    private static func appIcon(_ bundleIdentifier: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: bundleIdentifier
        ) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
