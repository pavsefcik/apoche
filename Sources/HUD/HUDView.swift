import AppKit
import SwiftUI

/// Root of the HUD: header, hairline, the active face, footer – all in one
/// `hudWindow` surface with a 16 pt continuous corner radius and a white
/// hairline border.
struct HUDView: View {
    @ObservedObject var model: HUDModel
    @ObservedObject private var apps: AppsPanelModel
    @ObservedObject private var bookmarks: BookmarksPanelModel
    @ObservedObject private var copies: CopiesPanelModel
    let onShowSettings: () -> Void
    let onCloseHUD: () -> Void

    @State private var isDraggingWindow = false
    @State private var dragMouseStart = NSPoint.zero
    @State private var dragWindowStart = NSPoint.zero

    init(model: HUDModel,
         onShowSettings: @escaping () -> Void,
         onCloseHUD: @escaping () -> Void) {
        self.model = model
        _apps = ObservedObject(wrappedValue: model.apps)
        _bookmarks = ObservedObject(wrappedValue: model.bookmarks)
        _copies = ObservedObject(wrappedValue: model.copies)
        self.onShowSettings = onShowSettings
        self.onCloseHUD = onCloseHUD
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: 43)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 3, coordinateSpace: .global)
                        .onChanged { _ in moveWindowWithMouse() }
                        .onEnded { _ in isDraggingWindow = false }
                )
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)
            content
                .frame(height: model.contentHeight)
            HUDFooter(
                model: model,
                onFinderAction: { FinderActuator.perform($0) }
            )
            .frame(height: HUDFooter.height)
        }
        .frame(width: HUDModel.width, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(VisualEffect(material: .hudWindow, blending: .behindWindow))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        .overlay(alignment: .bottomLeading) {
            if model.isPickingNewFile {
                // Sits just above the footer's `N New File` hint, centred on it.
                NewFilePicker(selection: model.newFileSelection) { type in
                    model.pickNewFile(type)
                }
                .padding(.leading, 306)
                .padding(.bottom, HUDFooter.height + 6)
                .transition(.opacity)
            }
        }
    }

    /// Grab the HUD by its header and drag it anywhere; closing resets it to
    /// the position it opened at. Background drags are also allowed by the
    /// panel itself (`isMovableByWindowBackground`).
    private func moveWindowWithMouse() {
        guard let panel = NSApp.windows.compactMap({ $0 as? HUDPanel }).first else { return }
        let mouse = NSEvent.mouseLocation
        if !isDraggingWindow {
            isDraggingWindow = true
            dragMouseStart = mouse
            dragWindowStart = panel.frame.origin
            return
        }
        panel.setFrameOrigin(
            NSPoint(
                x: dragWindowStart.x + mouse.x - dragMouseStart.x,
                y: dragWindowStart.y + mouse.y - dragMouseStart.y
            )
        )
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("Apoché")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            Text(headerMeta)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(Settings.shared.launcher.display)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.tertiary)
            Button(action: onShowSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Settings")
            .padding(.leading, 2)
        }
        .padding(.horizontal, 16)
    }

    /// Counts the nested face models so the header follows filtering live.
    private var headerMeta: String {
        switch model.mode {
        case .apps:
            return apps.rows.count == 1 ? "1 window" : "\(apps.rows.count) windows"
        case .bookmarks:
            return bookmarks.results.count == 1 ? "1 result" : "\(bookmarks.results.count) results"
        case .copies:
            return copies.entries.count == 1 ? "1 result" : "\(copies.entries.count) results"
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.mode == .copies, let request = model.copies.editor {
            CopyEditorView(
                initialText: request.initialText,
                initialDescription: request.initialDescription,
                pinned: model.copies.editorPinned,
                onTogglePin: { model.copies.togglePinForEditor() },
                onSave: { text, description in
                    model.copies.saveEditor(text: text, description: description)
                },
                onCancel: {
                    model.copies.dismissEditor()
                    model.requestFocus()
                }
            )
            .id(request.id)
        } else if let request = model.bookmarks.editor, model.isEditorOpen {
            BookmarkEditorView(
                store: model.bookmarks.store,
                existing: request.bookmark,
                initialPath: request.initialPath,
                forcePinned: request.forcePinned,
                focusDescription: request.focusDescription,
                onSave: { bookmark in
                    model.bookmarks.dismissEditor()
                    if request.closeAfterSave {
                        onCloseHUD()
                    } else {
                        model.focusBookmark(bookmark)
                    }
                },
                onCancel: {
                    model.bookmarks.dismissEditor()
                    model.requestFocus()
                },
                onReveal: { bookmark in
                    model.bookmarks.dismissEditor()
                    model.focusBookmark(bookmark)
                }
            )
            .id(request.id)
        } else {
            switch model.mode {
            case .apps:
                AppsView(model: model.apps, focusGeneration: model.focusGeneration, bodyHeight: model.contentHeight)
            case .bookmarks:
                BookmarksView(model: model.bookmarks, focusGeneration: model.focusGeneration, bodyHeight: model.contentHeight)
            case .copies:
                CopiesView(model: model.copies, focusGeneration: model.focusGeneration, bodyHeight: model.contentHeight)
            }
        }
    }
}

/// The four New File formats, floating above the footer's `N` hint. Clicking a
/// row or pressing its letter creates the file; `esc` dismisses it.
private struct NewFilePicker: View {
    let selection: Int
    let onPick: (NewFileType) -> Void

    var body: some View {
        VStack(spacing: 2) {
            ForEach(Array(NewFileType.allCases.enumerated()), id: \.element) { index, type in
                Button {
                    onPick(type)
                } label: {
                    HStack(spacing: 8) {
                        Text(type.keyLetter.uppercased())
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .frame(width: 14, height: 14)
                            .background(
                                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                    .fill(Color.primary.opacity(0.10))
                            )

                        Text(type.menuTitle)
                            .font(.system(size: 12))

                        Spacer(minLength: 10)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(ListRowHighlight(selected: index == selection, cornerRadius: 6))
            }
        }
        .padding(5)
        .frame(width: 210)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
    }
}

/// The HUD's translucent backing. `.hudWindow` plus behind-window blending is
/// what makes it read as a HUD rather than a plain panel.
struct VisualEffect: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blending: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blending
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
    }
}
