import AppKit
import SwiftUI

/// Bookmarks face: search, sort, ranked rows, and the inline add/edit form.
/// The panel header and the mode bar live in `HUDView`/`HUDFooter`; this view
/// only owns the face body.
struct BookmarksView: View {
    @ObservedObject var model: BookmarksPanelModel
    let focusGeneration: Int
    let blurGeneration: Int
    let bodyHeight: CGFloat

    @FocusState private var searchFocused: Bool
    @State private var focusTask: DispatchWorkItem?

    @State private var lastClickID: Bookmark.ID?
    @State private var hoveredID: Bookmark.ID?
    @State private var lastClickAt = Date.distantPast

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: 50)
            content
                .frame(height: bodyHeight - 50 - HUDModel.actionBarHeight)
            actionBar
                .frame(height: HUDModel.actionBarHeight)
        }
        .onChange(of: focusGeneration) { _, _ in
            focusSearchField()
        }
        .onChange(of: blurGeneration) { _, _ in
            blurSearchField()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            SearchField(
                placeholder: L("Press space to filter bookmarks"),
                text: $model.query,
                focus: $searchFocused,
                onSubmit: { model.commit() }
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
        let checked = model.deleteSelection.contains(bookmark.id)

        return HStack(spacing: 10) {
            // Delete mode owns the leading slot with its checkbox; otherwise the
            // slot carries the row's 1–9 shortcut.
            if model.deleteMode {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(checked ? Color.accentColor : Color.secondary)
                    .padding(.leading, 2)
            } else {
                RowBadge(index: index,
                         selected: selected,
                         symbol: pathSymbol(bookmark.path),
                         hovered: hoveredID == bookmark.id)
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(bookmark.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)

                    if bookmark.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }

                if !bookmark.description.isEmpty {
                    Text(bookmark.description)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text(bookmark.path)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowHighlight(selected: selected && !model.deleteMode)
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
            if !model.deleteMode {
                Button(L("Open")) {
                    model.select(bookmark)
                    model.commit()
                }
                Button(L("Open in New Window")) {
                    model.select(bookmark)
                    model.commit(openMode: .newWindow)
                }
                Button(L("Open in New Tab")) {
                    model.select(bookmark)
                    model.commit(openMode: .newTab)
                }
                Button(L("Edit")) {
                    model.select(bookmark)
                    model.presentEditor(existing: bookmark, initialPath: bookmark.path)
                }
                Button(bookmark.pinned ? L("Unpin") : L("Pin")) {
                    model.togglePin(bookmark)
                }
                Divider()
                Button(L("Copy Path")) {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(bookmark.path, forType: .string)
                }
                Divider()
                Button(L("Delete"), role: .destructive) {
                    model.beginDeleteMode(with: bookmark)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: model.isSearching ? "magnifyingglass" : "bookmark")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)

            Text(model.isSearching ? L("No matches") : L("No bookmarks yet"))
                .font(.headline)

            if !model.isSearching {
                Text(L("Add one from Finder or with Add Bookmark."))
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
            if model.deleteMode {
                Button(model.deleteButtonTitle) {
                    model.performDelete()
                }
                .disabled(model.deleteSelection.isEmpty)
                .buttonStyle(PanelButtonStyle())

                Button(model.allSelected ? L("Deselect All") : L("Select All")) {
                    if model.allSelected {
                        model.deleteSelection.removeAll()
                    } else {
                        model.deleteSelection = Set(model.results.map(\.id))
                    }
                }
                .disabled(model.results.isEmpty)
                .buttonStyle(PanelButtonStyle())

                Spacer(minLength: 0)

                Button(L("Cancel")) {
                    endDeleteMode()
                    focusSearchField()
                }
                .buttonStyle(PanelButtonStyle())
            } else {
                Button {
                    model.presentEditor(existing: nil, initialPath: model.suggestedPath)
                } label: {
                    BookmarkActionLabel(title: L("Add from Finder"))
                }
                .help(L("Add a bookmark for what Finder has selected (S)"))
                .buttonStyle(PanelButtonStyle())

                Button(L("Edit")) {
                    guard let bookmark = model.selectedResult else { return }
                    model.presentEditor(existing: bookmark, initialPath: bookmark.path)
                }
                .disabled(model.selectedResult == nil)
                .help(L("Edit Bookmark"))
                .buttonStyle(PanelButtonStyle())

                Button(L("Delete")) {
                    model.beginDeleteMode(with: model.selectedResult)
                }
                .disabled(model.selectedResult == nil)
                .help(L("Delete"))
                .buttonStyle(PanelButtonStyle())

                Button(L("Open")) {
                    model.commit()
                }
                .disabled(model.selectedResult == nil)
                .help(L("Open"))
                .buttonStyle(PanelButtonStyle())

                Spacer(minLength: 0)
            }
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
        if model.deleteMode {
            model.toggleDelete(bookmark)
            return
        }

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

    private func endDeleteMode() {
        model.endDeleteMode()
        lastClickID = nil
        lastClickAt = .distantPast
    }

    private func focusSearchField() {
        // The panel becomes key only after it is on screen; focusing before
        // that leaves the field unfocused and the first keystroke lost. The
        // task is kept so leaving search mode can cancel a pending focus.
        focusTask?.cancel()
        let task = DispatchWorkItem { searchFocused = true }
        focusTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: task)
    }

    /// Leaving search mode must also clear SwiftUI's own focus state: telling
    /// AppKit off the record let the field take the keyboard back, which made
    /// disarming cost a second backspace.
    private func blurSearchField() {
        focusTask?.cancel()
        focusTask = nil
        searchFocused = false
    }
}

/// Native pop-up button: one click opens the list, the width never changes with
/// the selected title (so the search field does not jump).
private struct SortPopUpButton: NSViewRepresentable {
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
