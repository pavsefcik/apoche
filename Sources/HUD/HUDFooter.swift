import SwiftUI

/// Two compact footer rows: navigation hints, then the faces.
///
/// One alignment rule everywhere: a keycap of fixed width, then a label, all
/// centred in the row. Left-aligned groups start at the same x, right-aligned
/// actions end at the same x — the earlier version mixed baselines and let each
/// group size itself, which read as scattered.
///
/// Row 1 also carries `⌥⌘C Copy Path` (Finder's own, so a mention) and, on the
/// Archicad face, `R Reload`. Row 2 carries the faces and `M` Merge All
/// Finders, which is a HUD command and sits with them because it acts on the
/// same thing the faces list: what Finder has open.
struct HUDFooter: View {
    static let rowHeight: CGFloat = 26

    /// Breathing room under the last row. The window height is derived from
    /// `height`, so this is layout, not a padding the panel could clip.
    static let bottomInset: CGFloat = 5
    static let height: CGFloat = rowHeight * 2 + bottomInset

    /// Width of the keycap column. Every row uses it, so labels line up even
    /// when one combination is wider than another. 34, not 44: the widest cap is
    /// `space` at 30 and `⌥⌘C` at 28, and those ten points are what let row 1
    /// hold six hints plus the right-aligned Finder note, and row 2 carry
    /// "Merge All Finder Windows", inside the fixed 640 pt panel.
    private static let capWidth: CGFloat = 34

    @ObservedObject var model: HUDModel
    let onFinderAction: (FinderAction) -> Void

    var body: some View {
        VStack(spacing: 0) {
            hintRow.frame(height: Self.rowHeight)
            modeRow.frame(height: Self.rowHeight)
        }
        .padding(.bottom, Self.bottomInset)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
        }
    }

    // MARK: Row 1 — navigation

    private var hintRow: some View {
        HStack(spacing: 6) {
            hint("\u{2191}\u{2193}", "Move")
            hint("space", "Search")
            hint("\u{21A9}", "Select")
            hint("1\u{2013}9", "Direct")
            hint("esc", "Close")
            // Reloading only means something for the instance list; the list
            // faces follow their stores live, so the key is theirs to type.
            if model.mode == .archicad {
                hint("R", "Reload")
            }
            Spacer(minLength: 6)
            // The right edge belongs to Finder's own combination, always:
            // it is the one entry here the HUD does not run, so it reads as a
            // note in the margin rather than as the next command in the list.
            copyPathHint
        }
        .padding(.horizontal, 12)
    }

    /// Finder's own Copy as Pathname: listed, never run, never registered.
    private var copyPathHint: some View {
        hint("C", "Copy Path in Finder", modifiers: "\u{2325}\u{2318}")
    }

    // MARK: Row 2 — faces + merge

    private var modeRow: some View {
        HStack(spacing: 6) {
            if model.archicadAvailable {
                modeButton(.archicad)
            }
            modeButton(.bookmarks)
            modeButton(.paths)
            modeButton(.copies)

            Spacer(minLength: 6)

            Button {
                onFinderAction(.mergeWindows)
            } label: {
                keyed("M", "Merge All Finder Windows", active: false)
            }
            .buttonStyle(.plain)
            .help(L("Merge every open Finder window into one (M)"))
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

    // MARK: Shared pieces

    private func hint(_ key: String, _ label: String, modifiers: String = "") -> some View {
        keyed(key, label, active: false, modifiers: modifiers)
            .help("\(modifiers)\(key) \u{2014} \(label)")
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
                // A safety net, not a design: the row is measured to fit at full
                // size, and a longer localisation scales down instead of
                // clipping against the panel's fixed width.
                .minimumScaleFactor(0.85)
        }
    }
}
