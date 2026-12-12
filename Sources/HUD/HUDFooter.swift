import SwiftUI

/// Three 33 pt footer rows, all on one alignment rule: a keycap of a fixed
/// width, then a label, baseline-aligned, with one spacing value everywhere.
/// The faces are a click bar in the middle row; the Finder commands that are
/// **not** global shortcuts live in the bottom row so the panel can advertise
/// them without claiming a key that other apps may own.
struct HUDFooter: View {
    static let height: CGFloat = 99
    static let rowHeight: CGFloat = 33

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
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            hint("\u{2191}\u{2193}", "Select")
            hint("\u{21A9}", "Open")
            hint("\u{2318}1\u{2013}4", "Face")
            hint("esc", "Close")
            Spacer(minLength: 8)
            hint("\u{2318}R", "Reload")
        }
        .padding(.horizontal, 16)
    }

    // MARK: Row 2 — faces + save

    private var modeRow: some View {
        HStack(spacing: 6) {
            if model.archicadAvailable {
                modeButton(.archicad)
            }
            modeButton(.bookmarks)
            modeButton(.paths)
            modeButton(.copies)
            Spacer(minLength: 6)
            Button(action: onSaveBookmark) {
                keyed("\u{2318}S", "Save as Bookmark", active: false)
            }
            .buttonStyle(.plain)
            .help("Save the current selection as a bookmark (\u{2318}S)")
        }
        .padding(.horizontal, 10)
    }

    private func modeButton(_ mode: HUDModel.Mode) -> some View {
        let active = model.mode == mode
        return Button {
            model.selectMode(mode)
        } label: {
            HStack(spacing: 4) {
                keyed(mode.keyLabel, mode.title, active: active)
                if active {
                    Circle().fill(Color.accentColor).frame(width: 4, height: 4)
                }
            }
        }
        .buttonStyle(.plain)
        .help("\(mode.title) (\u{2318}\(mode.number))")
    }

    // MARK: Row 3 — Finder commands

    private var actionRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            action("C", modifiers: "\u{2303}\u{2325}\u{2318}", "Copy Path", .copyPath)
            action("G", modifiers: "\u{21E7}\u{2318}", "Go to Path", .goToFolder)
            action("M", modifiers: "\u{2303}\u{2318}", "Merge All Finders", .mergeWindows)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 16)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.05)).frame(height: 1)
        }
    }

    private func action(_ key: String, modifiers: String, _ label: String, _ action: FinderAction) -> some View {
        Button {
            onFinderAction(action)
        } label: {
            KeyedLabel(key: key, modifiers: modifiers, label: label)
        }
        .buttonStyle(.plain)
        .help("\(modifiers)\(key) \u{2014} \(label)")
    }

    // MARK: Shared pieces

    /// One hint: keycap and label on the same baseline, same metrics as every
    /// other hint so the row reads as a table instead of a sprinkle.
    private func hint(_ key: String, _ label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            KeyCap(key: key, modifiers: "")
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private func keyed(_ key: String, _ label: String, active: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            KeyCap(key: key, modifiers: "")
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }
}

/// Keycap and label with a fixed keycap column, so every row lines up no matter
/// how long the combination is.
private struct KeyedLabel: View {
    let key: String
    let modifiers: String
    let label: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            HStack(spacing: 0) {
                Text(modifiers)
                Text(key)
            }
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(.primary)
            .fixedSize()
            .frame(minWidth: 34, alignment: .leading)
            .padding(.horizontal, 3.5)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.08)))

            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

/// The one keycap shape the footer uses.
private struct KeyCap: View {
    let key: String
    let modifiers: String

    var body: some View {
        (Text(modifiers) + Text(key))
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(.primary)
            .fixedSize()
            .frame(minWidth: 16, alignment: .center)
            .padding(.horizontal, 3.5)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.08)))
    }
}
