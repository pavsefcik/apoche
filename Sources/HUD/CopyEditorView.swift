import AppKit
import SwiftUI

extension Notification.Name {
    /// Posted by the HUD key monitor for Tab / ⇧Tab inside the copy editor.
    static let copyEditorCycleFocus = Notification.Name("apoche.copyEditor.cycleFocus")
}

/// Editor for a Copy History entry: the copied text and its description, in
/// the same shape as the bookmark editor. `⌘↩` saves, `esc` cancels, Tab cycles
/// between the copy and its description.
struct CopyEditorView: View {
    let initialText: String
    let initialDescription: String
    let pinned: Bool
    let onTogglePin: () -> Void
    /// Returns an error message, or nil when saved.
    let onSave: (String, String) -> String?
    let onCancel: () -> Void

    private enum Field { case text, description }
    @FocusState private var focusedField: Field?
    @State private var activeField: Field = .description
    @State private var text: String
    @State private var description: String
    @State private var errorMessage: String?

    init(
        initialText: String,
        initialDescription: String,
        pinned: Bool,
        onTogglePin: @escaping () -> Void,
        onSave: @escaping (String, String) -> String?,
        onCancel: @escaping () -> Void
    ) {
        self.initialText = initialText
        self.initialDescription = initialDescription
        self.pinned = pinned
        self.onTogglePin = onTogglePin
        self.onSave = onSave
        self.onCancel = onCancel
        _text = State(initialValue: initialText)
        _description = State(initialValue: initialDescription)
    }

    var body: some View {
        VStack(spacing: 0) {
            content
            Spacer(minLength: 0)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            AppDelegate.recordEvent("copy editor appeared")
            DispatchQueue.main.async { focusedField = .description }
        }
        .onReceive(NotificationCenter.default.publisher(for: .copyEditorCycleFocus)) { notification in
            let backward = (notification.object as? Bool) ?? false
            let order: [Field] = [.text, .description]
            let current = order.firstIndex(of: activeField) ?? 0
            let next = order[((current + (backward ? -1 : 1)) % 2 + 2) % 2]
            activeField = next
            focusedField = next
        }
        .onChange(of: focusedField) { _, field in
            if let field { activeField = field }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text(L("Edit Copy"))
                    .font(.system(size: 17, weight: .semibold))

                Spacer(minLength: 0)

                Button(action: onTogglePin) {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(pinned ? Color.accentColor : Color.secondary)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(pinned ? L("Pinned — click to unpin (\u{2318}P)") : L("Unpinned — click to pin (\u{2318}P)"))
            }

            labelled(L("Copy")) {
                TextEditor(text: $text)
                    .focused($focusedField, equals: .text)
                    .font(.system(size: 12))
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .frame(height: 150)
                    .background(editorBackground)
            }

            labelled(L("Description")) {
                TextEditor(text: $description)
                    .focused($focusedField, equals: .description)
                    .font(.system(size: 12))
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .frame(height: 40)
                    .background(editorBackground)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var editorBackground: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(Color.primary.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )
    }

    private func labelled<Content: View>(
        _ name: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name)
                .font(.caption)
                .foregroundStyle(.secondary)
            content()
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)

            Button(L("Cancel")) {
                onCancel()
            }
            .keyboardShortcut(.cancelAction)
            .buttonStyle(PanelButtonStyle())

            Button {
                save()
            } label: {
                KeyedActionLabel(key: "\u{2318}\u{21A9}", title: L("Save"))
            }
            .keyboardShortcut(.return, modifiers: .command)
            .buttonStyle(PanelButtonStyle())
            .help(L("Save the copy and description (\u{2318}\u{21A9})"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func save() {
        if let message = onSave(text, description) {
            errorMessage = message
        }
    }
}
