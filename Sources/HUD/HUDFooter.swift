import SwiftUI

/// Three compact footer rows: clipboard hints, faces, Finder commands.
///
/// One alignment rule everywhere: a keycap of fixed width, then a label, all
/// centred in the row. Left-aligned groups start at the same x, right-aligned
/// actions end at the same x — the earlier version mixed baselines and let each
/// group size itself, which read as scattered.
struct HUDFooter: View {
    static let height: CGFloat = 78
    static let rowHeight: CGFloat = 26

    /// Width of the keycap column. Every row uses it, so labels line up even
    /// when one combination is wider than another.
    private static let capWidth: CGFloat = 44

    @ObservedObject var model: HUDModel
    let onSaveBookmark: () -> Void
    let onFinderAction: (FinderAction) -> Void

    var body: some View {
        VStack(spacing: 0) {
            hintRow.frame(height: Self.rowHeight)
            modeRow.frame(height: Self.rowHeight)
            actionRow.frame(height: Self.rowHeight)
        }
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
        }
    }

    // MARK: Row 1 — navigation

    private var hintRow: some View {
        HStack(spacing: 10) {
            hint("\u{2191}\u{2193}", "Select")
            hint("\u{21A9}", "Open")
            hint("1\u{2013}9", "Direct")
            hint("esc", "Close")
            Spacer(minLength: 6)
            hint("R", "Reload")
        }
        .padding(.horizontal, 12)
    }

    // MARK: Row 2 — faces + save

    private var modeRow: some View {
        HStack(spacing: 8) {
            if model.archicadAvailable {
                modeButton(.archicad)
            }
            modeButton(.bookmarks)
            modeButton(.paths)
            modeButton(.copies)
            Spacer(minLength: 6)
            Button(action: onSaveBookmark) {
                keyed("S", "Save as Bookmark", active: false)
            }
            .buttonStyle(.plain)
            .help("Save the current selection as a bookmark (S)")
        }
        .padding(.horizontal, 12)
    }

    private func modeButton(_ mode: HUDModel.Mode) -> some View {
        let active = model.mode == mode
        return Button {
            model.selectMode(mode)
        } label: {
            keyed(mode.keyLabel, mode.title, active: active)
        }
        .buttonStyle(.plain)
        .help("\(mode.title) (\(mode.letter), or \u{2318}\(mode.number))")
    }

    // MARK: Row 3 — Finder commands

    private var actionRow: some View {
        HStack(spacing: 10) {
            action("C", modifiers: "\u{2325}\u{2318}", "Copy Path", .copyPath)
            action("G", modifiers: "\u{21E7}\u{2318}", "Go to Folder", .goToFolder)
            hint("M", "Merge All Finders")
            Spacer(minLength: 6)
        }
        .padding(.horizontal, 12)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.05)).frame(height: 1)
        }
    }

    private func action(_ key: String, modifiers: String, _ label: String, _ action: FinderAction) -> some View {
        Button {
            onFinderAction(action)
        } label: {
            keyed(key, label, active: false, modifiers: modifiers)
        }
        .buttonStyle(.plain)
        .help("\(modifiers)\(key) \u{2014} \(label)")
    }

    // MARK: Shared pieces

    private func hint(_ key: String, _ label: String) -> some View {
        keyed(key, label, active: false)
    }

    /// Keycap + label. The active face lights its letter up in the accent
    /// colour instead of drawing a separate dot next to it.
    private func keyed(_ key: String, _ label: String, active: Bool, modifiers: String = "") -> some View {
        HStack(spacing: 5) {
            Text(modifiers + key)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .shadow(color: active ? Color.accentColor.opacity(0.9) : .clear, radius: 4)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: Self.capWidth, height: 16)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(active ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.08))
                )

            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }
}
