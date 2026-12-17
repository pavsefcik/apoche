import SwiftUI

/// Two compact footer rows: navigation hints, then the faces.
///
/// One alignment rule everywhere: a keycap of fixed width, then a label, all
/// centred in the row. Left-aligned groups start at the same x, right-aligned
/// actions end at the same x — the earlier version mixed baselines and let each
/// group size itself, which read as scattered.
///
/// Row 1 also carries `⌥⌘C Copy Path` (Finder's own, so a mention) and
/// `⌘N New File`. Row 2 carries the faces (`⌘A ⌘B ⌘P ⌘C`) and `⌘M` Merge All
/// Finders, which is a HUD command and sits with them because it acts on the
/// same thing the faces list: what Finder has open. Every HUD command is a ⌘
/// combination so bare keys always type into the search field.
struct HUDFooter: View {
    static let rowHeight: CGFloat = 26

    /// Breathing room under the last row. The window height is derived from
    /// `height`, so this is layout, not a padding the panel could clip.
    static let bottomInset: CGFloat = 5
    static let height: CGFloat = rowHeight * 2 + bottomInset

    /// Row 1 rides two points below the centre of its cell. The hints read as
    /// crowded against the divider above them; offsetting just this row buys the
    /// gap without moving Row 2, the divider, or the footer's height.
    static let hintRowOffset: CGFloat = 2

    /// Width of the keycap column. Every row uses it, so labels line up even
    /// when one combination is wider than another. 34 fits the widest caps
    /// (`⌥⌘C`, `⌘1–9`) and still lets row 2 carry "Merge All Finder Windows"
    /// inside the fixed 640 pt panel.
    private static let capWidth: CGFloat = 34

    @ObservedObject var model: HUDModel
    let onFinderAction: (FinderAction) -> Void

    var body: some View {
        VStack(spacing: 0) {
            hintRow
                .offset(y: Self.hintRowOffset)
                .frame(height: Self.rowHeight)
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
            // ← → switch faces while the filter is empty; with text they move
            // the caret instead. First in the row so the row starts with face
            // navigation, before selecting and direct-row jumps.
            hint("\u{2190} \u{2192}", "Switch")
            hint("\u{21A9}", "Select")
            hint("1\u{2013}9", "Direct", modifiers: "\u{2318}")
            hint("esc", "Close")
            // `⌘N` creates a file in Finder's folder from any face; `⌘R Reload`
            // still reloads the window list, but it lives in that face's action
            // bar so this row stays one width for all four faces.
            newFileHint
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

    /// `N New File` is the one hint on this row that is also a button: the
    /// picker it names is a HUD command, so the hint itself opens it. It lights
    /// up while the picker is up, the same accent the face buttons use.
    private var newFileHint: some View {
        Button {
            model.beginNewFilePicker()
        } label: {
            keyed("N", "New File", active: model.isPickingNewFile, modifiers: "\u{2318}")
        }
        .buttonStyle(.plain)
        .help(L("\u{2318}N \u{2014} New File"))
    }

    // MARK: Row 2 — faces + merge

    private var modeRow: some View {
        HStack(spacing: 6) {
            modeButton(.apps)
            modeButton(.bookmarks)
            modeButton(.paths)
            modeButton(.copies)

            Spacer(minLength: 6)

            Button {
                onFinderAction(.mergeWindows)
            } label: {
                keyed("M", "Merge All Finder Windows", active: false, modifiers: "\u{2318}")
            }
            .buttonStyle(.plain)
            .help(L("Merge every open Finder window into one (\u{2318}M)"))
        }
        .padding(.horizontal, 12)
    }

    private func modeButton(_ mode: HUDModel.Mode) -> some View {
        let active = model.mode == mode
        return Button {
            model.selectMode(mode)
        } label: {
            keyed(mode.keyLabel, mode.title, active: active, modifiers: "\u{2318}")
        }
        .buttonStyle(.plain)
        .help("\(mode.title) (\u{2318}\(mode.letter))")
    }

    // MARK: Shared pieces

    private func hint(_ key: String, _ label: String, modifiers: String = "") -> some View {
        keyed(key, label, active: false, modifiers: modifiers)
            .help("\(modifiers)\(key) \u{2014} \(label)")
    }

    /// Keycap + label. The active face lights its letter up in the accent
    /// colour instead of drawing a separate dot next to it.
    private func keyed(_ key: String, _ label: String, active: Bool, modifiers: String = "") -> some View {
        HUDKeyHint(key: key, label: label, active: active,
                   modifiers: modifiers, capWidth: Self.capWidth)
    }
}
