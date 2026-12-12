import AppKit
import SwiftUI

/// State of the single HUD panel: which face is shown, the Archicad instances
/// and the keyboard selection. Persisted mode lives under `apoche.hudMode`.
final class HUDModel: ObservableObject {
    enum Mode: String, CaseIterable {
        case archicad, bookmarks, paths, copies

        var title: String {
            switch self {
            case .archicad: return "ArchiCAD"
            case .bookmarks: return "Bookmarks"
            case .paths: return "Path History"
            case .copies: return "Copy History"
            }
        }

        var letter: String {
            switch self {
            case .archicad: return "A"
            case .bookmarks: return "B"
            case .paths: return "P"
            case .copies: return "C"
            }
        }

        var placeholderHint: String {
            switch self {
            case .archicad: return ""
            case .bookmarks: return "Search, pin and open bookmarks arrive in the next stage."
            case .paths: return "Path history arrives in the next stage."
            case .copies: return "Copy history arrives in the next stage."
            }
        }
    }

    static let modeDefaultsKey = "apoche.hudMode"

    @Published private(set) var mode: Mode
    @Published var instances: [ACInstance] = []
    @Published var selection = 0
    @Published var trusted = true

    let archicadInstalled: Bool
    let demoRows: Int?

    /// The Archicad face is reachable when Archicad is installed; `--demo-rows`
    /// additionally unlocks it for layout QA on machines without Archicad.
    var archicadAvailable: Bool { archicadInstalled || demoRows != nil }

    var commitHandler: ((ACInstance) -> Void)?
    var modeHandler: ((Mode) -> Void)?

    init(demoRows: Int? = nil) {
        self.demoRows = demoRows
        let installed = Archicad.isInstalled()
        self.archicadInstalled = installed
        let available = installed || demoRows != nil
        if let raw = UserDefaults.standard.string(forKey: Self.modeDefaultsKey),
           let stored = Mode(rawValue: raw) {
            mode = (stored == .archicad && !available) ? .bookmarks : stored
        } else {
            mode = available ? .archicad : .bookmarks
        }
    }

    // MARK: Dimensions

    var panelWidth: CGFloat { mode == .archicad ? 480 : 600 }

    var archicadRows: Int { max(instances.count, 1) }

    /// Header 43 + hairline 1 + content + footer 66. Archicad content is
    /// 8 + 56·n + 8 with its 1 pt separator folded into the top padding, so the
    /// total is exactly 43 + 8 + 56·n + 8 + 66.
    var contentHeight: CGFloat {
        mode == .archicad ? 15 + 56 * CGFloat(archicadRows) : 480
    }

    var panelHeight: CGFloat { 43 + 1 + contentHeight + 66 }

    // MARK: Mode

    func selectMode(_ newMode: Mode, persist: Bool = true, force: Bool = false) {
        guard newMode != mode else { return }
        guard force || newMode != .archicad || archicadAvailable else { return }
        mode = newMode
        if persist {
            UserDefaults.standard.set(newMode.rawValue, forKey: Self.modeDefaultsKey)
        }
        selection = 0
        reload()
        modeHandler?(newMode)
    }

    // MARK: Rows

    func reload() {
        trusted = AXIsProcessTrusted()
        guard mode == .archicad else {
            instances = []
            selection = 0
            return
        }
        instances = demoRows.map(HUDModel.demoInstances) ?? Archicad.instances()
        if let active = instances.firstIndex(where: { $0.isActive }) {
            selection = active
        } else {
            selection = min(selection, max(instances.count - 1, 0))
        }
    }

    func move(_ delta: Int) {
        guard !instances.isEmpty else { return }
        selection = (selection + delta + instances.count) % instances.count
    }

    func select(_ index: Int) {
        guard instances.indices.contains(index) else { return }
        selection = index
    }

    func commit() {
        guard mode == .archicad, instances.indices.contains(selection) else { return }
        commitHandler?(instances[selection])
    }

    func refreshMemory() {
        guard mode == .archicad, demoRows == nil, !instances.isEmpty else { return }
        let totals = ProcessMemory.totals(forRoots: instances.map(\.pid))
        var updated = instances
        var changed = false
        for index in updated.indices {
            if let value = totals[updated[index].pid], updated[index].memoryBytes != value {
                updated[index].memoryBytes = value
                changed = true
            }
        }
        if changed { instances = updated }
    }

    // MARK: Demo data

    /// Synthetic instances for layout QA (`--demo-rows`). PIDs are fixed so
    /// SwiftUI can reuse rows between reloads.
    static func demoInstances(_ count: Int) -> [ACInstance] {
        let projects = [
            "Ferienhaus Müller",
            "Wohnbau Ost",
            "Sanierung Rathaus",
            "Neubau Kita",
            "Umbau Werkstatt",
        ]
        return (0..<count).map { index in
            let workspace = "AP \(index + 3)"
            return ACInstance(
                pid: pid_t(9000 + index),
                bundleID: "com.graphisoft.archicad",
                project: projects[index % projects.count],
                workspace: workspace,
                detail: "\(workspace)  \u{00B7}  PID \(9000 + index)",
                isActive: index == 0,
                isHidden: count > 2 && index == 2,
                readable: true,
                memoryBytes: UInt64(3_400_000_000 + index * 700_000_000)
            )
        }
    }
}
