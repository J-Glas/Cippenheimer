import AppKit
import UniformTypeIdentifiers

/// Export, backup and restore flows for the settings window and the menu bar.
///
/// Export and backup are deliberately separate:
/// - **Export** writes human- or machine-readable files (text, Markdown, JSON,
///   CSV) for other apps and is allowed to lose binary payloads.
/// - **Backup** is a lossless snapshot (`.cipbackup`) of items, images,
///   pinboards, tags and smart filters that can be restored on any Mac.
///
/// Restoring merges into the live history: nothing is overwritten or deleted
/// and duplicates are skipped (the CopyQ import model).
extension StatusItemController {
    // MARK: - Export

    @objc func exportHistory() {
        guard !store.items.isEmpty else {
            showInfo(title: L10n.tr(L10nKey.nothingToExportTitle), message: L10n.tr(L10nKey.nothingToExportMessage))
            return
        }

        let panel = NSSavePanel()
        panel.title = L10n.tr(L10nKey.exportHistory)
        panel.canCreateDirectories = true
        let options = ExportOptionsView(pinboards: store.pinboards)
        panel.accessoryView = options

        let applyFormat: (HistoryExportFormat) -> Void = { [weak panel] format in
            panel?.allowedContentTypes = [Self.contentType(for: format)]
            panel?.nameFieldStringValue = "Cippenheimer-Export.\(format.fileExtension)"
        }
        options.onFormatChange = applyFormat
        applyFormat(options.format)

        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let items = store.items(in: options.selectedPinboardID)
        let data = HistoryExporter.data(
            items: items,
            pinboards: store.pinboards,
            tagNames: tagNamesByItem(),
            format: options.format
        )
        do {
            try data.write(to: url, options: .atomic)
            showInfo(
                title: L10n.tr(L10nKey.exportDoneTitle),
                message: L10n.format(L10nKey.exportDoneMessage, items.count, options.format.displayName)
            )
        } catch {
            showError(error)
        }
    }

    // MARK: - Backup

    @objc func backupHistory() {
        guard !store.items.isEmpty else {
            showInfo(title: L10n.tr(L10nKey.nothingToExportTitle), message: L10n.tr(L10nKey.nothingToExportMessage))
            return
        }

        let panel = NSSavePanel()
        panel.title = L10n.tr(L10nKey.backupHistory)
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [Self.backupContentType]
        panel.nameFieldStringValue = "Cippenheimer-Backup-\(Self.dateStamp()).cipbackup"
        let options = BackupOptionsView()
        panel.accessoryView = options

        var password: String?
        var destination: URL?
        NSApp.activate()
        while true {
            guard panel.runModal() == .OK, let selected = panel.url else { return }
            if options.encrypt {
                guard options.password.count >= 8 else {
                    showError(message: L10n.tr(L10nKey.backupPasswordTooShort))
                    continue
                }
                guard options.password == options.confirmation else {
                    showError(message: L10n.tr(L10nKey.backupPasswordMismatch))
                    continue
                }
                password = options.password
            } else {
                password = nil
            }
            destination = selected
            break
        }
        guard let destination else { return }

        let payload = makeBackupPayload()
        do {
            let data = try HistoryBackupCodec.encode(payload, password: password)
            try data.write(to: destination, options: .atomic)
            showInfo(
                title: L10n.tr(L10nKey.backupSuccessTitle),
                message: L10n.format(L10nKey.backupSuccessMessage, payload.items.count)
            )
        } catch {
            showError(error)
        }
    }

    // MARK: - Restore

    @objc func restoreBackup() {
        let panel = NSOpenPanel()
        panel.title = L10n.tr(L10nKey.restoreBackup)
        panel.allowedContentTypes = [Self.backupContentType]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            showError(error)
            return
        }

        var payload: HistoryBackupPayload?
        var password: String?
        while payload == nil {
            do {
                payload = try HistoryBackupCodec.decode(data, password: password)
            } catch let backupError as HistoryBackupError {
                switch backupError {
                case .passwordRequired:
                    guard let entered = promptForPassword() else { return }
                    password = entered
                case .wrongPassword:
                    showError(message: L10n.tr(L10nKey.backupWrongPassword))
                    guard let entered = promptForPassword() else { return }
                    password = entered
                default:
                    showError(message: backupErrorMessage(backupError))
                    return
                }
            } catch {
                showError(error)
                return
            }
        }
        guard let payload else { return }

        let confirm = NSAlert()
        confirm.alertStyle = .informational
        confirm.messageText = L10n.tr(L10nKey.restoreBackupTitle)
        confirm.informativeText = L10n.format(
            L10nKey.restoreBackupMessage,
            payload.items.count,
            payload.pinboards.count,
            payload.tags.count,
            payload.smartFilters.count
        )
        confirm.addButton(withTitle: L10n.tr(L10nKey.restoreAction))
        confirm.addButton(withTitle: L10n.tr(L10nKey.cancel))
        NSApp.activate()
        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        let report = store.mergeImportedItems(payload.items, pinboards: payload.pinboards)
        let addedTags = restoreTags(payload: payload, report: report)
        let addedFilters = restoreSmartFilters(payload.smartFilters)
        refreshStorageSummary()
        showInfo(
            title: L10n.tr(L10nKey.restoreDoneTitle),
            message: L10n.format(
                L10nKey.restoreDoneMessage,
                report.addedItems,
                report.skippedDuplicates,
                report.addedPinboards,
                addedTags,
                addedFilters
            )
        )
    }

    // MARK: - Payload helpers

    private func makeBackupPayload() -> HistoryBackupPayload {
        var assignments: [String: [String]] = [:]
        for item in store.items {
            let tagIDs = drawer.dataTagStore.tagIDs(for: item.id)
            if !tagIDs.isEmpty {
                assignments[item.id.uuidString] = tagIDs.map(\.uuidString).sorted()
            }
        }
        return HistoryBackupPayload(
            items: store.items,
            pinboards: store.pinboards,
            tags: drawer.dataTagStore.tags,
            tagAssignments: assignments,
            smartFilters: drawer.dataSmartFilterStore.filters
        )
    }

    /// Re-creates tags by name and re-attaches assignments to the merged items.
    private func restoreTags(payload: HistoryBackupPayload, report: ClipboardImportReport) -> Int {
        var tagIDMap: [UUID: UUID] = [:]
        var added = 0
        for tag in payload.tags {
            if let existing = drawer.dataTagStore.tags.first(where: {
                $0.name.caseInsensitiveCompare(tag.name) == .orderedSame
            }) {
                tagIDMap[tag.id] = existing.id
            } else if let created = drawer.dataTagStore.createTag(name: tag.name, colorHex: tag.colorHex) {
                tagIDMap[tag.id] = created.id
                added += 1
            }
        }
        for (itemKey, tagKeys) in payload.tagAssignments {
            guard let importedID = UUID(uuidString: itemKey),
                  let localID = report.itemIDMap[importedID] else { continue }
            for tagKey in tagKeys {
                guard let tagID = UUID(uuidString: tagKey),
                      let localTagID = tagIDMap[tagID] else { continue }
                drawer.dataTagStore.assign(localTagID, to: localID)
            }
        }
        return added
    }

    /// Saves imported smart filters unless a filter with that name exists.
    private func restoreSmartFilters(_ filters: [SmartFilter]) -> Int {
        var added = 0
        for filter in filters {
            let exists = drawer.dataSmartFilterStore.filters.contains {
                $0.name.caseInsensitiveCompare(filter.name) == .orderedSame
            }
            guard !exists else { continue }
            if drawer.dataSmartFilterStore.save(name: filter.name, query: filter.query) != nil {
                added += 1
            }
        }
        return added
    }

    private func tagNamesByItem() -> [UUID: [String]] {
        var result: [UUID: [String]] = [:]
        for item in store.items {
            let names = drawer.dataTagStore.tags(for: item.id).map(\.name)
            if !names.isEmpty {
                result[item.id] = names
            }
        }
        return result
    }

    // MARK: - Prompts and alerts

    private func promptForPassword() -> String? {
        let alert = NSAlert()
        alert.messageText = L10n.tr(L10nKey.enterBackupPasswordTitle)
        alert.informativeText = L10n.tr(L10nKey.enterBackupPasswordMessage)
        alert.addButton(withTitle: L10n.tr(L10nKey.restoreAction))
        alert.addButton(withTitle: L10n.tr(L10nKey.cancel))
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = L10n.tr(L10nKey.backupPasswordHint)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue
        return value.isEmpty ? nil : value
    }

    private func showInfo(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L10n.tr(L10nKey.okButton))
        NSApp.activate()
        alert.runModal()
    }

    private func showError(_ error: Error) {
        if let backupError = error as? HistoryBackupError {
            showError(message: backupErrorMessage(backupError))
        } else {
            showError(message: error.localizedDescription)
        }
    }

    private func showError(message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.tr(L10nKey.settingsTitle)
        alert.informativeText = message
        alert.addButton(withTitle: L10n.tr(L10nKey.okButton))
        NSApp.activate()
        alert.runModal()
    }

    private func backupErrorMessage(_ error: HistoryBackupError) -> String {
        switch error {
        case .notABackup:
            return L10n.tr(L10nKey.backupNotABackup)
        case .unsupportedVersion:
            return L10n.tr(L10nKey.backupUnsupportedVersion)
        case .passwordRequired:
            return L10n.tr(L10nKey.enterBackupPasswordMessage)
        case .wrongPassword:
            return L10n.tr(L10nKey.backupWrongPassword)
        case .keyDerivationFailed:
            return error.localizedDescription
        }
    }

    // MARK: - File types

    static func contentType(for format: HistoryExportFormat) -> UTType {
        switch format {
        case .plainText: return .plainText
        case .markdown: return UTType(filenameExtension: "md") ?? .plainText
        case .json: return .json
        case .csv: return .commaSeparatedText
        }
    }

    static var backupContentType: UTType {
        UTType(filenameExtension: "cipbackup") ?? .data
    }

    private static func dateStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }
}

// MARK: - Export options

/// Format and scope pickers shown as the save panel's accessory view.
private final class ExportOptionsView: NSView {
    let formatPopup = NSPopUpButton()
    let scopePopup = NSPopUpButton()
    var onFormatChange: ((HistoryExportFormat) -> Void)?

    private let pinboardIDs: [UUID?]

    init(pinboards: [Pinboard]) {
        pinboardIDs = [nil] + pinboards.map { $0.id }
        super.init(frame: NSRect(x: 0, y: 0, width: 360, height: 84))

        formatPopup.addItems(withTitles: HistoryExportFormat.allCases.map(\.displayName))
        formatPopup.target = self
        formatPopup.action = #selector(formatChanged)

        scopePopup.addItem(withTitle: L10n.tr(L10nKey.allHistoryScope))
        scopePopup.addItems(withTitles: pinboards.map(\.name))

        let stack = NSStackView(views: [
            labelRow(L10n.tr(L10nKey.exportFormatLabel), formatPopup),
            labelRow(L10n.tr(L10nKey.exportScopeLabel), scopePopup)
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var format: HistoryExportFormat {
        let index = formatPopup.indexOfSelectedItem
        return HistoryExportFormat.allCases.indices.contains(index)
            ? HistoryExportFormat.allCases[index]
            : .plainText
    }

    var selectedPinboardID: UUID? {
        let index = scopePopup.indexOfSelectedItem
        return pinboardIDs.indices.contains(index) ? pinboardIDs[index] : nil
    }

    @objc private func formatChanged() {
        onFormatChange?(format)
    }

    private func labelRow(_ title: String, _ control: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 52).isActive = true
        control.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        let row = NSStackView(views: [label, control])
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        return row
    }
}

// MARK: - Backup options

/// Password controls shown as the save panel's accessory view.
private final class BackupOptionsView: NSView {
    let encryptCheckbox = NSButton(
        checkboxWithTitle: L10n.tr(L10nKey.encryptBackup),
        target: nil,
        action: nil
    )
    let passwordField = NSSecureTextField()
    let confirmField = NSSecureTextField()

    private let secureRow: NSStackView
    private let warningLabel: NSTextField

    init() {
        let hint = NSTextField(wrappingLabelWithString: L10n.tr(L10nKey.backupPasswordHint))
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.maximumNumberOfLines = 2

        warningLabel = NSTextField(wrappingLabelWithString: L10n.tr(L10nKey.backupUnencryptedNote))
        warningLabel.font = .systemFont(ofSize: 11)
        warningLabel.textColor = .systemOrange
        warningLabel.maximumNumberOfLines = 2
        warningLabel.isHidden = true

        passwordField.placeholderString = L10n.tr(L10nKey.passwordLabel)
        confirmField.placeholderString = L10n.tr(L10nKey.confirmPasswordLabel)
        passwordField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        confirmField.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true

        secureRow = NSStackView(views: [
            Self.labeledRow(L10n.tr(L10nKey.passwordLabel), passwordField),
            Self.labeledRow(L10n.tr(L10nKey.confirmPasswordLabel), confirmField)
        ])
        secureRow.orientation = .vertical
        secureRow.alignment = .leading
        secureRow.spacing = 6

        super.init(frame: NSRect(x: 0, y: 0, width: 380, height: 124))

        encryptCheckbox.state = .on
        encryptCheckbox.target = self
        encryptCheckbox.action = #selector(toggleEncryption)

        let stack = NSStackView(views: [encryptCheckbox, secureRow, hint, warningLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor)
        ])
        updateFieldState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var encrypt: Bool {
        encryptCheckbox.state == .on
    }

    var password: String {
        passwordField.stringValue
    }

    var confirmation: String {
        confirmField.stringValue
    }

    @objc private func toggleEncryption() {
        updateFieldState()
    }

    private func updateFieldState() {
        let enabled = encrypt
        passwordField.isEnabled = enabled
        confirmField.isEnabled = enabled
        warningLabel.isHidden = enabled
        if !enabled {
            passwordField.stringValue = ""
            confirmField.stringValue = ""
        }
    }

    private static func labeledRow(_ title: String, _ field: NSSecureTextField) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 64).isActive = true
        let row = NSStackView(views: [label, field])
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        return row
    }
}