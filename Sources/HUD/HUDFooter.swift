import SwiftUI

/// Two 33 pt footer rows: keyboard hints on top, the clickable mode bar below.
struct HUDFooter: View {
    @ObservedObject var model: HUDModel
    let onSaveBookmark: () -> Void

    private let singleLetterHelp =
        "A B P C S act as commands only while the search field is empty; \u{2325}A \u{2325}B \u{2325}P \u{2325}C \u{2325}S always do."

    var body: some View {
        VStack(spacing: 0) {
            hintRow
                .frame(height: 33)
            modeRow
                .frame(height: 33)
        }
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
        }
    }

    private var hintRow: some View {
        HStack(spacing: 12) {
            hint("\u{2191}\u{2193}", "select")
            hint("\u{21A9}", "switch")
            hint("1\u{2013}9", "direct")
            hint("esc", "close")
            Spacer(minLength: 8)
            hint("r", "reload")
        }
        .padding(.horizontal, 16)
    }

    private var modeRow: some View {
        HStack(spacing: 4) {
            if model.archicadAvailable {
                modeButton(.archicad)
            }
            modeButton(.bookmarks)
            modeButton(.paths)
            modeButton(.copies)
            Spacer(minLength: 4)
            saveButton
        }
        .padding(.horizontal, 10)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            keyCap(key)
            Text(label)
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
    }

    private func modeButton(_ mode: HUDModel.Mode) -> some View {
        let active = model.mode == mode
        return Button {
            model.selectMode(mode)
        } label: {
            HStack(spacing: 2) {
                keyCap(mode.letter)
                if active {
                    Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                }
                Text(mode.title)
                    .font(.system(size: 10.5))
                    .lineLimit(1)
                    .foregroundStyle(active ? Color.primary : Color.secondary)
            }
        }
        .buttonStyle(.plain)
        .help("\(mode.letter) \(mode.title) \u{2014} \(singleLetterHelp)")
    }

    private var saveButton: some View {
        Button(action: onSaveBookmark) {
            HStack(spacing: 2) {
                keyCap("S")
                Text("Save as Bookmark")
                    .font(.system(size: 10.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .help("Save the current selection as a bookmark. \(singleLetterHelp)")
    }

    private func keyCap(_ key: String) -> some View {
        Text(key)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(.primary)
            .fixedSize()
            .padding(.horizontal, 3.5)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.08)))
    }
}
