import AppKit
import SwiftUI

extension Notification.Name {
    /// Posted by the HUD key monitor for Tab / ⇧Tab inside the bookmark editor.
    static let bookmarkEditorCycleFocus = Notification.Name("apoche.editor.cycleFocus")
    /// Asks the AppKit path field to take focus.
    static let bookmarkEditorFocusPath = Notification.Name("apoche.editor.focusPath")
    /// The path field started editing.
    static let bookmarkEditorPathFocused = Notification.Name("apoche.editor.pathFocused")
}

struct BookmarkEditorView: View {
    @ObservedObject var store: BookmarkStore

    let existing: Bookmark?
    let initialPath: String
    let forcePinned: Bool
    let focusDescription: Bool
    let onSave: (Bookmark) -> Void
    let onCancel: () -> Void
    /// Jumps to the bookmark that already uses the typed path, instead of
    /// leaving the form stuck on “already exists”.
    let onReveal: (Bookmark) -> Void

    @State private var path: String
    @State private var title: String
    @State private var description: String
    @State private var errorMessage: String?
    @State private var duplicate: Bookmark?
    /// A fast double Return must not save the same bookmark twice.
    @State private var didSave = false
    @State private var pinned: Bool

    private enum Field { case path, title, description }
    @FocusState private var focusedField: Field?
    @State private var activeField: Field

    init(
        store: BookmarkStore,
        existing: Bookmark?,
        initialPath: String,
        forcePinned: Bool = false,
        focusDescription: Bool = false,
        onSave: @escaping (Bookmark) -> Void,
        onCancel: @escaping () -> Void,
        onReveal: @escaping (Bookmark) -> Void
    ) {
        self.store = store
        self.existing = existing
        self.initialPath = initialPath
        self.forcePinned = forcePinned
        self.focusDescription = focusDescription
        self.onSave = onSave
        self.onCancel = onCancel
        self.onReveal = onReveal

        let path = existing?.path ?? initialPath
        let title = existing?.title ?? (path.isEmpty ? "" : Bookmark.automaticTitle(for: path))

        _path = State(initialValue: path)
        _title = State(initialValue: title)
        _description = State(initialValue: existing?.description ?? "")
        _activeField = State(initialValue: focusDescription ? .description : .path)
        _pinned = State(initialValue: forcePinned ? true : (existing?.pinned ?? true))
    }

    var body: some View {
        VStack(spacing: 0) {
            content
            Spacer(minLength: 0)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            AppDelegate.recordEvent("editor appeared")
            if focusDescription {
                DispatchQueue.main.async { focusedField = .description }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .bookmarkEditorCycleFocus)) { notification in
            let backward = (notification.object as? Bool) ?? false
            let order: [Field] = [.path, .title, .description]
            let current = order.firstIndex(of: activeField) ?? 0
            let next = order[((current + (backward ? -1 : 1)) % 3 + 3) % 3]
            activeField = next
            if next == .path {
                focusedField = nil
                NotificationCenter.default.post(name: .bookmarkEditorFocusPath, object: nil)
            } else {
                focusedField = next
            }
        }
        .onChange(of: focusedField) { _, field in
            if let field { activeField = field }
        }
        .onReceive(NotificationCenter.default.publisher(for: .bookmarkEditorPathFocused)) { _ in
            activeField = .path
        }
        .onChange(of: path) { _, newValue in
            // Editing again clears the complaint from the last save attempt.
            errorMessage = nil
            duplicate = nil

            guard existing == nil else { return }
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                title = Bookmark.automaticTitle(for: newValue)
            }
        }
    }

    /// Left-aligned like the search and history windows: label above the field,
    /// fields flush with the 16 pt gutter, nothing centred or boxed off.
    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text(existing == nil ? L("Add Bookmark") : L("Edit Bookmark"))
                    .font(.system(size: 17, weight: .semibold))

                Spacer(minLength: 0)

                Button {
                    pinned.toggle()
                    if let existing {
                        store.setPinned(pinned, path: existing.path)
                    }
                } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(pinned ? Color.accentColor : Color.secondary)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(pinned ? L("Pinned — click to unpin (\u{2318}P)") : L("Unpinned — click to pin (\u{2318}P)"))
            }

            labelled(L("Folder, file, or URL")) {
                HStack(spacing: 8) {
                    PathTextField(
                        text: $path,
                        wantsInitialFocus: !focusDescription,
                        accessibilityLabel: L("Folder, file, or URL")
                    )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(
                                    errorMessage == nil ? Color.clear : Color.red,
                                    lineWidth: 1
                                )
                        )

                    // Pasting a path is fine, but finding the folder in the
                    // first place is what the Finder is for.
                    Button(L("Browse…")) {
                        browse()
                    }
                    .buttonStyle(PanelButtonStyle())
                }
            }

            labelled(L("Title")) {
                TextField(L("Title"), text: $title)
                    .textFieldStyle(.plain)
                    .labelsHidden()
                    .focused($focusedField, equals: .title)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                    )
            }

            labelled(L("Description")) {
                TextEditor(text: $description)
                    .focused($focusedField, equals: .description)
                    .font(.system(size: 12))
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .frame(height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                    )
            }

            status
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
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

    @ViewBuilder
    private var status: some View {
        if let duplicate {
            HStack(spacing: 8) {
                Text(errorMessage ?? L("A bookmark for this path already exists."))
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)

                Button(L("Go to Existing Bookmark")) {
                    onReveal(duplicate)
                }
                .buttonStyle(PanelButtonStyle())
            }
        } else if let errorMessage {
            Text(errorMessage)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        } else if !path.isEmpty {
            Text(preview)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The path in storable form, or nil while the input is not a bookmarkable
    /// path. The default button is disabled exactly when this is nil, so a
    /// hopeless Return does nothing instead of producing an error message.
    private var normalizedPath: String? {
        Bookmark.normalizedPath(path)
    }

    /// Where the bookmark points, in the user's words, before saving.
    private var preview: String {
        guard let normalized = Bookmark.normalizedPath(path) else {
            return L("Enter an absolute path, a file URL, an SMB URL, or an HTTP(S) URL.")
        }
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(
            atPath: normalized,
            isDirectory: &isDirectory
        )
        if normalized.lowercased().hasPrefix("http") {
            return String(format: L("Opens in your browser: %@"), normalized)
        }
        if Bookmark.isNetworkURL(normalized) {
            return String(format: L("Connects to the network share: %@"), normalized)
        }
        if !exists {
            return String(format: L("Not on disk right now: %@"), normalized)
        }
        return isDirectory.boolValue
            ? String(format: L("Opens the folder: %@"), normalized)
            : String(format: L("Reveals the file: %@"), normalized)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)

            Button(L("Cancel")) {
                onCancel()
            }
            .keyboardShortcut(.cancelAction)
            .buttonStyle(PanelButtonStyle())

            // ⌘↩ commits even from the multi-line description, where Return
            // must keep inserting newlines; the keycap is shown on the button.
            Button {
                save()
            } label: {
                KeyedActionLabel(
                    key: "\u{2318}\u{21A9}",
                    title: existing == nil ? L("Add Bookmark") : L("Save")
                )
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(normalizedPath == nil)
            .buttonStyle(PanelButtonStyle())
            .help(L("Save the bookmark (\u{2318}\u{21A9})"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func save() {
        guard !didSave else { return }
        guard let normalized = normalizedPath else {
            errorMessage = L("Enter an absolute path, a file URL, an SMB URL, or an HTTP(S) URL.")
            return
        }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = trimmedTitle.isEmpty
            ? Bookmark.automaticTitle(for: normalized)
            : trimmedTitle
        let trimmedDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)

        if existing?.path != normalized,
           let clash = store.bookmarks.first(where: { $0.path == normalized }) {
            duplicate = clash
            errorMessage = L("A bookmark for this path already exists.")
            return
        }

        let bookmark = Bookmark(
            path: normalized,
            title: finalTitle,
            description: trimmedDescription,
            // Editing the path or title must not wipe the use history the
            // relevance ranking relies on.
            lastOpenedAt: existing?.lastOpenedAt,
            openCount: existing?.openCount ?? 0,
            // A bookmark added by hand is pinned automatically: only auto-
            // captured copied paths stay unpinned and count against the cap.
            // An Add flow pins an existing unpinned auto-captured path too.
            pinned: pinned,
            date: existing?.date ?? Date()
        )

        do {
            if let existing {
                // Rewrite the bookmark the editor was opened for; never leave
                // the old path behind as a second entry.
                try store.replace(originalPath: existing.path, with: bookmark)
            } else {
                _ = try store.upsert(bookmark)
            }
            didSave = true
            onSave(bookmark)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Opens the standard file panel and writes the choice straight into the
    /// editor. App-modal is deliberate: the all-in-one panel is managed by
    /// hand, so a modal panel does not dismiss it.
    private func browse() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.resolvesAliases = true
        panel.prompt = L("Choose")
        panel.message = L("Choose a folder or file to bookmark.")

        if let normalized = Bookmark.normalizedPath(path), normalized.hasPrefix("/") {
            let url = URL(fileURLWithPath: normalized)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: normalized, isDirectory: &isDirectory) {
                panel.directoryURL = isDirectory.boolValue
                    ? url
                    : url.deletingLastPathComponent()
            }
        }

        AppActivation.activate()
        let response = panel.runModal()

        guard response == .OK, let url = panel.url else { return }

        let chosen = url.path(percentEncoded: false)
        let previousTitle = title
        let previousPath = path
        path = chosen
        errorMessage = nil
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || previousTitle == Bookmark.automaticTitle(for: previousPath) {
            title = Bookmark.automaticTitle(for: chosen)
        }

        AppDelegate.log("browse chose \(chosen)")
    }
}

/// A plain left-aligned field that keeps the *end* of a too-long path visible.
/// SwiftUI's TextField clips at the start when it is not being edited, which
/// hides the file name — the one part of the path the user needs to recognise.
private struct PathTextField: NSViewRepresentable {
    @Binding var text: String
    var wantsInitialFocus: Bool
    var accessibilityLabel: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> PathField {
        let field = PathField()
        field.delegate = context.coordinator
        field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        field.bezelStyle = .roundedBezel
        field.isBordered = true
        field.drawsBackground = true
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.setAccessibilityLabel(accessibilityLabel)
        field.placeholderString = L("Folder, file, or URL")
        field.stringValue = text
        field.wantsInitialFocus = wantsInitialFocus
        context.coordinator.field = field
        field.translatesAutoresizingMaskIntoConstraints = false
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: PathField, context: Context) {
        context.coordinator.text = $text
        field.setAccessibilityLabel(accessibilityLabel)
        if field.stringValue != text {
            field.stringValue = text
        }
        field.updateOverflowAlignment()
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        weak var field: PathField?
        private var focusObserver: NSObjectProtocol?

        init(text: Binding<String>) {
            self.text = text
            super.init()
            focusObserver = NotificationCenter.default.addObserver(
                forName: .bookmarkEditorFocusPath,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self, let field = self.field, let window = field.window else { return }
                window.makeFirstResponder(field)
                if let editor = field.currentEditor() {
                    let all = NSRange(location: 0, length: (field.stringValue as NSString).length)
                    editor.selectedRange = all
                }
            }
        }

        deinit {
            if let focusObserver {
                NotificationCenter.default.removeObserver(focusObserver)
            }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? PathField else { return }
            text.wrappedValue = field.stringValue
            field.updateOverflowAlignment()
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            (notification.object as? PathField)?.updateOverflowAlignment()
            NotificationCenter.default.post(name: .bookmarkEditorPathFocused, object: nil)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            (notification.object as? PathField)?.updateOverflowAlignment()
        }
    }
}

private final class PathField: NSTextField {
    var wantsInitialFocus = false
    private var tookInitialFocus = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard wantsInitialFocus, !tookInitialFocus, window != nil else { return }
        tookInitialFocus = true
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
            if let editor = self.currentEditor() {
                // Focused text fields select their contents, so typing replaces
                // the path Finder handed over instead of appending to it.
                let all = NSRange(location: 0, length: (self.stringValue as NSString).length)
                editor.selectedRange = all
                editor.scrollRangeToVisible(NSRange(location: all.length, length: 0))
            }
        }
    }

    override func layout() {
        super.layout()
        updateOverflowAlignment()
    }

    /// Left-aligned while the path fits; right-aligned only when it does not,
    /// so the beginning stays where the user expects and the end stays visible.
    func updateOverflowAlignment() {
        guard currentEditor() == nil else {
            alignment = .left
            return
        }
        let available = bounds.width - 10
        guard available > 0 else { return }
        let width = attributedStringValue.size().width
        alignment = width > available ? .right : .left
    }
}
