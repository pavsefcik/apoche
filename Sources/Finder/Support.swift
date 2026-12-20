import AppKit
import ApplicationServices
import SwiftUI

/// Spotlight on macOS 26/27 is an overlay: `NSWorkspace.frontmostApplication`
/// often keeps reporting the app underneath. The system-wide focused
/// accessibility element is the reliable signal; the window check stays as a
/// last resort for Macs without Accessibility permission.
///
/// Every check here is deliberately strict. A loose "a Spotlight window exists"
/// test closed the panel a fraction of a second after it opened while the
/// overlay was merely fading out — exactly the press-sensitive behaviour that
/// made the app feel like it was running away.
enum SpotlightDetector {
    /// Definitive: Spotlight itself is frontmost, or it owns the keyboard.
    static func isActive() -> Bool {
        isSpotlight(NSWorkspace.shared.frontmostApplication)
            || focusedElementBelongsToSpotlight()
    }

    static func isSpotlight(_ app: NSRunningApplication?) -> Bool {
        guard let app else { return false }
        let bundleID = app.bundleIdentifier?.lowercased() ?? ""
        let name = app.localizedName?.lowercased() ?? ""
        return bundleID.contains("spotlight") || name.contains("spotlight")
    }

    private static func focusedElementBelongsToSpotlight() -> Bool {
        guard Permissions.hasAccessibility else { return false }

        let systemWide = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &value
        )
        guard result == .success, let element = value else { return false }

        var pid: pid_t = 0
        guard AXUIElementGetPid(element as! AXUIElement, &pid) == .success, pid > 0 else {
            return false
        }
        return isSpotlight(NSRunningApplication(processIdentifier: pid))
    }

    /// Best-effort signal for Macs without Accessibility permission. Only a
    /// window that is fully drawn and wide enough to be the search overlay
    /// counts: the overlay keeps small, nearly transparent helper windows
    /// around, and treating those as "Spotlight is open" dismissed the panel for
    /// no reason. Callers must confirm it over more than one sample.
    static func windowIsVisible() -> Bool {
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }
        for window in windows {
            let owner = (window[kCGWindowOwnerName as String] as? String)?.lowercased() ?? ""
            guard owner.contains("spotlight") else { continue }
            let layer = window[kCGWindowLayer as String] as? Int ?? 0
            let alpha = window[kCGWindowAlpha as String] as? Double ?? 0
            let bounds = window[kCGWindowBounds as String] as? [String: Any]
            let width = (bounds?["Width"] as? Double) ?? 0
            if layer > 0, alpha > 0.9, width >= 200 {
                return true
            }
        }
        return false
    }
}

// MARK: - App

/// Brings the accessory app forward without deprecated activation APIs.
@MainActor
enum AppActivation {
    static func activate() {
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

// MARK: - Panel chrome
//
// The bookmark, history and editor windows share one look: a rounded search
// field, small icon tiles in rows, and a bordered footer. Keeping them here —
// instead of a copy per window — is what stops the three drifting apart again.

/// Rounded search field with a magnifier and a clear button.
struct SearchField: View {
    let placeholder: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var onSubmit: (() -> Void)? = nil
    /// ⌘F armed Foundation Models ranking: the field shows an Ask chip and an
    /// accent border so the mode is visible before a single key is typed.
    var armed: Bool = false
    /// Short note from the face model (FM unavailable / failed / ranking).
    var status: String? = nil

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: armed ? "sparkles" : "magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(armed ? Color.accentColor : Color.secondary)

            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused(focus)
                .onSubmit { onSubmit?() }

            if let status {
                Text(status)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(status)
            }

            if armed {
                Text(L("Ask AI"))
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.accentColor.opacity(0.16))
                    )
                    .help(L("Foundation Models ranking — ⌘F to disarm"))
            }

            if !text.isEmpty {
                Button {
                    text = ""
                    focus.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help(L("Clear"))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(armed ? Color.accentColor.opacity(0.6) : Color.white.opacity(0.12), lineWidth: 1)
        )
    }
}

/// `[⌘S] Add from Finder` / `[⌘S] Bookmark` — the action-bar button of the two
/// faces where `S` acts.
///
/// Same key cap in the same place, different words: the key does not mean the
/// same thing on both faces (Bookmarks offers what Finder has selected, Path
/// History the selected row), so the label says which. No `+` glyph — the key
/// cap is the only ornament, and `+` read as "add another" on a face that also
/// has `+`-less actions next to it.
/// The footer's keycap + label: one 10 pt semibold rounded cap in a fixed
/// column, a 10.5 pt label. Also used by action bars that want a hint rather
/// than a bordered button.
struct HUDKeyHint: View {
    let key: String
    let label: String
    var active = false
    var modifiers = ""
    var capWidth: CGFloat = 34

    var body: some View {
        HStack(spacing: 5) {
            Text(modifiers + key)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .shadow(color: active ? Color.accentColor.opacity(0.9) : .clear, radius: 4)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: capWidth, height: 16)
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

/// `[⌘S] Add from Finder` / `[⌘S] Bookmark` / `[⌘R] Reload` — an action-bar button
/// with its key. Same key cap in the same place, different words per face.
struct KeyedActionLabel: View {
    let key: String
    let title: String
    /// Fixed label width for buttons whose text changes (Add/Edit description)
    /// so the rest of the action bar never shifts between states.
    var titleWidth: CGFloat? = nil

    var body: some View {
        HStack(spacing: 5) {
            Text(key)
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .frame(width: 22, height: 14)
                .background(
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .fill(Color.primary.opacity(0.10))
                )

            Text(title)
                .frame(width: titleWidth, alignment: .leading)
        }
    }
}

struct BookmarkActionLabel: View {
    let title: String

    var body: some View {
        KeyedActionLabel(key: "\u{2318}S", title: title)
    }
}

/// Small transient confirmation shown over a panel after Copy. It never takes
/// clicks: the list stays usable while the message fades away.
struct CopyConfirmationToast: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11, weight: .semibold))
            Text(L("Copied"))
                .font(.system(size: 12, weight: .medium))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(
            Capsule().fill(Color(nsColor: .labelColor).opacity(0.9))
        )
        .foregroundStyle(Color(nsColor: .windowBackgroundColor))
        .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
        .allowsHitTesting(false)
    }
}

/// Leading slot of a list row: the 1–9 shortcut, or the row's icon while the
/// pointer is over the row.
///
/// Rows beyond the ninth keep the slot but draw nothing: the keys stop at 9, and
/// the text of every row still starts at the same x. `index` is the row's
/// position in the **visible** list — the same array `selectAndCommit` reads, so
/// "3" is always the third row on screen, whatever the filter and sort do.
///
/// The icon is the row's second reading: at rest the number answers "which key
/// opens this?", under the pointer the icon answers "what is this?" — and the
/// number is not needed while the pointer already marks the row.
struct RowBadge: View {
    let index: Int
    /// 0-based, as the list orders it.
    let selected: Bool
    /// Shown instead of the number while the pointer is over the row.
    let symbol: String
    let hovered: Bool

    var body: some View {
        Group {
            if hovered {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor.opacity(0.16))
                    .overlay(
                        Image(systemName: symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    )
                    .frame(width: 22, height: 22)
            } else if index < 9 {
                Text("\(index + 1)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(selected ? Color.white : Color.secondary)
                    .frame(width: 22, height: 22)
                    .background(
                        Circle().fill(selected ? Color.accentColor : Color.primary.opacity(0.07))
                    )
            } else {
                Color.clear.frame(width: 22, height: 22)
            }
        }
        // The row's own label already names it; a number read aloud is noise,
        // and the icon repeats what the row's text says.
        .accessibilityHidden(true)
    }
}

/// The icon a bookmark row shows under the pointer.
func pathSymbol(_ path: String) -> String {
    let lower = path.lowercased()
    if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
        return "globe"
    }
    if Bookmark.isNetworkURL(lower) {
        return "network"
    }
    var isDirectory: ObjCBool = false
    if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) {
        return isDirectory.boolValue ? "folder.fill" : "doc.fill"
    }
    return "questionmark.folder"
}

/// The swatch a copied colour puts at the **right** edge of its row, opposite
/// the number: the leading slot belongs to the 1–9 shortcut now, so the colour
/// moves to the margin. The border keeps white and near-white colours visible
/// against the panel, and the checkerboard shows through anything partly
/// transparent.
struct ColorSwatch: View {
    let color: ColorLiteral

    private let radius: CGFloat = 6

    var body: some View {
        ZStack {
            if color.alpha < 1 {
                Checkerboard()
            }

            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color(nsColor: color.nsColor))
        }
        .frame(width: 24, height: 24)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        )
        .help(color.tooltip)
        .accessibilityLabel(color.hex)
    }

    /// Four-point squares under the fill, so `#FE92F580` reads as translucent
    /// instead of as a lighter colour.
    private struct Checkerboard: View {
        private let square: CGFloat = 4

        var body: some View {
            Canvas { context, size in
                context.fill(
                    Path(CGRect(origin: .zero, size: size)),
                    with: .color(.white)
                )

                let columns = Int(ceil(size.width / square))
                let rows = Int(ceil(size.height / square))
                for row in 0..<rows {
                    for column in 0..<columns where (row + column).isMultiple(of: 2) {
                        let rect = CGRect(
                            x: CGFloat(column) * square,
                            y: CGFloat(row) * square,
                            width: square,
                            height: square
                        )
                        context.fill(
                            Path(rect),
                            with: .color(Color(nsColor: .quaternaryLabelColor))
                        )
                    }
                }
            }
        }
    }
}

/// The rounded background every list row in the panel shares: the accent fill
/// for the click/keyboard selection, and a faint neutral fill whenever the
/// pointer is over the row. The hover flag lives in the modifier so each row
/// tracks its own pointer instead of the list keeping one global hover id.
struct ListRowHighlight: ViewModifier {
    var selected: Bool
    var cornerRadius: CGFloat = 7

    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fill)
            )
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(selected ? Color.accentColor : Color.clear)
                    .frame(width: 3, height: 28)
                    .padding(.leading, 3)
            }
            .onHover { hovering = $0 }
    }

    private var fill: Color {
        if selected { return Color.accentColor.opacity(0.22) }
        return hovering ? Color.primary.opacity(0.07) : .clear
    }
}

extension View {
    /// `row.listRowHighlight(selected: id == selectedID)` — selection fill plus
    /// a hover fill that needs no click.
    func listRowHighlight(selected: Bool) -> some View {
        modifier(ListRowHighlight(selected: selected))
    }
}

// MARK: - Buttons

/// The one button look the app uses: a white fill and a hairline grey border on
/// a soft radius. AppKit's `.bordered` controls pick up the window's control
/// tint and read as flat grey blocks in a light popover; this keeps every
/// action the same weight and looks lighter than the panel behind it.
struct PanelButtonStyle: ButtonStyle {
    var role: ButtonRole?

    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration, role: role)
    }

    private struct StyleBody: View {
        let configuration: PanelButtonStyle.Configuration
        let role: ButtonRole?

        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(foreground)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .frame(minHeight: 24)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                )
                .opacity(configuration.isPressed ? 0.72 : 1)
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }

        private var foreground: Color {
            guard isEnabled else { return Color.secondary.opacity(0.7) }
            if role == .destructive { return Color.red }
            return Color.primary
        }
    }
}

extension View {
    /// `Button { … } label: { … }.panelButtonStyle()` — the app-wide look.
    func panelButtonStyle(role: ButtonRole? = nil) -> some View {
        buttonStyle(PanelButtonStyle(role: role))
    }
}
