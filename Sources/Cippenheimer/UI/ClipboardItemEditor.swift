import AppKit

/// Modal plain-text editor for a clipboard history item.
enum ClipboardItemEditor {
    /// Returns the edited text, or `nil` when the user cancels or leaves it empty.
    static func presentTextEditor(for item: ClipboardItem) -> String? {
        let alert = NSAlert()
        alert.messageText = L10n.tr(L10nKey.editClipboardTextTitle)
        alert.informativeText = L10n.tr(L10nKey.editClipboardTextMessage)
        alert.addButton(withTitle: L10n.tr("Save"))
        alert.addButton(withTitle: L10n.tr(L10nKey.cancel))

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 180))
        scrollView.borderType = .bezelBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 180))
        textView.isRichText = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.string = item.text ?? item.urlString ?? item.previewText
        scrollView.documentView = textView
        alert.accessoryView = scrollView

        NSApp.activate()
        alert.window.initialFirstResponder = textView

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let text = textView.string
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
