import AppKit
import SwiftUI

/// Path History face: copied paths with filter, copy/open/bookmark/delete and
/// clear. The panel header and mode bar belong to the HUD.
struct PathsView: View {
    @ObservedObject var model: PathsPanelModel
    let focusGeneration: Int
    let bodyHeight: CGFloat

    @FocusState private var searchFocused: Bool
    @State private var focusTask: DispatchWorkItem?

    @State private var lastClickID: HistoryEntry.ID?
    @State private var hoveredID: HistoryEntry.ID?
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
        HStack(spacing: 12) {
            SearchField(
                placeholder: L(model.askArmed ? "Ask what you are looking for" : "Filter path history"),
                text: $model.query,
                focus: $searchFocused,
                onSubmit: { model.commit() },
                armed: model.askArmed,
                status: model.isRanking ? L("Ranking…") : model.askStatus
            )

            Spacer(minLength: 0)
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
                            row(for: entry, index: index)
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

    private func row(for entry: HistoryEntry, index: Int) -> some View {
        let selected = entry.id == model.selectedID

        return HStack(spacing: 10) {
            RowBadge(index: index,
                     selected: selected,
                     symbol: "clock.arrow.circlepath",
                     hovered: hoveredID == entry.id)

            VStack(alignment: .leading, spacing: 1) {
                Text(Bookmark.automaticTitle(for: entry.path))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)

                Text(entry.path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 0)

            if entry.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .help(L("Pinned — exempt from the cap and Clear All"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowHighlight(selected: selected)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                hoveredID = entry.id
            } else if hoveredID == entry.id {
                hoveredID = nil
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0).onEnded { value in
                guard abs(value.translation.width) < 3,
                      abs(value.translation.height) < 3 else {
                    return
                }
                handleClick(entry)
            }
        )
        .contextMenu {
            Button(L("Copy Path")) {
                model.select(entry)
                model.copySelected()
            }
            Button(entry.pinned ? L("Unpin") : L("Pin")) {
                model.togglePin(entry)
            }
            Button(L("Open")) {
                model.select(entry)
                model.commit()
            }
            Button(L("Open in New Window")) {
                model.select(entry)
                model.commit(openMode: .newWindow)
            }
            Button(L("Open in New Tab")) {
                model.select(entry)
                model.commit(openMode: .newTab)
            }
            Button(L("Add Bookmark…")) {
                model.select(entry)
                model.requestBookmark()
            }
            Divider()
            Button(L("Delete"), role: .destructive) { model.remove(entry) }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: model.isFiltering ? "magnifyingglass" : "clock.arrow.circlepath")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)

            Text(model.isFiltering ? L("No matches") : L("No copied paths yet"))
                .font(.headline)

            if !model.isFiltering {
                Text(L("Use Copy Path in Finder — or press ⌥⌘C — and it appears here."))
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
                BookmarkActionLabel(title: L("Bookmark"))
            }
            .help(L("Add a bookmark for the selected path (\u{2318}S)"))
            .disabled(model.selected == nil)
            .buttonStyle(PanelButtonStyle())

            Button {
                model.copySelected()
            } label: {
                KeyedActionLabel(key: "\u{2318}C", title: L("Copy"))
            }
            .disabled(model.selected == nil)
            .buttonStyle(PanelButtonStyle())
            .help(L("Copy the selected path (\u{2318}C)"))

            Button {
                model.togglePinSelected()
            } label: {
                Label(model.selected?.pinned == true ? L("Unpin") : L("Pin"),
                      systemImage: model.selected?.pinned == true ? "pin.slash" : "pin")
            }
            .disabled(model.selected == nil)
            .buttonStyle(PanelButtonStyle())
            .help(L("Keep the selected path out of the cap and Clear All"))

            Button(L("Clear All")) {
                model.clearAll()
            }
            .disabled(!model.hasUnpinned)
            .buttonStyle(PanelButtonStyle())
            .help(L("Removes every saved path except pinned ones"))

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

    private func handleClick(_ entry: HistoryEntry) {
        let now = Date()
        if lastClickID == entry.id,
           now.timeIntervalSince(lastClickAt) < 0.4 {
            lastClickID = nil
            lastClickAt = .distantPast
            model.select(entry)
            model.commit()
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
