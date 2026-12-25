import AppKit
import Darwin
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
///
/// Panels and alerts are presented as sheets on the settings window whenever it
/// is visible. Free-floating modal panels of an accessory app can end up behind
/// other windows or on another Space when the app is not frontmost, which looked
/// like "the button does nothing".
extension StatusItemController {
    // MARK: - Export

    @objc func exportHistory() {
        guard !store.items.isEmpty else {
            presentAlert(
                title: L10n.tr(L10nKey.nothingToExportTitle),
                message: L10n.tr(L10nKey.nothingToExportMessage)
            )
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

        presentPanel(panel) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            let items = self.store.items(in: options.selectedPinboardID)
            let data = HistoryExporter.data(
                items: items,
                pinboards: self.store.pinboards,
                tagNames: self.tagNamesByItem(),
                format: options.format
            )
            do {
                // Exports contain clipboard content; the temporary file is
                // owner-only from creation and atomically renamed into place.
                try Self.writeOwnerOnly(data, to: url)
                self.presentAlert(
                    title: L10n.tr(L10nKey.exportDoneTitle),
                    message: L10n.format(L10nKey.exportDoneMessage, items.count, options.format.displayName)
                )
            } catch {
                self.presentAlert(
                    title: L10n.tr(L10nKey.settingsTitle),
                    message: error.localizedDescription,
                    style: .warning
                )
            }
        }
    }

    // MARK: - Backup

    @objc func backupHistory() {
        guard !store.items.isEmpty else {
            presentAlert(
                title: L10n.tr(L10nKey.nothingToExportTitle),
                message: L10n.tr(L10nKey.nothingToExportMessage)
            )
            return
        }

        let panel = NSSavePanel()
        panel.title = L10n.tr(L10nKey.backupHistory)
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [Self.backupContentType]
        panel.nameFieldStringValue = "Cippenheimer-Backup-\(Self.dateStamp()).cipbackup"
        let options = BackupOptionsView()
        panel.accessoryView = options

        // Re-presenting the same panel keeps the typed password after a
        // validation alert instead of discarding the whole input.
        func attempt() {
            presentPanel(panel) { [weak self] response in
                guard let self, response == .OK, let url = panel.url else { return }
                if options.encrypt {
                    guard options.password.count >= 8 else {
                        self.presentAlert(
                            title: L10n.tr(L10nKey.backupPasswordTooShort),
                            message: L10n.tr(L10nKey.backupPasswordHint),
                            style: .warning
                        ) { attempt() }
                        return
                    }
                    guard options.password == options.confirmation else {
                        self.presentAlert(
                            title: L10n.tr(L10nKey.backupPasswordMismatch),
                            message: L10n.tr(L10nKey.backupPasswordHint),
                            style: .warning
                        ) { attempt() }
                        return
                    }
                }
                let payload = self.makeBackupPayload()
                do {
                    let data = try HistoryBackupCodec.encode(
                        payload,
                        password: options.encrypt ? options.password : nil
                    )
                    // Backups contain the full history; keep them owner-only
                    // from creation even when the user chose an unencrypted file.
                    try Self.writeOwnerOnly(data, to: url)
                    self.presentAlert(
                        title: L10n.tr(L10nKey.backupSuccessTitle),
                        message: L10n.format(L10nKey.backupSuccessMessage, payload.items.count)
                    )
                } catch {
                    self.presentAlert(
                        title: L10n.tr(L10nKey.settingsTitle),
                        message: error.localizedDescription,
                        style: .warning
                    )
                }
            }
        }
        attempt()
    }

    /// Writes sensitive user-selected output without a window in which a newly
    /// created file is readable under the process umask. The payload first goes
    /// to a random owner-only temporary file in the destination directory and is
    /// then renamed over the destination atomically.
    static func writeOwnerOnly(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        // Keep the temporary component short even when the destination name is
        // already near the filesystem's per-component limit.
        let temporary = directory.appendingPathComponent(
            ".cip-\(UUID().uuidString).tmp"
        )
        let descriptor = temporary.path.withCString {
            open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        }
        guard descriptor >= 0 else { throw Self.posixError() }
        var shouldClose = true
        defer {
            if shouldClose { close(descriptor) }
            try? FileManager.default.removeItem(at: temporary)
        }
        // POSIX mode bits alone do not revoke rights granted by an inherited
        // macOS ACL. Remove the extended ACL before writing any payload bytes.
        try Self.clearExtendedACL(descriptor: descriptor)

        if !data.isEmpty {
            try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) throws in
                guard let baseAddress = buffer.baseAddress else { return }
                var written = 0
                while written < data.count {
                    let result = Darwin.write(
                        descriptor,
                        baseAddress.advanced(by: written),
                        data.count - written
                    )
                    if result < 0 {
                        if errno == EINTR { continue }
                        throw Self.posixError()
                    }
                    guard result > 0 else { throw CocoaError(.fileWriteUnknown) }
                    written += result
                }
            }
        }
        guard fchmod(descriptor, 0o600) == 0 else {
            throw Self.posixError()
        }
        close(descriptor)
        shouldClose = false
        guard rename(temporary.path, url.path) == 0 else {
            throw Self.posixError()
        }
    }

    private static func clearExtendedACL(descriptor: Int32) throws {
        guard let security = filesec_init() else { throw Self.posixError() }
        defer { filesec_free(security) }
        // Apple's chmod -N uses this sentinel filesec ACL property to remove
        // the extended ACL. The C macro is not imported as a Swift constant.
        let removeACL = UnsafeRawPointer(bitPattern: 1)
        guard filesec_set_property(security, FILESEC_ACL, removeACL) == 0 else {
            throw Self.posixError()
        }
        guard fchmodx_np(descriptor, security) == 0 else {
            let code = errno
            // Filesystems without extended-ACL support cannot inherit one.
            guard code == ENOTSUP || code == ENOENT else { throw Self.posixError() }
            return
        }
    }

    private static func posixError() -> NSError {
        let code = errno
        return NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(code),
            userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))]
        )
    }

    // MARK: - Restore

    @objc func restoreBackup() {
        let panel = NSOpenPanel()
        panel.title = L10n.tr(L10nKey.restoreBackup)
        panel.allowedContentTypes = [Self.backupContentType]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        presentPanel(panel) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            // Bound the file before reading it into memory (CWE-400).
            guard let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else {
                self.presentAlert(
                    title: L10n.tr(L10nKey.settingsTitle),
                    message: L10n.tr(L10nKey.backupTooLarge),
                    style: .warning
                )
                return
            }
            guard fileSize <= Self.maximumBackupBytes else {
                self.presentAlert(
                    title: L10n.tr(L10nKey.settingsTitle),
                    message: L10n.tr(L10nKey.backupTooLarge),
                    style: .warning
                )
                return
            }
            let data: Data
            do {
                data = try Data(contentsOf: url, options: .mappedIfSafe)
            } catch {
                self.presentAlert(
                    title: L10n.tr(L10nKey.settingsTitle),
                    message: error.localizedDescription,
                    style: .warning
                )
                return
            }
            self.decodeRestore(data: data, password: nil)
        }
    }

    /// Decodes the backup, asking for the password when needed.
    ///
    /// Recursion is bounded by the user: cancelling the prompt or a non-password
    /// error stops the flow.
    private func decodeRestore(data: Data, password: String?) {
        do {
            let payload = try HistoryBackupCodec.decode(data, password: password)
            guard !Self.importLimitsExceeded(payload) else {
                presentAlert(
                    title: L10n.tr(L10nKey.settingsTitle),
                    message: L10n.tr(L10nKey.backupTooManyEntries),
                    style: .warning
                )
                return
            }
            confirmRestore(payload)
        } catch let backupError as HistoryBackupError {
            switch backupError {
            case .passwordRequired:
                presentPasswordPrompt { [weak self] entered in
                    guard let entered else { return }
                    self?.decodeRestore(data: data, password: entered)
                }
            case .wrongPassword:
                presentAlert(
                    title: L10n.tr(L10nKey.settingsTitle),
                    message: L10n.tr(L10nKey.backupWrongPassword),
                    style: .warning
                ) { [weak self] in
                    self?.presentPasswordPrompt { entered in
                        guard let entered else { return }
                        self?.decodeRestore(data: data, password: entered)
                    }
                }
            default:
                presentAlert(
                    title: L10n.tr(L10nKey.settingsTitle),
                    message: backupErrorMessage(backupError),
                    style: .warning
                )
            }
        } catch {
            presentAlert(
                title: L10n.tr(L10nKey.settingsTitle),
                message: error.localizedDescription,
                style: .warning
            )
        }
    }

    private func confirmRestore(_ payload: HistoryBackupPayload) {
        presentConfirmation(
            title: L10n.tr(L10nKey.restoreBackupTitle),
            message: L10n.format(
                L10nKey.restoreBackupMessage,
                payload.items.count,
                payload.pinboards.count,
                payload.tags.count,
                payload.smartFilters.count
            ),
            confirmTitle: L10n.tr(L10nKey.restoreAction)
        ) { [weak self] in
            guard let self else { return }
            let report = self.store.mergeImportedItems(payload.items, pinboards: payload.pinboards)
            let addedTags = self.restoreTags(payload: payload, report: report)
            let addedFilters = self.restoreSmartFilters(payload.smartFilters)
            self.refreshStorageSummary()
            self.presentAlert(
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

    // MARK: - Presentation

    /// Presents a save/open panel as a sheet on the settings window.
    ///
    /// Sheets are attached to a visible window the user is looking at, so they
    /// cannot open behind another app or on a different Space. Without a
    /// settings window (menu bar action) the panel falls back to app-modal
    /// presentation with an explicit activation request.
    private func presentPanel(
        _ panel: NSSavePanel,
        completion: @escaping (NSApplication.ModalResponse) -> Void
    ) {
        if let window = settingsWindowInternal, window.isVisible, window.attachedSheet == nil {
            panel.beginSheetModal(for: window, completionHandler: completion)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        completion(panel.runModal())
    }

    private func presentAlert(
        title: String,
        message: String,
        style: NSAlert.Style = .informational,
        onDismiss: (() -> Void)? = nil
    ) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L10n.tr(L10nKey.okButton))
        present(alert, onFirstButton: onDismiss)
    }

    private func presentConfirmation(
        title: String,
        message: String,
        confirmTitle: String,
        onConfirm: @escaping () -> Void
    ) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: L10n.tr(L10nKey.cancel))
        presentSheetOrModal(alert) { response in
            if response == .alertFirstButtonReturn {
                onConfirm()
            }
        }
    }

    private func presentPasswordPrompt(completion: @escaping (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = L10n.tr(L10nKey.enterBackupPasswordTitle)
        alert.informativeText = L10n.tr(L10nKey.enterBackupPasswordMessage)
        alert.addButton(withTitle: L10n.tr(L10nKey.restoreAction))
        alert.addButton(withTitle: L10n.tr(L10nKey.cancel))
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = L10n.tr(L10nKey.backupPasswordHint)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        presentSheetOrModal(alert) { response in
            guard response == .alertFirstButtonReturn, !field.stringValue.isEmpty else {
                completion(nil)
                return
            }
            completion(field.stringValue)
        }
    }

    private func present(_ alert: NSAlert, onFirstButton action: (() -> Void)?) {
        presentSheetOrModal(alert) { response in
            if response == .alertFirstButtonReturn {
                action?()
            }
        }
    }

    private func presentSheetOrModal(
        _ alert: NSAlert,
        completion: @escaping (NSApplication.ModalResponse) -> Void
    ) {
        if let window = settingsWindowInternal, window.isVisible, window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: completion)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        completion(alert.runModal())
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

    // MARK: - Import limits

    /// Bounds for untrusted backup files (CWE-400). A shared `.cipbackup` is a
    /// plausible social-engineering vector, so size and counts are capped before
    /// anything is merged into the live history.
    static let maximumBackupBytes = 512 * 1024 * 1024
    static let maximumImportItems = 100_000
    static let maximumImportPinboards = 1_000
    static let maximumImportTags = 10_000
    static let maximumImportFilters = 1_000

    /// Pure limit check so the bounds can be unit tested without a panel.
    static func importLimitsExceeded(_ payload: HistoryBackupPayload) -> Bool {
        payload.items.count > maximumImportItems
            || payload.pinboards.count > maximumImportPinboards
            || payload.tags.count > maximumImportTags
            || payload.smartFilters.count > maximumImportFilters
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
