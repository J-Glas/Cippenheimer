import AppKit
import Foundation
import UniformTypeIdentifiers

/// Owns the menu bar icon, its quick actions and the settings window.
final class StatusItemController: NSObject {
    /// Called when the user asks to open the clipboard drawer from the menu bar.
    /// The app delegate uses this hook to remember the frontmost application first.
    var onOpenDrawer: (() -> Void)?
    var retentionManager: RetentionManager?

    /// Shared with the export and backup actions in the settings window.
    let store: ClipboardStore
    let drawer: DrawerController
    private let hotkeyManager: HotkeyManager
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private weak var pauseMenuItem: NSMenuItem?
    private weak var sensitiveMenuItem: NSMenuItem?
    private weak var pauseCheckbox: NSButton?
    private weak var sensitiveCheckbox: NSButton?
    private weak var storageSummaryLabel: NSTextField?
    private weak var exclusionsField: NSTextField?

    init(store: ClipboardStore, drawer: DrawerController, hotkeyManager: HotkeyManager) {
        self.store = store
        self.drawer = drawer
        self.hotkeyManager = hotkeyManager
        super.init()
    }

    /// Installs the status item. Repeated calls are ignored.
    func install() {
        guard statusItem == nil else { return }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            if let image = NSImage(
                systemSymbolName: "doc.on.clipboard",
                accessibilityDescription: "Cippenheimer"
            ) {
                image.isTemplate = true
                button.image = image
            } else {
                button.title = "PC"
            }
            button.toolTip = L10n.tr(L10nKey.statusItemToolTip)
        }

        let menu = NSMenu()
        menu.delegate = self

        addItem(to: menu, title: L10n.tr(L10nKey.openCippenheimer), action: #selector(openDrawer))
        menu.addItem(.separator())

        pauseMenuItem = addItem(to: menu, title: L10n.tr(L10nKey.pauseCapture), action: #selector(togglePause))

        let privacyItem = addItem(
            to: menu,
            title: L10n.tr(L10nKey.ignorePasswordsAndSecrets),
            action: #selector(toggleSensitiveFromMenu(_:))
        )
        sensitiveMenuItem = privacyItem

        addItem(to: menu, title: L10n.tr(L10nKey.clearHistory), action: #selector(clearHistoryFromMenu))
        addItem(to: menu, title: L10n.tr(L10nKey.revealDataFolder), action: #selector(revealStorage))

        menu.addItem(.separator())
        addItem(to: menu, title: L10n.tr(L10nKey.exportHistory), action: #selector(exportHistory))
        addItem(to: menu, title: L10n.tr(L10nKey.backupHistory), action: #selector(backupHistory))
        addItem(to: menu, title: L10n.tr(L10nKey.restoreBackup), action: #selector(restoreBackup))

        menu.addItem(.separator())
        addItem(to: menu, title: L10n.tr(L10nKey.settings), action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(.separator())
        addItem(to: menu, title: L10n.tr(L10nKey.quitCippenheimer), action: #selector(quit), keyEquivalent: "q")

        item.menu = menu
        statusItem = item
        syncMenuState()
    }

    /// Removes the status item and closes the settings window.
    func remove() {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil

        settingsWindow?.delegate = nil
        settingsWindow?.close()
        settingsWindow = nil
        pauseCheckbox = nil
        sensitiveCheckbox = nil
        storageSummaryLabel = nil
    }

    // MARK: - Menu actions

    @objc private func openDrawer() {
        if let onOpenDrawer {
            onOpenDrawer()
        } else {
            drawer.show()
        }
    }

    @objc private func togglePause() {
        store.isPaused.toggle()
        syncMenuState()
    }

    @objc private func toggleSensitiveFromMenu(_ sender: NSMenuItem) {
        store.ignoreSensitiveContent.toggle()
        syncMenuState()
        refreshStorageSummary()
    }

    @objc private func clearHistoryFromMenu() {
        confirmClearHistory()
    }

    @objc private func revealStorage() {
        try? AppPaths.ensureDirectory(store.storageDirectory)
        NSWorkspace.shared.activateFileViewerSelecting([store.storageDirectory])
    }

    /// Opens the settings window, or brings the existing one to the front.
    ///
    /// Exposed so other components (for example the app delegate's
    /// `Cippenheimer.openSettings` observer) can reuse the same presentation logic.
    func showSettings() {
        openSettings()
    }

    /// The live settings window, if one has been opened.
    ///
    /// Exposed for tests so they can inspect the actual window instance instead
    /// of searching `NSApp.windows` for a title match.
    var settingsWindowForTesting: NSWindow? {
        settingsWindow
    }

    /// Live settings window, shared with the export/backup sheet presentation.
    var settingsWindowInternal: NSWindow? {
        settingsWindow
    }

    @objc func openSettings() {
        if let settingsWindow {
            presentSettingsWindow(settingsWindow)
            refreshStorageSummary()
            return
        }

        let window = SettingsWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.tr(L10nKey.settingsTitle)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.isMovableByWindowBackground = true
        // The content is scrollable, so the window can shrink well below its
        // default size without clipping the individual settings sections.
        // `contentMinSize` is used instead of `minSize` so the 420x360 limit
        // applies to the content area rather than to the frame (which also
        // includes the title bar).
        window.contentMinSize = NSSize(width: 420, height: 360)
        window.contentView = makeSettingsView()
        // Keep the designed default explicit. The extra settings sections scroll;
        // they must not change the window's opening size. AppKit still clamps the
        // window when the display is shorter than the default.
        window.setContentSize(NSSize(width: 580, height: 720))
        window.center()
        applyFloatingConfiguration(to: window)

        settingsWindow = window
        presentSettingsWindow(window)
    }

    /// Activates the accessory app and makes `window` the key window.
    ///
    /// Accessory (menu bar) apps are not activated by a plain
    /// `NSApp.activate()` call when another application is frontmost. Both
    /// AppKit and `NSRunningApplication` are asked to activate the process,
    /// and the key-window request is repeated afterwards because AppKit
    /// processes activation asynchronously.
    private func presentSettingsWindow(_ window: NSWindow) {
        applyFloatingConfiguration(to: window)
        activateApplication()

        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        window.makeKey()

        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, window.isVisible else { return }
            self.activateApplication()
            // Re-assert the floating level in case another component changed
            // it while the window was hidden or the app was inactive.
            self.applyFloatingConfiguration(to: window)
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            window.makeKey()
        }
    }

    /// Brings the accessory process to the front without prompting for any
    /// privacy permissions.
    private func activateApplication() {
        // `NSApp.activate(ignoringOtherApps:)` is deprecated on macOS 14, but
        // it is still the only request that activates an accessory app
        // immediately after launch. The newer `activate()` intentionally never
        // steals focus from the frontmost application.
        NSApp.activate(ignoringOtherApps: true)
        _ = NSRunningApplication.current.activate(options: [.activateAllWindows])
    }

    /// Keeps the settings window floating above normal windows and visible
    /// when the app loses focus.
    private func applyFloatingConfiguration(to window: NSWindow) {
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    }

    @objc private func togglePauseFromSettings(_ sender: NSButton) {
        store.isPaused = sender.state == .on
        syncMenuState()
    }

    @objc private func toggleSensitiveFromSettings(_ sender: NSButton) {
        store.ignoreSensitiveContent = sender.state == .on
        syncMenuState()
        refreshStorageSummary()
    }

    @objc private func clearHistoryFromSettings() {
        confirmClearHistory()
    }

    @objc private func openAccessibilitySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    // MARK: - Settings window

    /// Tabs of the settings window. The selection is remembered across launches.
    private enum SettingsTab: Int, CaseIterable {
        case capture, data, appearance, system

        var title: String {
            switch self {
            case .capture: return L10n.tr(L10nKey.captureSection)
            case .data: return L10n.tr(L10nKey.dataSection)
            case .appearance: return L10n.tr(L10nKey.appearanceSection)
            case .system: return L10n.tr(L10nKey.systemSection)
            }
        }

        static var restored: SettingsTab {
            let raw = UserDefaults.standard.integer(forKey: "Cippenheimer.settingsTab")
            return SettingsTab(rawValue: raw) ?? .capture
        }
    }

    private var settingsSegmentedControl: NSSegmentedControl?
    private var settingsTabStacks: [NSStackView] = []

    private func makeSettingsView() -> NSView {
        let container = NSView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)

        let heading = NSTextField(labelWithString: L10n.tr(L10nKey.settingsTitle))
        heading.font = .systemFont(ofSize: 18, weight: .semibold)
        stack.addArrangedSubview(heading)

        let subtitle = NSTextField(labelWithString: L10n.tr(L10nKey.settingsSubtitle))
        subtitle.textColor = .secondaryLabelColor
        stack.addArrangedSubview(subtitle)

        // A tab bar keeps the long settings list scannable. The stacks are all
        // built once and toggled with `isHidden`, so the window stays a single
        // scroll view and the existing resize behaviour is preserved.
        let segmented = NSSegmentedControl(
            labels: SettingsTab.allCases.map(\.title),
            trackingMode: .selectOne,
            target: self,
            action: #selector(switchSettingsTab(_:))
        )
        segmented.segmentDistribution = .fillEqually
        segmented.setAccessibilityLabel(L10n.tr(L10nKey.settingsSections))
        settingsSegmentedControl = segmented
        stack.addArrangedSubview(segmented)
        segmented.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let captureStack = makeTabStack()
        buildCaptureSections(into: captureStack)
        let dataStack = makeTabStack()
        buildDataSections(into: dataStack)
        let appearanceStack = makeTabStack()
        buildAppearanceSections(into: appearanceStack)
        let systemStack = makeTabStack()
        buildSystemSections(into: systemStack)
        settingsTabStacks = [captureStack, dataStack, appearanceStack, systemStack]
        for tabStack in settingsTabStacks {
            stack.addArrangedSubview(tabStack)
            tabStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        selectSettingsTab(.restored, persist: false)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 22),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -22)
        ])

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.documentView = container
        container.translatesAutoresizingMaskIntoConstraints = false
        container.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor).isActive = true
        return scrollView
    }

    private func makeTabStack() -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        return stack
    }

    private func selectSettingsTab(_ tab: SettingsTab, persist: Bool = true) {
        for (index, tabStack) in settingsTabStacks.enumerated() {
            tabStack.isHidden = index != tab.rawValue
        }
        settingsSegmentedControl?.selectedSegment = tab.rawValue
        if persist {
            UserDefaults.standard.set(tab.rawValue, forKey: "Cippenheimer.settingsTab")
        }
    }

    @objc private func switchSettingsTab(_ sender: NSSegmentedControl) {
        guard SettingsTab.allCases.indices.contains(sender.selectedSegment) else { return }
        selectSettingsTab(SettingsTab.allCases[sender.selectedSegment])
        if let scrollView = settingsWindow?.contentView as? NSScrollView {
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    // MARK: Settings tabs

    private func buildCaptureSections(into stack: NSStackView) {
        stack.addArrangedSubview(makeSectionTitle(L10n.tr(L10nKey.captureSection)))

        let pause = NSButton(
            checkboxWithTitle: L10n.tr(L10nKey.pauseClipboardCapture),
            target: self,
            action: #selector(togglePauseFromSettings(_:))
        )
        pause.state = store.isPaused ? .on : .off
        pauseCheckbox = pause
        stack.addArrangedSubview(pause)

        let sensitive = NSButton(
            checkboxWithTitle: L10n.tr(L10nKey.ignorePasswordsAndSensitiveContent),
            target: self,
            action: #selector(toggleSensitiveFromSettings(_:))
        )
        sensitive.state = store.ignoreSensitiveContent ? .on : .off
        sensitiveCheckbox = sensitive
        stack.addArrangedSubview(sensitive)

        let exclusions = NSTextField(string: store.excludedBundleIDs.sorted().joined(separator: ", "))
        let exclusionsLabel = NSTextField(labelWithString: L10n.tr("Excluded application bundle IDs"))
        exclusions.placeholderString = "com.apple.Terminal, com.apple.Notes"
        exclusions.setAccessibilityLabel(exclusionsLabel.stringValue)
        exclusions.target = self
        exclusions.action = #selector(updateExclusions(_:))
        exclusions.cell?.sendsActionOnEndEditing = true
        exclusionsField = exclusions
        stack.addArrangedSubview(exclusionsLabel)
        stack.addArrangedSubview(exclusions)
        exclusions.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // Bundle identifiers are hard to remember; let the user pick an app instead.
        let chooseExcludedButton = NSButton(
            title: L10n.tr("Choose Application…"),
            target: self,
            action: #selector(chooseExcludedApplication)
        )
        chooseExcludedButton.bezelStyle = .rounded
        stack.addArrangedSubview(chooseExcludedButton)

        let privacyNote = makeWrappingNote(L10n.tr(L10nKey.privacyNote))
        stack.addArrangedSubview(privacyNote)
        privacyNote.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func buildDataSections(into stack: NSStackView) {
        stack.addArrangedSubview(makeSectionTitle(L10n.tr(L10nKey.dataSection)))
        let storageRow = makeStorageRow()
        stack.addArrangedSubview(storageRow)
        storageRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let summary = NSTextField(labelWithString: storageSummaryText())
        summary.font = .systemFont(ofSize: 11)
        summary.textColor = .secondaryLabelColor
        // The summary is long and informational. It must truncate instead of
        // forcing the whole settings layout to stay wide: its intrinsic width
        // used to raise the window's minimum content width to 524 points.
        summary.lineBreakMode = .byTruncatingTail
        summary.maximumNumberOfLines = 1
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summary.setContentHuggingPriority(.defaultLow, for: .horizontal)
        storageSummaryLabel = summary
        stack.addArrangedSubview(summary)
        summary.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let clearButton = NSButton(
            title: L10n.tr(L10nKey.clearHistory),
            target: self,
            action: #selector(clearHistoryFromSettings)
        )
        clearButton.bezelStyle = .rounded
        stack.addArrangedSubview(clearButton)

        let historyLimitView = HistoryLimitSettingsView(store: store)
        historyLimitView.onLimitChanged = { [weak self] _ in
            self?.refreshStorageSummary()
        }
        stack.addArrangedSubview(historyLimitView)
        historyLimitView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        if let retentionManager {
            let retentionView = retentionManager.makeSettingsView()
            stack.addArrangedSubview(retentionView)
            retentionView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        let dataActions = NSStackView(views: [
            makeRoundedButton(L10n.tr(L10nKey.exportHistory), #selector(exportHistory)),
            makeRoundedButton(L10n.tr(L10nKey.backupHistory), #selector(backupHistory)),
            makeRoundedButton(L10n.tr(L10nKey.restoreBackup), #selector(restoreBackup))
        ])
        dataActions.orientation = .horizontal
        dataActions.spacing = 8
        dataActions.alignment = .centerY
        stack.addArrangedSubview(dataActions)

        let dataNote = makeWrappingNote(L10n.tr(L10nKey.exportAndBackupNote))
        stack.addArrangedSubview(dataNote)
        dataNote.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(makeSectionTitle(L10n.tr(L10nKey.tagsSection)))
        let manageTags = makeRoundedButton(L10n.tr(L10nKey.manageTags), #selector(openTagManager))
        stack.addArrangedSubview(manageTags)
        let tagsNote = makeWrappingNote(L10n.tr(L10nKey.tagsNote))
        stack.addArrangedSubview(tagsNote)
        tagsNote.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(makeSectionTitle(L10n.tr(L10nKey.pinboardsSection)))
        let pinboardNote = makeWrappingNote(L10n.tr(L10nKey.pinboardsNote))
        stack.addArrangedSubview(pinboardNote)
        pinboardNote.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func buildAppearanceSections(into stack: NSStackView) {
        stack.addArrangedSubview(makeSectionTitle(L10n.tr(L10nKey.appearanceSection)))
        let appearanceControl = NSSegmentedControl(
            labels: DrawerAppearancePreference.allCases.map(\.displayName),
            trackingMode: .selectOne,
            target: self,
            action: #selector(changeAppearance(_:))
        )
        appearanceControl.selectedSegment =
            DrawerAppearancePreference.allCases.firstIndex(of: .current) ?? 0
        appearanceControl.setAccessibilityLabel(L10n.tr("Drawer appearance"))
        stack.addArrangedSubview(appearanceControl)

        let note = makeWrappingNote(L10n.tr(L10nKey.appearanceNote))
        stack.addArrangedSubview(note)
        note.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func buildSystemSections(into stack: NSStackView) {
        stack.addArrangedSubview(makeSectionTitle(L10n.tr(L10nKey.autoPasteSection)))

        let trusted = PasteService.isAccessibilityTrusted
        let autoRow = NSStackView(views: [
            makeValueLabel(L10n.tr(L10nKey.statusLabel)),
            makeValueLabel(trusted ? L10n.tr(L10nKey.enabledStatus) : L10n.tr(L10nKey.copyOnlyStatus))
        ])
        autoRow.orientation = .horizontal
        autoRow.spacing = 10
        autoRow.alignment = .firstBaseline
        if let value = autoRow.views.last as? NSTextField {
            value.textColor = trusted ? .systemGreen : .secondaryLabelColor
        }
        stack.addArrangedSubview(autoRow)

        if !trusted {
            let note = makeWrappingNote(L10n.tr(L10nKey.autoPasteNote))
            stack.addArrangedSubview(note)
            note.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            let accessibilityButton = NSButton(
                title: L10n.tr(L10nKey.openAccessibilitySettings),
                target: self,
                action: #selector(openAccessibilitySettings)
            )
            accessibilityButton.bezelStyle = .rounded
            stack.addArrangedSubview(accessibilityButton)
        }

        stack.addArrangedSubview(makeSectionTitle(L10n.tr(L10nKey.launchAtLogin)))
        let launchAtLoginView = LaunchAtLoginSettingsView()
        stack.addArrangedSubview(launchAtLoginView)
        launchAtLoginView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(makeSectionTitle(L10n.tr(L10nKey.globalShortcut)))
        let hotkeyRow = HotkeySettingsRowView(configuration: hotkeyManager.configuration)
        hotkeyRow.onChange = { [weak self, weak hotkeyRow] configuration in
            guard let self, let hotkeyRow else { return }
            if self.hotkeyManager.rebind(to: configuration) {
                hotkeyRow.setStatus(L10n.tr(L10nKey.hotkeyRegistered), isError: false)
                self.syncMenuState()
            } else {
                hotkeyRow.apply(self.hotkeyManager.configuration)
                hotkeyRow.setStatus(L10n.tr(L10nKey.hotkeyUnavailable), isError: true)
            }
        }
        stack.addArrangedSubview(hotkeyRow)
        hotkeyRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(makeSectionTitle(L10n.tr("About")))
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        let versionLabel = makeValueLabel(L10n.format("Version %@ (%@)", version, build))
        versionLabel.textColor = .secondaryLabelColor
        versionLabel.isSelectable = true
        stack.addArrangedSubview(versionLabel)

        let welcomeButton = NSButton(
            title: L10n.tr("Show Welcome…"),
            target: self,
            action: #selector(showWelcome)
        )
        welcomeButton.bezelStyle = .rounded
        stack.addArrangedSubview(welcomeButton)
    }

    private func makeSectionTitle(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11, weight: .bold)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func makeValueLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12)
        return label
    }

    private func makeRoundedButton(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    private func makeWrappingNote(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.maximumNumberOfLines = 4
        return label
    }

    private func makeStorageRow() -> NSView {
        let path = (store.storageDirectory.path as NSString).abbreviatingWithTildeInPath
        let label = NSTextField(labelWithString: path)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        label.isSelectable = true
        label.toolTip = store.storageDirectory.path
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let revealButton = NSButton(
            title: L10n.tr(L10nKey.revealButton),
            target: self,
            action: #selector(revealStorage)
        )
        revealButton.bezelStyle = .rounded
        revealButton.setContentHuggingPriority(.required, for: .horizontal)

        let row = NSStackView(views: [label, revealButton])
        row.orientation = .horizontal
        row.spacing = 10
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        // The row follows the settings stack width so the window can shrink.
        return row
    }

    @objc private func updateExclusions(_ field: NSTextField) {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;"))
        store.excludedBundleIDs = Set(field.stringValue.components(separatedBy: separators).filter { !$0.isEmpty })
        field.stringValue = store.excludedBundleIDs.sorted().joined(separator: ", ")
    }

    @objc private func chooseExcludedApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = L10n.tr("Exclude")
        panel.message = L10n.tr("Choose applications whose clipboard content should never be captured.")
        NSApp.activate()
        guard panel.runModal() == .OK, let field = exclusionsField else { return }

        var identifiers = store.excludedBundleIDs
        for url in panel.urls {
            if let identifier = Bundle(url: url)?.bundleIdentifier {
                identifiers.insert(identifier)
            }
        }
        store.excludedBundleIDs = identifiers
        field.stringValue = identifiers.sorted().joined(separator: ", ")
    }

    @objc private func changeAppearance(_ sender: NSSegmentedControl) {
        let cases = DrawerAppearancePreference.allCases
        guard cases.indices.contains(sender.selectedSegment) else { return }
        DrawerAppearancePreference.store(cases[sender.selectedSegment])
    }

    @objc private func showWelcome() {
        OnboardingWindowController.presentAgain(hotkey: hotkeyManager.configuration)
    }

    @objc func openTagManager() {
        TagManagerWindowController.present(tagStore: drawer.dataTagStore)
    }

    private func storageSummaryText() -> String {
        if store.persistenceIssue != nil {
            return L10n.tr("History storage is unavailable. Check disk and keychain access, then reopen the app.")
        }
        let pinnedCount = store.items.filter(\.isPinned).count
        return L10n.format(
            L10nKey.storageSummary,
            store.items.count,
            pinnedCount,
            store.pinboards.count
        )
    }

    func refreshStorageSummary() {
        storageSummaryLabel?.stringValue = storageSummaryText()
        sensitiveCheckbox?.state = store.ignoreSensitiveContent ? .on : .off
        pauseCheckbox?.state = store.isPaused ? .on : .off
    }

    // MARK: - Destructive actions

    private func confirmClearHistory() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.tr(L10nKey.clearClipboardHistoryTitle)
        alert.informativeText = L10n.tr(L10nKey.clearClipboardHistoryMessage)
        alert.addButton(withTitle: L10n.tr(L10nKey.clearAll))
        alert.addButton(withTitle: L10n.tr(L10nKey.keepPinned))
        alert.addButton(withTitle: L10n.tr(L10nKey.cancel))

        NSApp.activate()
        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            store.clearHistory(keepPinned: false)
        case .alertSecondButtonReturn:
            store.clearHistory(keepPinned: true)
        default:
            return
        }
        refreshStorageSummary()
    }

    // MARK: - Helpers

    @discardableResult
    private func addItem(
        to menu: NSMenu,
        title: String,
        action: Selector,
        keyEquivalent: String = ""
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        menu.addItem(item)
        return item
    }

    private func syncMenuState() {
        pauseMenuItem?.title = store.isPaused
            ? L10n.tr(L10nKey.resumeCapture)
            : L10n.tr(L10nKey.pauseCapture)
        sensitiveMenuItem?.state = store.ignoreSensitiveContent ? .on : .off
        pauseCheckbox?.state = store.isPaused ? .on : .off
        sensitiveCheckbox?.state = store.ignoreSensitiveContent ? .on : .off
        updateStatusItemAppearance()
        // Keep an open settings window in sync with live history changes.
        if settingsWindow?.isVisible == true {
            refreshStorageSummary()
        }
    }

    /// Shows pause state and the current shortcut on the menu bar icon.
    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }
        let symbol = store.isPaused ? "pause.circle" : "doc.on.clipboard"
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Cippenheimer") {
            image.isTemplate = true
            button.image = image
        }
        let shortcut = hotkeyManager.configuration.displayString
        button.toolTip = L10n.format("Cippenheimer — %@", shortcut)
        button.setAccessibilityLabel("Cippenheimer")
    }
}

// MARK: - Settings window

/// Floating settings window whose background remains draggable.
///
/// `isMovableByWindowBackground` alone is not reliable here because the whole
/// content area is an `NSScrollView`: the scroll view consumes the mouse-down
/// before the window can start its own drag. This subclass keeps the standard
/// title-bar behavior, but starts a window drag for mouse-downs on any
/// non-interactive part of the content area. Scroll-wheel events, text fields,
/// buttons, sliders, pop-ups and scrollbars keep working normally because they
/// are `NSControl`/`NSTextView` instances and are never intercepted.
final class SettingsWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown,
           isMovableByWindowBackground,
           startsBackgroundDrag(for: event) {
            performDrag(with: event)
            return
        }
        super.sendEvent(event)
    }

    /// Whether `event` landed on background content rather than on a control.
    private func startsBackgroundDrag(for event: NSEvent) -> Bool {
        Self.shouldStartBackgroundDrag(atWindowPoint: event.locationInWindow, in: self)
    }

    /// Decides whether a mouse-down at `point` (window base coordinates) should
    /// start a window drag instead of reaching a control.
    ///
    /// `hitTest` expects a point in the receiver's *superview* coordinate space,
    /// which for the content view is the window's base coordinate space — the
    /// same space `locationInWindow` uses. Converting into the content view's own
    /// (flipped) space first used to shift the point by the content height, so
    /// clicks in the lower half of the window hit the background and were
    /// swallowed as drags instead of reaching their buttons. Kept static and pure
    /// so the coordinate rule is unit tested.
    static func shouldStartBackgroundDrag(atWindowPoint point: NSPoint, in window: NSWindow) -> Bool {
        guard let contentView = window.contentView else { return false }
        guard contentView.frame.contains(point) else { return false }
        guard let hit = contentView.hitTest(point) else { return true }
        return !isInteractive(hit, inside: contentView)
    }

    /// Walks up from the hit view to the content view and reports whether the
    /// click belongs to an interactive control or a text view.
    private static func isInteractive(_ view: NSView, inside root: NSView) -> Bool {
        var current: NSView? = view
        while let candidate = current, candidate !== root {
            if candidate is NSControl || candidate is NSTextView {
                return true
            }
            current = candidate.superview
        }
        return false
    }
}

extension StatusItemController: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        syncMenuState()
    }
}

extension StatusItemController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === settingsWindow else {
            return
        }
        settingsWindow = nil
        pauseCheckbox = nil
        sensitiveCheckbox = nil
        storageSummaryLabel = nil
    }
}
