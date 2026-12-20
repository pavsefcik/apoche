import AppKit
import SwiftUI

/// Copy History face: everything copied anywhere in macOS, newest first, with
/// filter, copy and clear.
struct CopiesView: View {
    @ObservedObject var model: CopiesPanelModel
    let focusGeneration: Int
    let bodyHeight: CGFloat

    @FocusState private var searchFocused: Bool
    @State private var focusTask: DispatchWorkItem?

    @State private var lastClickID: CopyRow.ID?
    @State private var lastClickAt = Date.distantPast
    @State private var showCopied = false
    @State private var copyToastTask: DispatchWorkItem?

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: 50)
            content
                .frame(height: bodyHeight - 50 - HUDModel.actionBarHeight)
            actionBar
                .frame(height: HUDModel.actionBarHeight)
        }
        .overlay(alignment: .bottom) {
            if showCopied {
                CopyConfirmationToast()
                    .padding(.bottom, 44)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .onAppear {
            focusSearchField()
        }
        .onChange(of: focusGeneration) { _, _ in
            focusSearchField()
        }
        .onChange(of: model.copiedGeneration) { _, _ in
            showCopiedConfirmation()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            SearchField(
                placeholder: L(model.askArmed ? "Ask what you are looking for" : "Filter copy history"),
                text: $model.query,
                focus: $searchFocused,
                onSubmit: model.copySelected,
                armed: model.askArmed,
                status: model.isRanking ? L("Ranking…") : model.askStatus
            )

            SortPopUpButton(selection: $model.sort)
                .help(L("Sort copies"))
        }
        .padding(.horizontal, 14)
    }

    @ViewBuilder
    private var content: some View {
        if model.entries.isEmpty {
            emptyState
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(model.entries.enumerated()), id: \.element.id) { index, entry in
                            CopyRowView(
                                row: entry,
                                index: index,
                                selected: entry.id == model.selectedID,
                                onClick: { handleClick(entry) },
                                onTogglePin: {
                                    model.select(entry)
                                    model.togglePin(entry)
                                },
                                onCopy: {
                                    model.select(entry)
                                    model.copySelected()
                                },
                                onEditDescription: {
                                    model.select(entry)
                                    model.beginDescriptionEdit()
                                },
                                onBookmark: {
                                    model.select(entry)
                                    model.requestBookmark()
                                },
                                onOpen: {
                                    model.select(entry)
                                    model.openSelectedPath()
                                },
                                onReveal: {
                                    model.select(entry)
                                    model.revealSelectedInFinder()
                                },
                                onBrowser: {
                                    model.select(entry)
                                    model.openSelectedInBrowser()
                                },
                                onDelete: {
                                    model.select(entry)
                                    model.deleteSelected()
                                }
                            )
                            .id(entry.id)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: model.scrollRequest) { _, request in
                    guard let request else { return }
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(request.id, anchor: .center)
                    }
                }
                .onAppear {
                    // Coming back from the inline editor recreates this list;
                    // the pending scroll request would otherwise not fire.
                    guard let request = model.scrollRequest else { return }
                    DispatchQueue.main.async {
                        proxy.scrollTo(request.id, anchor: .center)
                    }
                }
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.94),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: model.isFiltering ? "magnifyingglass" : "doc.on.doc")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)

            Text(model.isFiltering ? L("No matches") : L("No copies yet"))
                .font(.headline)

            if !model.isFiltering {
                Text(L("Copy any text and it appears here."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var actionBar: some View {
        HStack(spacing: 12) {
            Button {
                model.requestBookmark()
            } label: {
                KeyedActionLabel(key: "\u{2318}S", title: L("Add as Bookmark"))
            }
            .disabled(!model.canBookmarkSelected)
            .buttonStyle(PanelButtonStyle())
            .help(L("Add the selected path as a pinned bookmark (\u{2318}S)"))

            Button {
                model.copySelected()
            } label: {
                KeyedActionLabel(key: "\u{2318}C", title: L("Copy"))
            }
            .disabled(model.selected == nil)
            .buttonStyle(PanelButtonStyle())
            .help(L("Copy the selected item (\u{2318}C)"))

            Button {
                model.beginDescriptionEdit()
            } label: {
                KeyedActionLabel(
                    key: "\u{2318}D",
                    title: model.selectedDescription.isEmpty ? L("Add description") : L("Edit description")
                )
            }
            .disabled(model.selected == nil)
            .buttonStyle(PanelButtonStyle())
            .help(L("Edit the copy and its description (\u{2318}D)"))

            Button {
                model.deleteSelected()
            } label: {
                KeyedActionLabel(key: "\u{2318}\u{232B}", title: L("Delete"))
            }
            .disabled(model.selected == nil)
            .buttonStyle(PanelButtonStyle())
            .help(L("Delete the selected copy (\u{2318}\u{232B})"))

            Spacer(minLength: 0)

            Button {
                model.toggleAsk()
                focusSearchField()
            } label: {
                HUDKeyHint(key: "F", label: L("Ask AI"), active: model.askArmed, modifiers: "\u{2318}")
            }
            .buttonStyle(.plain)
            .help(L("Ask AI — rank these entries by a description (\u{2318}F)"))
        }
        .padding(.horizontal, 14)
        .frame(maxHeight: .infinity)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.06))
                .frame(height: 1)
                .padding(.top, HUDModel.actionBarDividerInset)
        }
    }

    private func handleClick(_ entry: CopyRow) {
        let now = Date()
        if lastClickID == entry.id,
           now.timeIntervalSince(lastClickAt) < 0.4 {
            lastClickID = nil
            lastClickAt = .distantPast
            model.select(entry)
            model.copySelected()
            return
        }

        lastClickID = entry.id
        lastClickAt = now
        model.select(entry)
        focusSearchField()
    }

    private func focusSearchField() {
        // The panel becomes key only after it is on screen; focusing before
        // that leaves the field unfocused and the first keystroke lost. The
        // task is kept so a newer focus request can cancel the pending one.
        focusTask?.cancel()
        let task = DispatchWorkItem { searchFocused = true }
        focusTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: task)
    }


    private func showCopiedConfirmation() {
        copyToastTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) {
            showCopied = true
        }

        let task = DispatchWorkItem {
            withAnimation(.easeIn(duration: 0.18)) {
                showCopied = false
            }
        }
        copyToastTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: task)
    }
}

/// One row of the copy history. A separate view so moving the selection — an
/// arrow key — rebuilds only the two rows whose `selected` changed.
private struct CopyRowView: View, Equatable {
    let row: CopyRow
    /// Position in the visible list, for the 1–9 shortcut.
    let index: Int
    let selected: Bool
    let onClick: () -> Void
    let onTogglePin: () -> Void
    let onCopy: () -> Void
    let onEditDescription: () -> Void
    let onBookmark: () -> Void
    let onOpen: () -> Void
    let onReveal: () -> Void
    let onBrowser: () -> Void
    let onDelete: () -> Void

    @State private var hovered = false

    // A copy whose whole text is one colour is still copied verbatim; the
    // swatch only decides how the row is drawn.
    private var color: ColorLiteral? { row.color }
    // Display only: the stored text, and what Copy puts back on the pasteboard,
    // is always `row.text`.
    private var preview: CopyPreview { row.preview }

    var body: some View {
        HStack(spacing: 10) {
            RowBadge(index: index,
                     selected: selected,
                     symbol: color == nil ? "doc.on.doc" : "paintpalette",
                     hovered: hovered)

            VStack(alignment: .leading, spacing: 1) {
                Text(preview.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)

                if let detail = preview.detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                if let color {
                    Text(color.summary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if !row.note.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "text.bubble")
                            .font(.system(size: 9, weight: .semibold))
                        Text(row.note)
                            .font(.system(size: 10.5))
                            .lineLimit(2)
                    }
                    .foregroundStyle(.secondary)
                    .help(row.note)
                }

                HStack(spacing: 6) {
                    Text(row.dateText)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)

                    Text(row.characterText)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 0)

            if let color {
                ColorSwatch(color: color)
            }

            // Fixed trailing slot: the pin never moves, and ⌘P appears beside
            // it while the pointer is over the row.
            HStack(spacing: 4) {
                if hovered {
                    Button {
                        onTogglePin()
                    } label: {
                        Image(systemName: row.pinned ? "pin.slash" : "pin")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(row.pinned ? Color.accentColor : Color.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(row.pinned ? L("Unpin (\u{2318}P)") : L("Pin (\u{2318}P)"))
                } else if row.pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 20, height: 20)
                        .help(L("Pinned — exempt from the cap and Clear All"))
                } else {
                    Color.clear.frame(width: 20, height: 20)
                }
            }
            .frame(width: 24, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowHighlight(selected: selected)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0).onEnded { value in
                guard abs(value.translation.width) < 3,
                      abs(value.translation.height) < 3 else {
                    return
                }
                onClick()
            }
        )
        .contextMenu {
            let path = BookmarkCoordinator.shared.preferredNewBookmarkPath(forCopiedText: row.text)
            if let path {
                Button(L("Open")) { onOpen() }
                    .keyboardShortcut(.defaultAction)
                if FileManager.default.fileExists(atPath: path) {
                    Button(L("Show in Finder")) { onReveal() }
                }
                let lower = path.lowercased()
                if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                    Button(L("Open in Browser")) { onBrowser() }
                }
                Divider()
            }
            Button(L("Copy")) { onCopy() }
                .keyboardShortcut("c", modifiers: .command)
            Button(row.note.isEmpty ? L("Add description") : L("Edit description")) {
                onEditDescription()
            }
            .keyboardShortcut("d", modifiers: .command)
            if path != nil {
                Button(L("Add as Bookmark")) { onBookmark() }
                    .keyboardShortcut("s", modifiers: .command)
            }
            Button(row.pinned ? L("Unpin") : L("Pin")) { onTogglePin() }
                .keyboardShortcut("p", modifiers: .command)
            Divider()
            Button(L("Delete"), role: .destructive) { onDelete() }
                .keyboardShortcut(.delete, modifiers: .command)
        }
    }

    static func == (first: CopyRowView, second: CopyRowView) -> Bool {
        // `index` is part of the comparison: filtering can move an unchanged row
        // to another position, and the number in its badge has to follow.
        first.row === second.row
            && first.selected == second.selected
            && first.index == second.index
    }
}
