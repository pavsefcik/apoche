import AppKit
import SwiftUI

/// Apps face: every open window, Archicad's instances pinned on top. The
/// header and the mode bar live in `HUDView`/`HUDFooter`; this view only owns
/// the face body.
struct AppsView: View {
    @ObservedObject var model: AppsPanelModel
    let focusGeneration: Int
    let blurGeneration: Int
    let bodyHeight: CGFloat

    @FocusState private var searchFocused: Bool
    @State private var focusTask: DispatchWorkItem?
    @State private var hoveredID: String?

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
        HStack(spacing: 12) {
            SearchField(
                placeholder: L("Press space to filter apps and windows"),
                text: $model.query,
                focus: $searchFocused,
                onSubmit: { model.commit() }
            )

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
    }

    @ViewBuilder
    private var content: some View {
        if model.rows.isEmpty {
            emptyState
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, window in
                            row(for: window, index: index)
                                .id(window.id)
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

    private func row(for window: AppWindow, index: Int) -> some View {
        let selected = window.id == model.selectedID

        return HStack(spacing: 10) {
            RowBadge(index: index,
                     selected: selected,
                     symbol: window.isArchicad ? "square.stack.3d.up.fill" : "macwindow",
                     hovered: hoveredID == window.id)

            // The app icon sits between the number and the description: on a
            // face that mixes every app, the icon is the fastest reading.
            if let icon = window.icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
            } else {
                Color.clear.frame(width: 20, height: 20)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if window.isActive {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6, height: 6)
                    }
                    Text(window.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text(window.detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            Text(window.memoryLabel)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(minWidth: 78, alignment: .trailing)

            if window.isHidden {
                Image(systemName: "eye.slash")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 52)
        .modifier(ListRowHighlight(selected: selected, cornerRadius: 10))
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                hoveredID = window.id
                model.select(window)
            } else if hoveredID == window.id {
                hoveredID = nil
            }
        }
        .onTapGesture {
            model.select(window)
            model.commit()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: model.isFiltering ? "magnifyingglass" : "macwindow")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)

            Text(model.isFiltering ? L("No matches") : L("No windows open"))
                .font(.headline)

            if !model.isFiltering {
                Text(L("Open an app, or press R to reload the list."))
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
            Spacer(minLength: 0)

            Button {
                model.reload()
            } label: {
                HUDKeyHint(key: "R", label: L("Reload"))
            }
            .buttonStyle(.plain)
            .help(L("Re-read the open windows (R)"))
        }
        .padding(.horizontal, 14)
        .frame(maxHeight: .infinity)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.06))
                .frame(height: 1)
                .padding(.top, HUDModel.actionBarDividerInset)
        }
    }

    private func focusSearchField() {
        focusTask?.cancel()
        let task = DispatchWorkItem { searchFocused = true }
        focusTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: task)
    }

    private func blurSearchField() {
        focusTask?.cancel()
        focusTask = nil
        searchFocused = false
    }
}
