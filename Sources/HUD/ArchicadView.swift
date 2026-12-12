import SwiftUI

/// Archicad face: one 56 pt row slot per instance (52 pt row, 4 pt gap).
struct ArchicadView: View {
    @ObservedObject var model: HUDModel

    var body: some View {
        Group {
            if model.instances.isEmpty {
                VStack(spacing: 6) {
                    Text("No running Archicad instance")
                        .font(.system(size: 13, weight: .medium))
                    Text("Start Archicad and press R to reload.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(model.instances.enumerated()), id: \.element.id) { index, instance in
                        InstanceRow(instance: instance,
                                    index: index,
                                    selected: index == model.selection)
                            .frame(height: 56)
                            .contentShape(Rectangle())
                            .onHover { inside in
                                if inside { select(index) }
                            }
                            .onTapGesture {
                                select(index)
                                commit()
                            }
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 7)
        .padding(.bottom, 8)
    }

    private func select(_ index: Int) {
        model.select(index)
    }

    private func commit() {
        model.commitSelection()
    }
}

private struct InstanceRow: View {
    let instance: ACInstance
    let index: Int
    let selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text("\(index + 1)")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(selected ? Color.white : Color.secondary)
                .frame(width: 22, height: 22)
                .background(
                    Circle().fill(selected ? Color.accentColor : Color.primary.opacity(0.07))
                )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if instance.isActive {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6, height: 6)
                    }
                    Text(instance.project)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text(instance.detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            Text(instance.memoryLabel)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(minWidth: 78, alignment: .trailing)

            if instance.isHidden {
                Image(systemName: "eye.slash")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 52)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.22) : Color.clear)
        )
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2)
                .fill(selected ? Color.accentColor : Color.clear)
                .frame(width: 3, height: 28)
                .padding(.leading, 3)
        }
    }
}
