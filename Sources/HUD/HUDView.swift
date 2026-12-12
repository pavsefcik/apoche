import AppKit
import SwiftUI

/// Root of the HUD: header, hairline, per-mode content, footer – all in one
/// `hudWindow` surface with a 16 pt continuous corner radius and a white
/// hairline border.
struct HUDView: View {
    @ObservedObject var model: HUDModel
    let onShowMenu: () -> Void
    let onSaveBookmark: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: 43)
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)
            content
                .frame(height: model.contentHeight)
            HUDFooter(model: model, onSaveBookmark: onSaveBookmark)
                .frame(height: 66)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(VisualEffect(material: .hudWindow, blending: .behindWindow))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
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
            Text(metaText)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text("\u{2318}\u{2325}A")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.tertiary)
            Button(action: onShowMenu) {
                Image(systemName: "gearshape")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Apoché menu")
            .padding(.leading, 2)
        }
        .padding(.horizontal, 16)
    }

    private var metaText: String {
        guard model.mode == .archicad else { return "0 results" }
        return model.instances.count == 1 ? "1 instance" : "\(model.instances.count) instances"
    }

    @ViewBuilder
    private var content: some View {
        switch model.mode {
        case .archicad:
            ArchicadView(model: model)
        case .bookmarks, .paths, .copies:
            placeholder
        }
    }

    private var placeholder: some View {
        VStack(spacing: 6) {
            Text(model.mode.title)
                .font(.system(size: 13, weight: .medium))
            Text(model.mode.placeholderHint)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
