import AppKit
import Foundation

/// Manages the tag library: create, rename, recolor and delete tags.
///
/// Presented from Settings → Data and from the drawer's tag editor. Changes go
/// through `TagStore` immediately; deleting a tag asks for confirmation because
/// it also removes the tag from every item.
final class TagManagerWindowController: NSObject, NSWindowDelegate {
    /// Keeps the controller and its window alive while the manager is visible.
    private static var active: TagManagerWindowController?

    static func present(tagStore: TagStore) {
        if let active, active.tagStore === tagStore {
            NSApp.activate()
            active.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = TagManagerWindowController(tagStore: tagStore)
        active = controller
        controller.present()
    }

    let tagStore: TagStore

    private var window: NSWindow?
    private var rowsStack = NSStackView()
    private var statusLabel = NSTextField(labelWithString: "")
    private var newNameField = NSTextField()
    private var newColorWell = NSColorWell()
    private var rowCountLabel = NSTextField(labelWithString: "")

    init(tagStore: TagStore) {
        self.tagStore = tagStore
        super.init()
    }

    func present() {
        if let window {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 420),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.tr(L10nKey.manageTagsTitle)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = NSSize(width: 380, height: 300)
        window.contentView = makeContent()
        window.center()
        self.window = window
        reloadRows()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        Self.active = nil
        window = nil
    }

    // MARK: - Content

    private func makeContent() -> NSView {
        let container = NSView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)

        let heading = NSTextField(labelWithString: L10n.tr(L10nKey.manageTagsTitle))
        heading.font = .systemFont(ofSize: 18, weight: .semibold)
        stack.addArrangedSubview(heading)

        let subtitle = NSTextField(labelWithString: L10n.tr(L10nKey.manageTagsSubtitle))
        subtitle.textColor = .secondaryLabelColor
        subtitle.font = .systemFont(ofSize: 12)
        stack.addArrangedSubview(subtitle)

        rowCountLabel.font = .systemFont(ofSize: 11)
        rowCountLabel.textColor = .secondaryLabelColor
        stack.addArrangedSubview(rowCountLabel)

        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 6
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = rowsStack
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor).isActive = true
        stack.addArrangedSubview(scrollView)
        scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true

        stack.addArrangedSubview(makeSectionTitle(L10n.tr(L10nKey.addTagSection)))
        newNameField.placeholderString = L10n.tr(L10nKey.tagNameLabel)
        newNameField.font = .systemFont(ofSize: 12)
        newNameField.target = self
        newNameField.action = #selector(addTag)
        newNameField.setAccessibilityLabel(L10n.tr(L10nKey.tagNameLabel))
        newNameField.translatesAutoresizingMaskIntoConstraints = false
        newNameField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        newColorWell.color = HexColor.nsColor(Tag.defaultColorHex)
        newColorWell.controlSize = .small
        newColorWell.translatesAutoresizingMaskIntoConstraints = false
        newColorWell.widthAnchor.constraint(equalToConstant: 30).isActive = true
        newColorWell.heightAnchor.constraint(equalToConstant: 22).isActive = true
        newColorWell.setAccessibilityLabel(L10n.tr(L10nKey.tagColor))
        let addRow = NSStackView(views: [newNameField, newColorWell, makeAddButton()])
        addRow.orientation = .horizontal
        addRow.spacing = 8
        addRow.alignment = .centerY
        stack.addArrangedSubview(addRow)

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .systemRed
        statusLabel.maximumNumberOfLines = 2
        statusLabel.isHidden = true
        stack.addArrangedSubview(statusLabel)

        let doneButton = NSButton(title: L10n.tr(L10nKey.doneButton), target: self, action: #selector(close))
        doneButton.bezelStyle = .rounded
        doneButton.keyEquivalent = "\r"
        stack.addArrangedSubview(doneButton)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -20)
        ])
        return container
    }

    private func makeSectionTitle(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11, weight: .bold)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func makeAddButton() -> NSButton {
        let button = NSButton(title: L10n.tr(L10nKey.addTagButton), target: self, action: #selector(addTag))
        button.bezelStyle = .rounded
        return button
    }

    // MARK: - Rows

    private func reloadRows() {
        for view in rowsStack.arrangedSubviews {
            rowsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let tags = tagStore.tags
        rowCountLabel.stringValue = L10n.format(L10nKey.tagCount, tags.count)
        if tags.isEmpty {
            let empty = NSTextField(labelWithString: L10n.tr(L10nKey.noTagsYet))
            empty.font = .systemFont(ofSize: 12)
            empty.textColor = .secondaryLabelColor
            rowsStack.addArrangedSubview(empty)
            return
        }
        for tag in tags {
            rowsStack.addArrangedSubview(makeRow(for: tag))
        }
    }

    private func makeRow(for tag: Tag) -> NSView {
        let colorWell = NSColorWell()
        colorWell.color = HexColor.nsColor(tag.colorHex)
        colorWell.controlSize = .small
        colorWell.translatesAutoresizingMaskIntoConstraints = false
        colorWell.widthAnchor.constraint(equalToConstant: 30).isActive = true
        colorWell.heightAnchor.constraint(equalToConstant: 22).isActive = true
        colorWell.setAccessibilityLabel(L10n.tr(L10nKey.tagColor))

        let nameField = NSTextField(string: tag.name)
        nameField.font = .systemFont(ofSize: 12)
        nameField.placeholderString = L10n.tr(L10nKey.tagNameLabel)
        nameField.setAccessibilityLabel(L10n.tr(L10nKey.tagNameLabel))
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true

        let deleteButton = NSButton()
        deleteButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: L10n.tr(L10nKey.deleteTag))
        deleteButton.imageScaling = .scaleProportionallyDown
        deleteButton.isBordered = false
        deleteButton.bezelStyle = .inline
        deleteButton.contentTintColor = .secondaryLabelColor
        deleteButton.toolTip = L10n.tr(L10nKey.deleteTag)
        deleteButton.setAccessibilityLabel(L10n.tr(L10nKey.deleteTag))

        let row = NSStackView(views: [colorWell, nameField, deleteButton])
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        nameField.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -80).isActive = true

        // Rename on commit; revert and explain when the store rejects the name.
        nameField.target = self
        nameField.action = #selector(renameCommitted(_:))
        nameField.cell?.sendsActionOnEndEditing = true
        nameField.identifier = NSUserInterfaceItemIdentifier(tag.id.uuidString)

        colorWell.target = self
        colorWell.action = #selector(colorChanged(_:))
        colorWell.identifier = NSUserInterfaceItemIdentifier(tag.id.uuidString)

        deleteButton.target = self
        deleteButton.action = #selector(deletePressed(_:))
        deleteButton.identifier = NSUserInterfaceItemIdentifier(tag.id.uuidString)

        return row
    }

    private func tagID(for control: NSControl) -> UUID? {
        guard let raw = control.identifier?.rawValue else { return nil }
        return UUID(uuidString: raw)
    }

    // MARK: - Actions

    @objc private func renameCommitted(_ field: NSTextField) {
        guard let id = tagID(for: field), let tag = tagStore.tag(withID: id) else { return }
        let proposed = field.stringValue
        if proposed == tag.name { return }
        if tagStore.renameTag(id: id, to: proposed) {
            showStatus(nil)
        } else {
            field.stringValue = tag.name
            showStatus(L10n.tr(L10nKey.tagNameRejected))
        }
    }

    @objc private func colorChanged(_ well: NSColorWell) {
        guard let id = tagID(for: well) else { return }
        let hex = HexColor.hexString(from: well.color)
        if tagStore.setTagColor(id: id, colorHex: hex) {
            showStatus(nil)
        }
    }

    @objc private func deletePressed(_ button: NSButton) {
        guard let id = tagID(for: button), let tag = tagStore.tag(withID: id) else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.tr(L10nKey.deleteTagTitle)
        alert.informativeText = L10n.format(L10nKey.deleteTagMessage, tag.name)
        alert.addButton(withTitle: L10n.tr(L10nKey.delete))
        alert.addButton(withTitle: L10n.tr(L10nKey.cancel))
        let confirm = { [weak self] in
            guard let self else { return }
            if self.tagStore.deleteTag(id: id) {
                self.showStatus(nil)
                self.reloadRows()
            }
        }
        if let window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { confirm() }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            confirm()
        }
    }

    @objc private func addTag() {
        let name = newNameField.stringValue
        guard let tag = tagStore.createTag(name: name, colorHex: HexColor.hexString(from: newColorWell.color)) else {
            showStatus(L10n.tr(L10nKey.tagNameRejected))
            return
        }
        _ = tag
        newNameField.stringValue = ""
        showStatus(nil)
        reloadRows()
    }

    @objc private func close() {
        window?.close()
    }

    private func showStatus(_ message: String?) {
        statusLabel.stringValue = message ?? ""
        statusLabel.isHidden = message == nil
    }
}