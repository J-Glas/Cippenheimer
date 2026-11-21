import AppKit
import QuartzCore

extension Notification.Name {
    /// Posted when the drawer asks the app to open the settings window.
    ///
    /// The drawer cannot reference `StatusItemController` directly, so the menu
    /// bar layer observes this notification instead.
    static let cippenheimerOpenSettings = Notification.Name("Cippenheimer.openSettings")
}

/// Bottom overlay drawer that presents clipboard history as horizontal cards.
final class DrawerController: NSObject {
    var onSelect: ((ClipboardItem) -> Void)?
    var onClose: (() -> Void)?

    private(set) var isVisible = false

    private let store: ClipboardStore
    private let tagStore: TagStore
    private let smartFilterStore: SmartFilterStore
    private let selection = MultiSelectionCoordinator()
    private let contentView = DrawerContentView()
    private let searchQueue = DispatchQueue(label: "io.github.cippenheimer.app.search", qos: .userInitiated)
    private var pendingSearch: DispatchWorkItem?
    private var searchGeneration = 0
    private var isFiltering = false
    private var facetsNeedRefresh = true
    private var panel: DrawerPanel?
    private var localKeyMonitor: Any?
    private var selectedPinboardID: UUID?
    private var selectedItemID: UUID?
    private var currentItems: [ClipboardItem] = []
    private var filterBar: ClipboardFilterBarView?
    private var bulkActionBar: BulkActionBarView?
    private var tagPopover: NSPopover?
    private var animationToken = 0
    private var lastLaidOutFrame: NSRect = .zero
    /// Nested menu/alert presentations temporarily suspend focus-loss dismissal.
    private var menuPresentationDepth = 0
    private var appearanceObserver: NSObjectProtocol?

    private static let layoutModeDefaultsKey = "Cippenheimer.drawerLayoutMode"

    private static let pinboardPalette: [(name: String, hex: String)] = [
        (L10n.tr(L10nKey.colorRed), "#FF6B6B"),
        (L10n.tr(L10nKey.colorTeal), "#4ECDC4"),
        (L10n.tr(L10nKey.colorIndigo), "#5567FF"),
        (L10n.tr(L10nKey.colorAmber), "#FFB84D"),
        (L10n.tr(L10nKey.colorPurple), "#9B5DE5"),
        (L10n.tr(L10nKey.colorBlue), "#00BBF9"),
        (L10n.tr(L10nKey.colorPink), "#F15BB5"),
        (L10n.tr(L10nKey.colorGreen), "#00C896"),
        (L10n.tr(L10nKey.colorOrange), "#FF8C42"),
        (L10n.tr(L10nKey.colorPeriwinkle), "#6C7BFF")
    ]

    /// Actual panel frame, or `.zero` before the panel has been created.
    var frame: NSRect {
        panel?.frame ?? .zero
    }

    /// The underlying panel, exposed for diagnostics and tests.
    var panelObject: NSPanel? {
        panel
    }

    /// Tag storage shared with the data export and backup actions.
    var dataTagStore: TagStore {
        tagStore
    }

    /// Smart-filter storage shared with the data export and backup actions.
    var dataSmartFilterStore: SmartFilterStore {
        smartFilterStore
    }

    init(store: ClipboardStore) {
        self.store = store
        self.tagStore = TagStore(storageDirectory: store.storageDirectory)
        self.smartFilterStore = SmartFilterStore(storageDirectory: store.storageDirectory)
        super.init()
        contentView.layoutMode = Self.storedLayoutMode
        setupFiltering()
        setupBulkActions()
        wireContentView()
        tagStore.onChange = { [weak self] in
            self?.refresh()
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        appearanceObserver = NotificationCenter.default.addObserver(
            forName: DrawerAppearancePreference.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.applyAppearancePreference()
        }
        contentView.onAppearanceChanged = { [weak self] in
            self?.updatePanelChrome()
        }
    }

    deinit {
        removeLocalKeyMonitor()
        if let appearanceObserver {
            NotificationCenter.default.removeObserver(appearanceObserver)
        }
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Public API

    func show() {
        animationToken += 1
        let panel = ensurePanel()
        applyAppearancePreference()
        // Keep a frame the user moved away from the default bottom anchor.
        if panel.frame == .zero || panel.frame == lastLaidOutFrame {
            layoutPanel(panel)
        } else {
            clampPanelToVisibleScreen(panel)
        }

        isVisible = true
        updateResults()

        guard let effect = panel.contentView else { return }

        contentView.autoresizingMask = [.width, .height]
        contentView.frame = effect.bounds
        contentView.needsLayout = true
        contentView.layoutSubtreeIfNeeded()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = reduceMotion ? 1 : 0
        contentView.frame = effect.bounds.offsetBy(dx: 0, dy: reduceMotion ? 0 : -DrawerTheme.panelSlideDistance)

        panel.orderFrontRegardless()
        panel.makeKey()
        installLocalKeyMonitor()

        contentView.focusSearch()
        AccessibilityConfigurator.configureDrawer(root: contentView)

        guard !reduceMotion else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DrawerTheme.animationDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = true
            panel.animator().alphaValue = 1
            self.contentView.animator().frame = effect.bounds
        }
    }

    func hide() {
        hide(restoringPreviousApplication: true)
    }

    /// - Parameter restoringPreviousApplication: `false` when the drawer dismisses
    ///   because the user clicked somewhere else. Activating the remembered app in
    ///   that case would steal focus back from the app the user just chose.
    private func hide(restoringPreviousApplication: Bool) {
        removeLocalKeyMonitor()
        contentView.dismissQuickPreview()

        guard isVisible else {
            panel?.orderOut(nil)
            panel?.alphaValue = 1
            if let effect = panel?.contentView {
                contentView.frame = effect.bounds
            }
            return
        }

        isVisible = false
        pendingSearch?.cancel()
        searchGeneration += 1
        isFiltering = false
        animationToken += 1
        let token = animationToken

        guard let panel else {
            if restoringPreviousApplication { onClose?() }
            return
        }

        if let effect = panel.contentView, !DrawerTheme.prefersReducedMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = DrawerTheme.animationDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                context.allowsImplicitAnimation = true
                panel.animator().alphaValue = 0
                self.contentView.animator().frame =
                    effect.bounds.offsetBy(dx: 0, dy: -DrawerTheme.panelSlideDistance)
            } completionHandler: { [weak self, weak panel] in
                guard let self, let panel, self.animationToken == token else { return }
                panel.orderOut(nil)
                panel.alphaValue = 1
                if let effect = panel.contentView {
                    self.contentView.frame = effect.bounds
                }
            }
        } else {
            panel.orderOut(nil)
        }

        if restoringPreviousApplication { onClose?() }
    }

    /// Builds the panel, its view hierarchy, the filter facets and the first page
    /// of results ahead of the first hotkey press, so that opening the drawer only
    /// has to order an already rendered window front.
    func prewarm() {
        guard !isVisible else { return }
        let panel = ensurePanel()
        applyAppearancePreference()
        if panel.frame == .zero || panel.frame == lastLaidOutFrame {
            layoutPanel(panel)
        }
        guard let effect = panel.contentView else { return }
        contentView.autoresizingMask = [.width, .height]
        contentView.frame = effect.bounds
        updateResults()
        contentView.layoutSubtreeIfNeeded()

        // Warm the thumbnails that the first visible page will ask for, so the
        // first open shows images immediately instead of placeholder tiles.
        let thumbnailSize = contentView.layoutMode == .grid
            ? NSSize(width: 172, height: 150)
            : NSSize(width: 38, height: 38)
        ThumbnailCache.shared.prewarm(items: currentItems, size: thumbnailSize, limit: 12)

        // Let the window server allocate the backing store while the panel is
        // fully transparent and never key, then take it off screen again.
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        CATransaction.flush()
        panel.orderOut(nil)
        panel.ignoresMouseEvents = false
        panel.alphaValue = 1
    }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func refresh() {
        facetsNeedRefresh = true
        guard isVisible else { return }
        updateResults()
    }

    private func updateResults() {
        if let active = selectedPinboardID,
           !store.pinboards.contains(where: { $0.id == active }) {
            selectedPinboardID = nil
        }

        filterBar?.setPinboardID(selectedPinboardID)
        var query = filterBar?.query ?? ClipboardQuery()
        query.searchText = contentView.searchText
        query.pinboardID = selectedPinboardID
        filterBar?.query = query
        if facetsNeedRefresh {
            filterBar?.configure(items: store.items, tags: tagStore.tags)
            facetsNeedRefresh = false
        }

        pendingSearch?.cancel()
        searchGeneration += 1
        isFiltering = false
        let snapshot = store.items
        if query.isEmpty {
            applyResults(snapshot)
        } else if snapshot.count < 300 {
            applyResults(ClipboardFilterEngine.filter(items: snapshot, query: query, tags: tagStore))
        } else {
            let generation = searchGeneration
            let tags = tagStore
            let requestedQuery = query
            isFiltering = true
            let work = DispatchWorkItem { [weak self] in
                let result = ClipboardFilterEngine.filter(items: snapshot, query: requestedQuery, tags: tags)
                DispatchQueue.main.async {
                    guard let self, self.searchGeneration == generation, self.isVisible else { return }
                    self.isFiltering = false
                    self.applyResults(result)
                }
            }
            pendingSearch = work
            searchQueue.asyncAfter(deadline: .now() + .milliseconds(20), execute: work)
        }
    }

    private func applyResults(_ items: [ClipboardItem]) {
        currentItems = items

        selection.prune(to: items.map(\.id))

        if let selected = selectedItemID, !items.contains(where: { $0.id == selected }) {
            selectedItemID = nil
        }
        if selectedItemID == nil, let first = items.first {
            selectedItemID = first.id
            selection.selectOnly(first.id)
        } else if selection.isEmpty, let selectedItemID {
            selection.selectOnly(selectedItemID)
        }

        let index: Int
        if let selectedItemID, let selectedIndex = items.firstIndex(where: { $0.id == selectedItemID }) {
            index = selectedIndex
        } else {
            index = items.isEmpty ? -1 : 0
        }

        contentView.reload(
            pinboards: store.pinboards,
            activePinboardID: selectedPinboardID,
            items: items,
            selectedIndex: index,
            selectedIDs: selection.selectedIDs
        )
        updateBulkActions()
    }

    // MARK: - Wiring

    private func setupFiltering() {
        let bar = ClipboardFilterBarView(tagStore: tagStore, smartFilterStore: smartFilterStore)
        bar.onQueryChanged = { [weak self] query in
            self?.contentView.setSearchText(query.searchText)
            self?.updateResults()
        }
        bar.onSmartFilterApplied = { [weak self] filter in
            self?.contentView.setSearchText(filter.query.searchText)
            self?.selectedPinboardID = filter.query.pinboardID
            self?.updateResults()
        }
        bar.onRequestTagManager = { [weak self] in
            guard let self else { return }
            self.presentTagEditorForPrimary(from: self.filterBar)
        }
        contentView.installFilterBar(bar)
        filterBar = bar
    }

    private func setupBulkActions() {
        let bar = BulkActionBarView()
        bar.onCopy = { [weak self] in
            self?.copySelection()
        }
        bar.onTag = { [weak self] in
            self?.presentBulkTagMenu()
        }
        bar.onDelete = { [weak self] in
            self?.deleteSelectionWithConfirmation()
        }
        contentView.installBulkActionBar(bar)
        bulkActionBar = bar
    }

    private func updateBulkActions() {
        let count = selection.selectedCount
        bulkActionBar?.updateSelectionCount(count > 1 ? count : 0)
        contentView.setBulkActionsVisible(count > 1)
    }

    private func wireContentView() {
        contentView.onPinboardSelected = { [weak self] pinboardID in
            guard let self else { return }
            self.selectedPinboardID = pinboardID
            self.selectedItemID = nil
            self.selection.clear()
            // Switching boards starts a fresh view of that board.
            self.contentView.clearSearch()
            self.refresh()
        }
        contentView.onAddPinboard = { [weak self] in
            self?.addPinboard()
        }
        contentView.onManagePinboards = { [weak self] anchor in
            guard let self else { return }
            self.presentPinboardMenu(
                pinboardID: self.selectedPinboardID,
                anchor: anchor,
                event: nil
            )
        }
        contentView.onPinboardContextMenu = { [weak self] pinboardID, anchor, event in
            guard let self else { return }
            // Keep the existing tab view alive while the context menu is anchored to it.
            self.presentPinboardMenu(
                pinboardID: pinboardID,
                anchor: anchor,
                event: event
            )
        }
        contentView.onQueryChanged = { [weak self] _ in
            self?.updateResults()
        }
        contentView.onCardClicked = { [weak self] index, _, modifiers in
            guard let self, index >= 0, index < self.currentItems.count else { return }
            let clickedID = self.currentItems[index].id
            let visibleIDs = self.currentItems.map(\.id)
            let isPlainClickOnExistingSelection = modifiers.isEmpty
                && self.selection.selectedCount > 1
                && self.selection.isSelected(clickedID)
            if !isPlainClickOnExistingSelection {
                self.selection.handleClick(
                    itemID: clickedID,
                    visibleIDs: visibleIDs,
                    modifiers: modifiers
                )
            }
            self.selectedItemID = clickedID
            let primary = self.currentItems.firstIndex(where: { $0.id == clickedID }) ?? index
            self.contentView.setSelection(ids: self.selection.selectedIDs, primaryIndex: primary)
            self.updateBulkActions()
            // Hand focus back to the drawer so Cmd+A/C/E and Delete act on the
            // selection instead of the search field the drawer focuses on open.
            self.panel?.makeFirstResponder(nil)
        }
        contentView.onCardActivated = { [weak self] index in
            self?.activate(index: index)
        }
        contentView.onCardContextMenu = { [weak self] index, event in
            self?.presentItemContextMenu(index: index, event: event)
        }
        contentView.onLayoutModeChanged = { mode in
            UserDefaults.standard.set(mode.rawValue, forKey: Self.layoutModeDefaultsKey)
        }
        contentView.onCloseRequested = { [weak self] in
            self?.hide()
        }
    }

    private static var storedLayoutMode: DrawerLayoutMode {
        guard let raw = UserDefaults.standard.string(forKey: layoutModeDefaultsKey),
              let mode = DrawerLayoutMode(rawValue: raw) else {
            return .grid
        }
        return mode
    }

    private func addPinboard() {
        var number = store.pinboards.count + 1
        let existingNames = Set(store.pinboards.map(\.name))
        while existingNames.contains(L10n.format("Pinboard %d", number)) {
            number += 1
        }
        let color = Self.pinboardPalette[(number - 1) % Self.pinboardPalette.count].hex
        let pinboard = store.addPinboard(name: L10n.format("Pinboard %d", number), colorHex: color)
        selectedPinboardID = pinboard.id
        selectedItemID = nil
        refresh()
    }

    // MARK: - Pinboard management

    /// Builds the overflow menu. Kept separate from presentation so it can be inspected.
    func makePinboardMenu(pinboardID: UUID?) -> NSMenu {
        let menu = NSMenu()

        let newItem = NSMenuItem(
            title: L10n.tr(L10nKey.newPinboard),
            action: #selector(createPinboardAction),
            keyEquivalent: ""
        )
        newItem.target = self
        menu.addItem(newItem)

        if let pinboardID,
           let pinboard = store.pinboards.first(where: { $0.id == pinboardID }) {
            menu.addItem(.separator())

            let renameItem = NSMenuItem(
                title: L10n.format(L10nKey.renamePinboardPattern, pinboard.name),
                action: #selector(renamePinboardAction(_:)),
                keyEquivalent: ""
            )
            renameItem.target = self
            renameItem.representedObject = pinboard.id.uuidString
            menu.addItem(renameItem)

            let colorItem = NSMenuItem(title: L10n.tr(L10nKey.changeColor), action: nil, keyEquivalent: "")
            let colorMenu = NSMenu()
            for entry in Self.pinboardPalette {
                let item = NSMenuItem(
                    title: entry.name,
                    action: #selector(changePinboardColorAction(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = ["id": pinboard.id.uuidString, "hex": entry.hex]
                item.image = DrawerTheme.dotImage(color: HexColor.nsColor(entry.hex), diameter: 10)
                if pinboard.colorHex.caseInsensitiveCompare(entry.hex) == .orderedSame {
                    item.state = .on
                }
                colorMenu.addItem(item)
            }
            colorItem.submenu = colorMenu
            menu.addItem(colorItem)

            menu.addItem(.separator())
            let deleteItem = NSMenuItem(
                title: L10n.format(L10nKey.deletePinboardPattern, pinboard.name),
                action: #selector(deletePinboardAction(_:)),
                keyEquivalent: ""
            )
            deleteItem.target = self
            deleteItem.representedObject = pinboard.id.uuidString
            menu.addItem(deleteItem)
        } else {
            menu.addItem(.separator())
            let hint = NSMenuItem(
                title: L10n.tr(L10nKey.selectPinboardHint),
                action: nil,
                keyEquivalent: ""
            )
            hint.isEnabled = false
            menu.addItem(hint)
        }

        menu.addItem(.separator())
        let clearItem = NSMenuItem(
            title: L10n.tr(L10nKey.clearAllHistory),
            action: #selector(clearAllHistoryAction),
            keyEquivalent: ""
        )
        clearItem.target = self
        clearItem.image = DrawerTheme.symbol("trash", size: 12, weight: .regular)
        menu.addItem(clearItem)

        menu.addItem(.separator())
        let settingsItem = NSMenuItem(
            title: L10n.tr(L10nKey.settings),
            action: #selector(openSettingsAction),
            keyEquivalent: ""
        )
        settingsItem.target = self
        settingsItem.image = DrawerTheme.symbol("gearshape", size: 12, weight: .regular)
        menu.addItem(settingsItem)

        return menu
    }

    private func presentPinboardMenu(
        pinboardID: UUID?,
        anchor: NSView,
        event: NSEvent?
    ) {
        let menu = makePinboardMenu(pinboardID: pinboardID)
        suppressingFocusLoss {
            if let event {
                NSMenu.popUpContextMenu(menu, with: event, for: anchor)
            } else {
                let point = NSPoint(x: anchor.bounds.minX, y: anchor.bounds.maxY + 2)
                menu.popUp(positioning: nil, at: point, in: anchor)
            }
        }
    }

    @objc private func createPinboardAction() {
        addPinboard()
    }

    @objc private func renamePinboardAction(_ sender: NSMenuItem) {
        guard let idString = sender.representedObject as? String,
              let pinboardID = UUID(uuidString: idString),
              let pinboard = store.pinboards.first(where: { $0.id == pinboardID }) else {
            return
        }

        let alert = NSAlert()
        alert.messageText = L10n.tr(L10nKey.renamePinboardTitle)
        alert.informativeText = L10n.format(L10nKey.renamePinboardMessage, pinboard.name)
        alert.addButton(withTitle: L10n.tr(L10nKey.rename))
        alert.addButton(withTitle: L10n.tr(L10nKey.cancel))

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = pinboard.name
        alert.accessoryView = field

        guard runAlert(alert) == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        store.renamePinboard(id: pinboardID, to: name)
        refresh()
    }

    @objc private func changePinboardColorAction(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? [String: String],
              let idString = payload["id"],
              let pinboardID = UUID(uuidString: idString),
              let colorHex = payload["hex"] else {
            return
        }
        store.setPinboardColor(id: pinboardID, colorHex: colorHex)
        refresh()
    }

    @objc private func clearAllHistoryAction() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.tr(L10nKey.clearAllHistoryTitle)
        alert.informativeText = L10n.tr(L10nKey.clearAllHistoryMessage)
        alert.addButton(withTitle: L10n.tr(L10nKey.clearAll))
        alert.addButton(withTitle: L10n.tr(L10nKey.cancel))

        guard runAlert(alert) == .alertFirstButtonReturn else { return }
        store.clearHistory(keepPinned: false)
        selectedItemID = nil
        refresh()
    }

    /// Closes the drawer first so the settings window can take focus, then asks
    /// the menu bar layer to present it.
    @objc private func openSettingsAction() {
        hide()
        NotificationCenter.default.post(name: .cippenheimerOpenSettings, object: nil)
    }

    @objc private func deletePinboardAction(_ sender: NSMenuItem) {
        guard let idString = sender.representedObject as? String,
              let pinboardID = UUID(uuidString: idString),
              let pinboard = store.pinboards.first(where: { $0.id == pinboardID }) else {
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.tr(L10nKey.deletePinboardTitle)
        alert.informativeText = L10n.format(L10nKey.deletePinboardMessage, pinboard.name)
        alert.addButton(withTitle: L10n.tr(L10nKey.delete))
        alert.addButton(withTitle: L10n.tr(L10nKey.cancel))

        guard runAlert(alert) == .alertFirstButtonReturn else { return }
        if selectedPinboardID == pinboardID {
            selectedPinboardID = nil
        }
        store.deletePinboard(id: pinboardID)
        refresh()
    }

    /// Runs a modal alert from the non-activating drawer and restores key focus.
    private func runAlert(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate()
        // The alert takes key status; do not treat that as a focus loss.
        let response = suppressingFocusLoss { alert.runModal() }
        panel?.makeKey()
        return response
    }

    // MARK: - Multi-selection, tags and item actions

    private func copySelection() {
        guard selection.copySelected(from: currentItems, store: store) else { return }
        // The pasteboard now contains all selected items; keep the drawer open.
    }

    /// Copies the selection as plain text, ignoring rich representations.
    private func copySelectionAsPlainText() {
        let items: [ClipboardItem]
        if selection.isEmpty {
            guard let selectedItemID,
                  let item = currentItems.first(where: { $0.id == selectedItemID }) else { return }
            items = [item]
        } else {
            items = selection.selectedItems(from: currentItems)
        }
        guard !items.isEmpty else { return }

        let text = items.map(Self.plainText(for:)).joined(separator: "\n")
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        store.noteOwnWrite(changeCount: pasteboard.changeCount)
    }

    private static func plainText(for item: ClipboardItem) -> String {
        switch item.kind {
        case .url:
            return item.urlString ?? item.text ?? ""
        case .file:
            return item.filePaths.joined(separator: "\n")
        default:
            return item.text ?? item.previewText
        }
    }

    private func deleteSelectionWithConfirmation() {
        let count = selection.selectedCount
        guard count > 0 else { return }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = count == 1
            ? L10n.tr(L10nKey.deleteSelectedItemTitle)
            : L10n.format(L10nKey.deleteSelectedItemsTitle, count)
        alert.informativeText = L10n.tr(L10nKey.deleteSelectedMessage)
        alert.addButton(withTitle: L10n.tr(L10nKey.delete))
        alert.addButton(withTitle: L10n.tr(L10nKey.cancel))

        guard runAlert(alert) == .alertFirstButtonReturn else { return }
        selection.deleteSelected(from: store)
        selectedItemID = nil
        refresh()
    }

    private func presentBulkTagMenu() {
        guard let anchor = bulkActionBar, selection.selectedCount > 0 else { return }

        let menu = NSMenu()
        if tagStore.tags.isEmpty {
            let create = NSMenuItem(
                title: L10n.tr(L10nKey.createTag),
                action: #selector(createTagForSelection),
                keyEquivalent: ""
            )
            create.target = self
            menu.addItem(create)
        } else {
            for tag in tagStore.tags {
                let item = NSMenuItem(
                    title: tag.name,
                    action: #selector(applyBulkTag(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = tag.id.uuidString
                item.image = DrawerTheme.dotImage(
                    color: HexColor.nsColor(tag.colorHex),
                    diameter: 9
                )
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let manage = NSMenuItem(
                title: L10n.tr(L10nKey.manageTags),
                action: #selector(manageTagsForSelection),
                keyEquivalent: ""
            )
            manage.target = self
            menu.addItem(manage)
        }

        suppressingFocusLoss {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: anchor)
        }
    }

    @objc private func applyBulkTag(_ sender: NSMenuItem) {
        guard let idString = sender.representedObject as? String,
              let tagID = UUID(uuidString: idString) else {
            return
        }
        selection.forEachSelected(in: currentItems) { item in
            tagStore.assign(tagID, to: item.id)
        }
        refresh()
    }

    @objc private func createTagForSelection() {
        presentTagEditorForPrimary(from: bulkActionBar)
    }

    @objc private func manageTagsForSelection() {
        presentTagEditorForPrimary(from: bulkActionBar)
    }

    private func presentTagEditorForPrimary(from anchor: NSView?) {
        let itemID = selectedItemID
            ?? selection.selectedItems(from: currentItems).first?.id
            ?? currentItems.first?.id
        guard let itemID else { return }
        presentTagEditor(itemID: itemID, from: anchor ?? contentView)
    }

    private func presentTagEditor(itemID: UUID, from anchor: NSView) {
        tagPopover?.close()

        let editor = TagEditorView(tagStore: tagStore, itemID: itemID)
        editor.frame = NSRect(x: 0, y: 0, width: 300, height: 240)
        editor.onTagsChanged = { [weak self] in
            self?.refresh()
        }

        let controller = NSViewController()
        controller.view = editor

        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 300, height: 240)
        popover.contentViewController = controller
        // Assign before showing: otherwise a key-window change during `show` would
        // look like a focus loss and dismiss the drawer under the popover.
        tagPopover = popover
        suppressingFocusLoss {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        }
    }

    private func presentItemContextMenu(index: Int, event: NSEvent) {
        guard index >= 0, index < currentItems.count else { return }
        let item = currentItems[index]

        let menu = NSMenu()

        let copyItem = NSMenuItem(
            title: L10n.tr(L10nKey.copy),
            action: #selector(copyItemFromMenu(_:)),
            keyEquivalent: ""
        )
        copyItem.target = self
        copyItem.representedObject = item.id.uuidString
        menu.addItem(copyItem)

        let copyPlain = NSMenuItem(
            title: L10n.tr(L10nKey.copyAsPlainText),
            action: #selector(copyItemAsPlainText(_:)),
            keyEquivalent: ""
        )
        copyPlain.target = self
        copyPlain.representedObject = item.id.uuidString
        menu.addItem(copyPlain)

        let editItem = NSMenuItem(
            title: L10n.tr(L10nKey.editText),
            action: #selector(editItemFromMenu(_:)),
            keyEquivalent: ""
        )
        editItem.target = self
        editItem.representedObject = item.id.uuidString
        editItem.isEnabled = Self.canEditText(item)
        menu.addItem(editItem)

        menu.addItem(.separator())
        let tagsItem = NSMenuItem(
            title: L10n.tr(L10nKey.tags),
            action: #selector(tagItemFromMenu(_:)),
            keyEquivalent: ""
        )
        tagsItem.target = self
        tagsItem.representedObject = item.id.uuidString
        menu.addItem(tagsItem)

        let pinboards = NSMenuItem(title: L10n.tr(L10nKey.pinboardsSection), action: nil, keyEquivalent: "")
        let ids: Set<UUID> = selection.selectedIDs.contains(item.id) ? selection.selectedIDs : [item.id]
        pinboards.submenu = makeAssignmentMenu(for: ids)
        menu.addItem(pinboards)

        let deleteItem = NSMenuItem(
            title: L10n.tr(L10nKey.delete),
            action: #selector(deleteItemFromMenu(_:)),
            keyEquivalent: ""
        )
        deleteItem.target = self
        deleteItem.representedObject = item.id.uuidString
        menu.addItem(deleteItem)

        suppressingFocusLoss {
            NSMenu.popUpContextMenu(menu, with: event, for: contentView)
        }
    }

    private struct PinAction {
        let board: UUID?
        let itemIDs: Set<UUID>
        let pinned: Bool
    }

    func makeAssignmentMenu(for ids: Set<UUID>) -> NSMenu {
        let menu = NSMenu()
        let selected = currentItems.filter { ids.contains($0.id) }
        for board in store.pinboards {
            let count = selected.filter { $0.pinboardIDs.contains(board.id) }.count
            let entry = menu.addItem(withTitle: board.name, action: #selector(assignBoard(_:)), keyEquivalent: "")
            entry.state = count == 0 ? .off : count == selected.count ? .on : .mixed
            entry.representedObject = PinAction(board: board.id, itemIDs: ids, pinned: entry.state != .on)
            entry.target = self
        }
        if menu.items.count > 0 { menu.addItem(.separator()) }
        let entry = menu.addItem(withTitle: L10n.tr(L10nKey.newPinboard), action: #selector(assignBoard(_:)), keyEquivalent: "")
        entry.target = self
        entry.representedObject = PinAction(board: nil, itemIDs: ids, pinned: true)
        return menu
    }

    @objc private func assignBoard(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? PinAction, !action.itemIDs.isEmpty else { return }
        let boardID: UUID
        if let existing = action.board {
            boardID = existing
        } else {
            addPinboard()
            guard let created = selectedPinboardID else { return }
            boardID = created
        }
        store.setPinned(action.pinned, itemIDs: action.itemIDs, pinboardID: boardID)
        refresh()
    }

    @objc private func copyItemFromMenu(_ sender: NSMenuItem) {
        guard let idString = sender.representedObject as? String,
              let id = UUID(uuidString: idString),
              let item = currentItems.first(where: { $0.id == id }) else {
            return
        }
        ClipboardPasteboardWriter.write([item])
        store.noteOwnWrite(changeCount: NSPasteboard.general.changeCount)
    }

    @objc private func copyItemAsPlainText(_ sender: NSMenuItem) {
        guard let idString = sender.representedObject as? String,
              let id = UUID(uuidString: idString),
              let item = currentItems.first(where: { $0.id == id }) else {
            return
        }
        let text: String
        switch item.kind {
        case .url:
            text = item.urlString ?? item.text ?? ""
        case .file:
            text = item.filePaths.joined(separator: "\n")
        default:
            text = item.text ?? item.previewText
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        store.noteOwnWrite(changeCount: pasteboard.changeCount)
    }

    private static func canEditText(_ item: ClipboardItem) -> Bool {
        switch item.kind {
        case .text, .richText, .html, .url:
            return true
        case .image, .file, .color:
            return false
        }
    }

    @objc private func editItemFromMenu(_ sender: NSMenuItem) {
        guard let idString = sender.representedObject as? String,
              let id = UUID(uuidString: idString),
              let item = currentItems.first(where: { $0.id == id }) else {
            return
        }
        guard let text = ClipboardItemEditor.presentTextEditor(for: item) else {
            panel?.makeKey()
            return
        }
        guard let updated = store.updateItemText(id: id, text: text) else {
            panel?.makeKey()
            return
        }
        ClipboardPasteboardWriter.write([updated])
        store.noteOwnWrite(changeCount: NSPasteboard.general.changeCount)
        selectedItemID = updated.id
        selection.selectOnly(updated.id)
        panel?.makeKey()
        refresh()
    }

    private func editSelectedItem() {
        guard let selectedItemID,
              let item = currentItems.first(where: { $0.id == selectedItemID }),
              Self.canEditText(item) else {
            return
        }
        guard let text = ClipboardItemEditor.presentTextEditor(for: item) else {
            panel?.makeKey()
            return
        }
        guard let updated = store.updateItemText(id: selectedItemID, text: text) else {
            panel?.makeKey()
            return
        }
        ClipboardPasteboardWriter.write([updated])
        store.noteOwnWrite(changeCount: NSPasteboard.general.changeCount)
        selection.selectOnly(updated.id)
        panel?.makeKey()
        refresh()
    }

    @objc private func tagItemFromMenu(_ sender: NSMenuItem) {
        guard let idString = sender.representedObject as? String,
              let id = UUID(uuidString: idString) else {
            return
        }
        presentTagEditor(itemID: id, from: contentView)
    }

    @objc private func deleteItemFromMenu(_ sender: NSMenuItem) {
        guard let idString = sender.representedObject as? String,
              let id = UUID(uuidString: idString),
              let item = currentItems.first(where: { $0.id == id }) else {
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.tr(L10nKey.deleteItemTitle)
        alert.informativeText = L10n.format(L10nKey.deleteItemMessage, item.displayTitle)
        alert.addButton(withTitle: L10n.tr(L10nKey.delete))
        alert.addButton(withTitle: L10n.tr(L10nKey.cancel))
        guard runAlert(alert) == .alertFirstButtonReturn else { return }
        store.deleteItem(id: id)
        selectedItemID = nil
        selection.clear()
        refresh()
    }

    // MARK: - Selection

    private var selectedIndex: Int {
        guard !currentItems.isEmpty else { return -1 }
        guard let selectedItemID else { return 0 }
        return currentItems.firstIndex(where: { $0.id == selectedItemID }) ?? 0
    }

    private func select(index: Int, scroll: Bool) {
        guard !currentItems.isEmpty else { return }
        let clamped = min(max(index, 0), currentItems.count - 1)
        selectedItemID = currentItems[clamped].id
        selection.selectOnly(currentItems[clamped].id)
        contentView.setSelection(ids: selection.selectedIDs, primaryIndex: clamped)
        updateBulkActions()
        if scroll {
            contentView.setSelectedIndex(clamped, scroll: true)
        }
        contentView.refreshQuickPreviewIfVisible(for: currentItems[clamped])
    }

    private func moveSelection(by delta: Int) {
        guard !currentItems.isEmpty else { return }
        let current = selectedIndex
        moveSelection(to: current + delta)
    }

    private func moveSelection(to index: Int) {
        guard !currentItems.isEmpty else { return }
        select(index: index, scroll: true)
    }

    /// Extends the selection with Shift+Arrow, keeping the existing anchor.
    private func extendSelection(by delta: Int) {
        guard !currentItems.isEmpty else { return }
        let current = selectedIndex
        let next = min(max(current + delta, 0), currentItems.count - 1)
        guard next != current else { return }
        let itemID = currentItems[next].id
        selection.handleClick(
            itemID: itemID,
            visibleIDs: currentItems.map(\.id),
            modifiers: [.shift]
        )
        selectedItemID = itemID
        contentView.setSelection(ids: selection.selectedIDs, primaryIndex: next)
        contentView.setSelectedIndex(next, scroll: true)
        updateBulkActions()
    }

    private func activate(index: Int) {
        guard !isFiltering, currentItems.indices.contains(index) else { return }
        select(index: index, scroll: true)
        onSelect?(currentItems[index])
    }

    private func activateSelected() {
        guard !isFiltering else { return }
        let index = selectedIndex
        guard index >= 0, index < currentItems.count else { return }
        onSelect?(currentItems[index])
    }

    private func selectedItem() -> ClipboardItem? {
        let index = selectedIndex
        guard index >= 0, index < currentItems.count else { return nil }
        return currentItems[index]
    }

    private func toggleQuickPreview() {
        if contentView.isQuickPreviewVisible {
            contentView.dismissQuickPreview()
        } else {
            contentView.showQuickPreview(for: selectedItem())
        }
    }

    // MARK: - Keyboard

    private func installLocalKeyMonitor() {
        guard localKeyMonitor == nil else { return }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, self.panel?.isKeyWindow == true else { return event }
            return self.handleKeyEvent(event) ? nil : event
        }
    }

    private func removeLocalKeyMonitor() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }

    private var isSearchFieldFocused: Bool {
        contentView.isSearchFieldFirstResponder(panel?.firstResponder)
    }

    /// Returns `true` when the event was consumed by the drawer.
    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if event.keyCode == 53 { // Escape
            if contentView.isQuickPreviewVisible {
                contentView.dismissQuickPreview()
                return true
            }
            // Commercial norm: the first Escape clears the search, the second
            // clears a multi-selection and only the third closes the drawer.
            if !contentView.searchText.isEmpty {
                contentView.clearSearch()
                return true
            }
            if selection.selectedCount > 1 {
                selection.clear()
                contentView.setSelection(ids: [], primaryIndex: selectedIndex)
                updateBulkActions()
                return true
            }
            hide()
            return true
        }

        if flags.contains(.command) {
            let characters = event.charactersIgnoringModifiers?.lowercased()

            if characters == "p", let id = selectedItemID, !isFiltering {
                let ids = selection.selectedIDs.isEmpty ? [id] : selection.selectedIDs
                let menu = makeAssignmentMenu(for: ids)
                let anchor = contentView.anchorRect(forItemIndex: selectedIndex)
                suppressingFocusLoss {
                    menu.popUp(
                        positioning: nil,
                        at: anchor.map { NSPoint(x: $0.midX, y: $0.maxY) } ?? NSPoint(x: 24, y: 24),
                        in: contentView
                    )
                }
                return true
            }
            if characters == "a", !isSearchFieldFocused {
                selection.selectAll(visibleIDs: currentItems.map(\.id))
                contentView.setSelection(ids: selection.selectedIDs, primaryIndex: selectedIndex)
                updateBulkActions()
                return true
            }

            if characters == "c", !flags.contains(.option), !isSearchFieldFocused {
                copySelection()
                return true
            }

            if characters == "e", !isSearchFieldFocused {
                editSelectedItem()
                return true
            }

            // Opt+Cmd+C mirrors "Copy as Plain Text" from the context menu.
            if characters == "c", flags.contains(.option), !isSearchFieldFocused {
                copySelectionAsPlainText()
                return true
            }

            if let characters,
               characters.count == 1,
               let digit = Int(characters),
               digit >= 1,
               digit <= 9 {
                activate(index: digit - 1)
                return true
            }
            return false
        }

        // Do not swallow text entry shortcuts belonging to the search field.
        if flags.contains(.control) || flags.contains(.option) {
            return false
        }

        // Shift+Left/Right extends the selection like Finder.
        if flags.contains(.shift), event.keyCode == 123 || event.keyCode == 124 {
            extendSelection(by: event.keyCode == 123 ? -1 : 1)
            return true
        }

        switch event.keyCode {
        case 123: // Left arrow
            if isSearchFieldFocused && !contentView.searchText.isEmpty { return false }
            moveSelection(by: -1)
            return true
        case 124: // Right arrow
            if isSearchFieldFocused && !contentView.searchText.isEmpty { return false }
            moveSelection(by: 1)
            return true
        case 126: // Up arrow
            moveSelection(by: -1)
            return true
        case 125: // Down arrow
            moveSelection(by: 1)
            return true
        case 115: // Home
            moveSelection(to: 0)
            return true
        case 119: // End
            moveSelection(to: currentItems.count - 1)
            return true
        case 116: // Page Up
            moveSelection(by: -Self.pageStep)
            return true
        case 121: // Page Down
            moveSelection(by: Self.pageStep)
            return true
        case 36, 76: // Return / keypad Enter
            activateSelected()
            return true
        case 49: // Space
            // While searching, a space belongs to the query unless it is empty.
            if isSearchFieldFocused && !contentView.searchText.isEmpty {
                return false
            }
            toggleQuickPreview()
            return true
        case 51, 117: // Delete / Forward Delete
            if isSearchFieldFocused { return false }
            deleteSelectionWithConfirmation()
            return true
        default:
            return forwardPrintableCharacter(event)
        }
    }

    /// Sends a printable keystroke to the search field so "type to filter" keeps
    /// working after the user selected a card with the mouse.
    private func forwardPrintableCharacter(_ event: NSEvent) -> Bool {
        guard !isSearchFieldFocused,
              let characters = event.characters,
              !characters.isEmpty,
              characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            return false
        }
        contentView.focusSearch()
        contentView.insertSearchText(characters)
        return true
    }

    /// Page step that mirrors roughly one visible row of cards.
    private static let pageStep = 5

    // MARK: - Panel

    private func ensurePanel() -> DrawerPanel {
        if let panel {
            return panel
        }

        let panel = DrawerPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isMovableByWindowBackground = true
        panel.tabbingMode = .disallowed
        panel.contentMinSize = NSSize(
            width: DrawerTheme.minimumPanelWidth,
            height: DrawerTheme.minimumPanelHeight
        )
        panel.delegate = self

        let effect = NSVisualEffectView()
        effect.material = DrawerTheme.panelMaterial
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = DrawerTheme.panelCornerRadius
        effect.layer?.maskedCorners = [
            .layerMinXMinYCorner, .layerMaxXMinYCorner,
            .layerMinXMaxYCorner, .layerMaxXMaxYCorner
        ]
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.autoresizingMask = [.width, .height]
        panel.contentView = effect

        contentView.autoresizingMask = [.width, .height]
        contentView.frame = effect.bounds
        effect.addSubview(contentView)

        // Borderless panels have no frame to grab; this overlay provides edge
        // resize handles with the familiar macOS cursors.
        let resizeHandle = DrawerResizeHandleView()
        resizeHandle.autoresizingMask = [.width, .height]
        resizeHandle.frame = effect.bounds
        resizeHandle.onResizeFinished = { [weak self] size in
            self?.storeDrawerSize(size)
        }
        effect.addSubview(resizeHandle)

        panel.onKeyDown = { [weak self] event in
            self?.handleKeyEvent(event) ?? false
        }

        self.panel = panel
        applyAppearancePreference()
        return panel
    }

    /// Applies the persisted light/dark preference to the panel.
    private func applyAppearancePreference() {
        guard let panel else { return }
        let preference = DrawerAppearancePreference.current
        if panel.appearance != preference.appearance {
            panel.appearance = preference.appearance
        }
        updatePanelChrome()
    }

    /// Re-resolves appearance-dependent chrome (the panel hairline).
    private func updatePanelChrome() {
        guard let panel, let layer = panel.contentView?.layer else { return }
        let dark = DrawerTheme.isDark(panel.effectiveAppearance)
        layer.borderColor = DrawerTheme.panelBorderColor(dark: dark).cgColor
    }

    /// Runs a menu, popover or alert without dismissing the drawer on focus loss.
    @discardableResult
    private func suppressingFocusLoss<T>(_ body: () -> T) -> T {
        menuPresentationDepth += 1
        defer { menuPresentationDepth -= 1 }
        return body()
    }

    private func layoutPanel(_ panel: DrawerPanel) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let size = DrawerTheme.drawerSize(for: visible, stored: storedDrawerSize)
        let origin = NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.minY + DrawerTheme.bottomInset
        )
        let frame = NSRect(origin: origin, size: size)
        updateResizeBounds(for: panel, visible: visible)
        panel.setFrame(frame, display: false)
        lastLaidOutFrame = frame
    }

    /// Applies the current screen's size limits to the resize handles.
    private func updateResizeBounds(for panel: DrawerPanel, visible: NSRect) {
        let minimum = NSSize(
            width: DrawerTheme.minimumPanelWidth,
            height: DrawerTheme.minimumPanelHeight
        )
        let maximum = NSSize(
            width: max(minimum.width, visible.width - DrawerTheme.panelEdgeInset * 2),
            height: max(minimum.height, visible.height - DrawerTheme.panelEdgeInset * 2)
        )
        panel.contentMaxSize = NSSize(width: visible.width, height: visible.height)
        guard let handle = panel.contentView?.subviews.compactMap({ $0 as? DrawerResizeHandleView }).first else {
            return
        }
        handle.minimumSize = minimum
        handle.maximumSize = maximum
    }

    /// Keeps a user-positioned drawer on a visible screen after display changes.
    private func clampPanelToVisibleScreen(_ panel: DrawerPanel) {
        guard let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        updateResizeBounds(for: panel, visible: visible)
        var frame = panel.frame
        frame.size.width = min(
            max(frame.width, DrawerTheme.minimumPanelWidth),
            max(DrawerTheme.minimumPanelWidth, visible.width - DrawerTheme.panelEdgeInset * 2)
        )
        frame.size.height = min(
            max(frame.height, DrawerTheme.minimumPanelHeight),
            max(DrawerTheme.minimumPanelHeight, visible.height - DrawerTheme.panelEdgeInset * 2)
        )
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        panel.setFrame(frame, display: false)
    }

    // MARK: - Drawer size persistence

    private static let sizeDefaultsKey = "Cippenheimer.drawerSize"

    /// Size the user chose by dragging the drawer edges, if any.
    private var storedDrawerSize: NSSize? {
        guard let stored = UserDefaults.standard.dictionary(forKey: Self.sizeDefaultsKey),
              let width = stored["width"] as? Double,
              let height = stored["height"] as? Double,
              width > 0, height > 0 else {
            return nil
        }
        return NSSize(width: width, height: height)
    }

    private func storeDrawerSize(_ size: NSSize) {
        UserDefaults.standard.set(
            ["width": Double(size.width), "height": Double(size.height)],
            forKey: Self.sizeDefaultsKey
        )
    }

    @objc private func screenParametersDidChange() {
        guard isVisible, let panel else { return }
        // Keep a frame the user moved away from the default bottom anchor.
        if panel.frame == .zero || panel.frame == lastLaidOutFrame {
            layoutPanel(panel)
        } else {
            clampPanelToVisibleScreen(panel)
        }
        if let effect = panel.contentView {
            contentView.frame = effect.bounds
            contentView.needsLayout = true
        }
    }
}

// MARK: - Focus loss

extension DrawerController: NSWindowDelegate {
    /// Dismisses the drawer when the user clicks another application, matching the
    /// behavior of commercial clipboard overlays.
    ///
    /// Menus, popovers and modal alerts temporarily take key status away from the
    /// panel; dismissing in those cases would close the drawer mid-interaction.
    func windowDidResignKey(_ notification: Notification) {
        guard isVisible, menuPresentationDepth == 0 else { return }
        guard NSApp.modalWindow == nil else { return }
        guard tagPopover?.isShown != true else { return }
        guard !contentView.isQuickPreviewVisible else { return }
        hide(restoringPreviousApplication: false)
    }
}
