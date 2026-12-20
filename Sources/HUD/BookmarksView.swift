import AppKit
import SwiftUI

/// Bookmarks face: search, sort, ranked rows, and the inline add/edit form.
/// The panel header and the mode bar live in `HUDView`/`HUDFooter`; this view
/// only owns the face body.
struct BookmarksView: View {
    @ObservedObject var model: BookmarksPanelModel
    let focusGeneration: Int
    let bodyHeight: CGFloat

    @FocusState private var searchFocused: Bool
    @State private var focusTask: DispatchWorkItem?

    @State private var lastClickID: Bookmark.ID?
    @State private var hoveredID: Bookmark.ID?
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
                placeholder: L(model.askArmed ? "Ask what you are looking for" : "Filter bookmarks"),
                text: $model.query,
                focus: $searchFocused,
                onSubmit: { model.commit() },
                armed: model.askArmed,
                status: model.isRanking ? L("Ranking…") : model.askStatus
            )

            SortPopUpButton(selection: $model.sort)
                .help(L("Sort bookmarks"))
        }
        .padding(.horizontal, 14)
    }

    @ViewBuilder
    private var content: some View {
        if model.results.isEmpty {
            emptyState
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(model.results.enumerated()), id: \.element.id) { index, bookmark in
                            row(for: bookmark, index: index)
                                .id(bookmark.id)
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

    private func row(for bookmark: Bookmark, index: Int) -> some View {
        let selected = bookmark.id == model.selectedID

        return HStack(spacing: 10) {
            RowBadge(index: index,
                     selected: selected,
                     symbol: pathSymbol(bookmark.path),
                     hovered: hoveredID == bookmark.id)

            VStack(alignment: .leading, spacing: 1) {
                Text(bookmark.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)

                if !bookmark.description.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "text.bubble")
                            .font(.system(size: 9, weight: .semibold))
                        Text(bookmark.description)
                            .font(.system(size: 10.5))
                            .lineLimit(2)
                    }
                    .foregroundStyle(.secondary)
                    .help(bookmark.description)
                }

                Text(bookmark.path)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 0)

            // Fixed trailing slot: the pin never moves, and ⌘P appears beside
            // it while the pointer is over the row.
            HStack(spacing: 4) {
                if hoveredID == bookmark.id {
                    Button {
                        model.togglePin(bookmark)
                    } label: {
                        Image(systemName: bookmark.pinned ? "pin.slash" : "pin")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(bookmark.pinned ? Color.accentColor : Color.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(bookmark.pinned ? L("Unpin (\u{2318}P)") : L("Pin (\u{2318}P)"))
                } else if bookmark.pinned {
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
        // The badge swaps number for icon while the pointer is over the row, so
        // the hover is tracked per row and one id is enough.
        .onHover { inside in
            if inside {
                hoveredID = bookmark.id
            } else if hoveredID == bookmark.id {
                hoveredID = nil
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0).onEnded { value in
                guard abs(value.translation.width) < 3,
                      abs(value.translation.height) < 3 else {
                    return
                }
                handleClick(bookmark)
            }
        )
        .contextMenu {
            Button(L("Open")) {
                model.select(bookmark)
                model.commit()
            }
            .keyboardShortcut(.defaultAction)
            if FileManager.default.fileExists(atPath: bookmark.path) {
                Button(L("Show in Finder")) {
                    model.revealInFinder(bookmark)
                }
            }
            let lower = bookmark.path.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                Button(L("Open in Browser")) {
                    model.openInBrowser(bookmark)
                }
            }
            Divider()
            Button(L("Copy")) {
                model.select(bookmark)
                model.copySelected()
            }
            .keyboardShortcut("c", modifiers: .command)
            Button(bookmark.description.isEmpty ? L("Add description") : L("Edit description")) {
                model.select(bookmark)
                model.editSelected()
            }
            .keyboardShortcut("d", modifiers: .command)
            Button(bookmark.pinned ? L("Unpin") : L("Pin")) {
                model.togglePin(bookmark)
            }
            .keyboardShortcut("p", modifiers: .command)
            Divider()
            Button(L("Delete"), role: .destructive) {
                model.select(bookmark)
                model.deleteSelected()
            }
            .keyboardShortcut(.delete, modifiers: .command)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: model.isSearching ? "magnifyingglass" : "bookmark")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)

            Text(model.isSearching ? L("No matches") : L("No saved paths yet"))
                .font(.headline)

            if !model.isSearching {
                Text(L("Copied paths appear here automatically; add one from Finder with \u{2318}S."))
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
                model.addFromFinder()
            } label: {
                BookmarkActionLabel(title: L("Save from Finder"))
            }
            .help(L("Add a pinned bookmark for what Finder has selected (\u{2318}S)"))
            .buttonStyle(PanelButtonStyle())

            Button {
                model.copySelected()
            } label: {
                KeyedActionLabel(key: "\u{2318}C", title: L("Copy"))
            }
            .disabled(model.selectedResult == nil)
            .buttonStyle(PanelButtonStyle())
            .help(L("Copy the selected path (\u{2318}C)"))

            Button {
                model.editSelected()
            } label: {
                KeyedActionLabel(
                    key: "\u{2318}D",
                    title: model.selectedResult?.description.isEmpty == false
                        ? L("Edit description")
                        : L("Add description")
                )
            }
            .disabled(model.selectedResult == nil)
            .buttonStyle(PanelButtonStyle())
            .help(L("Description for the selected entry — title, description and path editor (\u{2318}D)"))

            Button {
                model.deleteSelected()
            } label: {
                KeyedActionLabel(key: "\u{2318}\u{232B}", title: L("Delete"))
            }
            .disabled(model.selectedResult == nil)
            .buttonStyle(PanelButtonStyle())
            .help(L("Delete the selected entry (\u{2318}\u{232B})"))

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

    private func handleClick(_ bookmark: Bookmark) {
        let now = Date()
        if lastClickID == bookmark.id,
           now.timeIntervalSince(lastClickAt) < 0.4 {
            lastClickID = nil
            lastClickAt = .distantPast
            model.select(bookmark)
            model.commit()
            return
        }

        lastClickID = bookmark.id
        lastClickAt = now
        model.select(bookmark)
        focusSearchField()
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

    private func focusSearchField() {
        // The panel becomes key only after it is on screen; focusing before
        // that leaves the field unfocused and the first keystroke lost. The
        // task is kept so a newer focus request can cancel the pending one.
        focusTask?.cancel()
        let task = DispatchWorkItem { searchFocused = true }
        focusTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: task)
    }

}

/// Native pop-up button: one click opens the list, the width never changes with
/// the selected title (so the search field does not jump).
struct SortPopUpButton: NSViewRepresentable {
    @Binding var selection: BookmarkSort

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection)
    }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.addItems(withTitles: BookmarkSort.allCases.map(\.title))
        button.target = context.coordinator
        button.action = #selector(Coordinator.changed(_:))
        button.controlSize = .small
        button.bezelStyle = .rounded
        button.font = .systemFont(ofSize: 11)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 132).isActive = true
        if let index = BookmarkSort.allCases.firstIndex(of: selection) {
            button.selectItem(at: index)
        }
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.selection = $selection
        guard let index = BookmarkSort.allCases.firstIndex(of: selection),
              button.indexOfSelectedItem != index else {
            return
        }
        button.selectItem(at: index)
    }

    final class Coordinator: NSObject {
        var selection: Binding<BookmarkSort>

        init(selection: Binding<BookmarkSort>) {
            self.selection = selection
        }

        @objc func changed(_ sender: NSPopUpButton) {
            let index = sender.indexOfSelectedItem
            guard BookmarkSort.allCases.indices.contains(index) else { return }
            selection.wrappedValue = BookmarkSort.allCases[index]
        }
    }
}
