import AppKit
import QuartzCore

/// The complete drawer content: pinboard tabs, search, card list and quick preview.
final class DrawerContentView: NSView {
    var onPinboardSelected: ((UUID?) -> Void)?
    var onAddPinboard: (() -> Void)?
    var onManagePinboards: ((NSView) -> Void)?
    var onPinboardContextMenu: ((UUID?, NSView, NSEvent) -> Void)?
    var onQueryChanged: ((String) -> Void)?
    var onCardClicked: ((Int, Int, NSEvent.ModifierFlags) -> Void)?
    var onCardActivated: ((Int) -> Void)?
    var onCardContextMenu: ((Int, NSEvent) -> Void)?
    var onLayoutModeChanged: ((DrawerLayoutMode) -> Void)?
    var onCloseRequested: (() -> Void)?

    private let tabScrollView = NSScrollView()
    private let tabStack = NSStackView()
    private let addButton = NSButton()
    private let manageButton = NSButton()
    private let layoutButton = NSButton()
    private let closeButton = TrafficLightCloseButton()
    private let searchField = NSSearchField()
    private let cardScrollView = NSScrollView()
    private let cardStack = NSStackView()
    private let listScrollView = NSScrollView()
    private let listDocumentView = FlippedView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let quickPreview = QuickPreviewView()
    private let dragHandle = DrawerDragHandleView()

    private(set) var filterBar: ClipboardFilterBarView?
    private(set) var bulkActionBar: BulkActionBarView?

    private var cards: [DrawerCardView] = []
    private var rows: [DrawerListRowView] = []
    private var items: [ClipboardItem] = []
    private var selectedIndex = -1
    private var selectedIDs: Set<UUID> = []
    private var activePinboardID: UUID?
    private var lastTabState: [TabState] = []
    private var lastQuery = ""

    private struct TabState: Equatable {
        let id: UUID?
        let name: String
        let colorHex: String
        let selected: Bool
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupTabs()
        setupSearch()
        setupCloseButton()
        setupCards()
        setupList()
        setupLayoutButton()
        setupEmptyState()
        setupQuickPreview()
        setupDragHandle()
        updateLayoutButton()
        needsLayout = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    /// Let the borderless drawer be dragged from empty top-bar/background areas.
    override var mouseDownCanMoveWindow: Bool { true }

    var searchText: String { searchField.stringValue }

    var isQuickPreviewVisible: Bool { quickPreview.isShowing }

    /// Current card presentation. The controller restores and persists this value.
    var layoutMode: DrawerLayoutMode = .grid {
        didSet {
            guard oldValue != layoutMode else { return }
            updateLayoutButton()
            updateEmptyState()
            needsLayout = true
            layoutSubtreeIfNeeded()
            scrollSelectionIntoView()
        }
    }

    // MARK: - Setup

    private func setupTabs() {
        tabStack.orientation = .horizontal
        tabStack.alignment = .centerY
        tabStack.distribution = .gravityAreas
        tabStack.spacing = 6
        tabStack.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)

        tabScrollView.documentView = tabStack
        tabScrollView.drawsBackground = false
        tabScrollView.borderType = .noBorder
        tabScrollView.hasHorizontalScroller = false
        tabScrollView.hasVerticalScroller = false
        tabScrollView.autohidesScrollers = true
        tabScrollView.horizontalScrollElasticity = .allowed
        tabScrollView.verticalScrollElasticity = .none

        addButton.image = DrawerTheme.symbol("plus", size: 12, weight: .semibold)
        addButton.isBordered = false
        addButton.bezelStyle = .inline
        addButton.imageScaling = .scaleProportionallyDown
        addButton.contentTintColor = .secondaryLabelColor
        addButton.target = self
        addButton.action = #selector(addButtonPressed)
        addButton.toolTip = L10n.tr(L10nKey.createPinboard)

        manageButton.image = DrawerTheme.symbol("ellipsis.circle", size: 13, weight: .semibold)
        manageButton.isBordered = false
        manageButton.bezelStyle = .inline
        manageButton.imageScaling = .scaleProportionallyDown
        manageButton.contentTintColor = .secondaryLabelColor
        manageButton.target = self
        manageButton.action = #selector(manageButtonPressed)
        manageButton.toolTip = L10n.tr(L10nKey.pinboardActions)

        addSubview(tabScrollView)
        addSubview(addButton)
        addSubview(manageButton)
    }

    private func setupSearch() {
        searchField.placeholderString = L10n.tr(L10nKey.searchClipboard)
        searchField.font = .systemFont(ofSize: 12)
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchFieldAction)
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        addSubview(searchField)
    }

    private func setupCloseButton() {
        closeButton.target = self
        closeButton.action = #selector(closeButtonPressed)
        closeButton.toolTip = L10n.tr(L10nKey.closeDrawer)
        closeButton.setAccessibilityLabel(L10n.tr(L10nKey.closeDrawer))
        closeButton.setAccessibilityHelp(L10n.tr(L10nKey.closeDrawerHelp))
        closeButton.translatesAutoresizingMaskIntoConstraints = true
        addSubview(closeButton)
    }

    private func setupCards() {
        cardStack.orientation = .horizontal
        cardStack.alignment = .centerY
        cardStack.distribution = .gravityAreas
        cardStack.spacing = DrawerTheme.cardSpacing
        cardStack.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)

        cardScrollView.documentView = cardStack
        cardScrollView.drawsBackground = false
        cardScrollView.borderType = .noBorder
        cardScrollView.hasHorizontalScroller = true
        cardScrollView.hasVerticalScroller = false
        cardScrollView.autohidesScrollers = true
        cardScrollView.scrollerStyle = .overlay
        cardScrollView.horizontalScrollElasticity = .allowed
        cardScrollView.verticalScrollElasticity = .none
        addSubview(cardScrollView)
    }

    private func setupList() {
        listDocumentView.wantsLayer = false
        listScrollView.documentView = listDocumentView
        listScrollView.drawsBackground = false
        listScrollView.borderType = .noBorder
        listScrollView.hasVerticalScroller = true
        listScrollView.hasHorizontalScroller = false
        listScrollView.autohidesScrollers = true
        listScrollView.scrollerStyle = .overlay
        listScrollView.verticalScrollElasticity = .allowed
        listScrollView.horizontalScrollElasticity = .none
        listScrollView.isHidden = true
        addSubview(listScrollView)
    }

    private func setupLayoutButton() {
        layoutButton.isBordered = false
        layoutButton.bezelStyle = .inline
        layoutButton.imageScaling = .scaleProportionallyDown
        layoutButton.contentTintColor = .secondaryLabelColor
        layoutButton.target = self
        layoutButton.action = #selector(layoutButtonPressed)
        addSubview(layoutButton)
    }

    private func setupEmptyState() {
        emptyLabel.font = .systemFont(ofSize: 12, weight: .medium)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.maximumNumberOfLines = 2
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.isHidden = true
        addSubview(emptyLabel)
    }

    private func setupDragHandle() {
        addSubview(dragHandle)
    }

    private func setupQuickPreview() {
        quickPreview.onDismiss = { [weak self] in
            self?.quickPreview.dismiss()
        }
        addSubview(quickPreview)
    }

    // MARK: - Content

    func reload(
        pinboards: [Pinboard],
        activePinboardID: UUID?,
        items: [ClipboardItem],
        selectedIndex: Int,
        selectedIDs: Set<UUID> = []
    ) {
        self.activePinboardID = activePinboardID
        rebuildTabsIfNeeded(pinboards: pinboards, activePinboardID: activePinboardID)
        self.items = items
        self.selectedIndex = selectedIndex
        if selectedIDs.isEmpty {
            if selectedIndex >= 0, selectedIndex < items.count {
                self.selectedIDs = [items[selectedIndex].id]
            } else {
                self.selectedIDs = []
            }
        } else {
            self.selectedIDs = selectedIDs.intersection(Set(items.map(\.id)))
        }
        rebuildCards()
        rebuildRows()
        updateEmptyState()
        if quickPreview.isShowing {
            quickPreview.dismiss()
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        scrollSelectionIntoView()
        AccessibilityConfigurator.configureDrawer(root: self)
    }

    func setSelectedIndex(_ index: Int, scroll: Bool) {
        let ids: Set<UUID>
        if index >= 0, index < items.count {
            ids = [items[index].id]
        } else {
            ids = []
        }
        setSelection(ids: ids, primaryIndex: index)
        if scroll {
            scrollSelectionIntoView()
        }
    }

    /// Applies multi-selection highlighting while keeping a primary index for
    /// keyboard activation and quick preview.
    func setSelection(ids: Set<UUID>, primaryIndex: Int) {
        selectedIDs = ids
        selectedIndex = primaryIndex
        for (index, card) in cards.enumerated() {
            guard index < items.count else { continue }
            card.setSelected(ids.contains(items[index].id))
        }
        for (index, row) in rows.enumerated() {
            guard index < items.count else { continue }
            row.setSelected(ids.contains(items[index].id))
        }
    }

    func installFilterBar(_ bar: ClipboardFilterBarView) {
        filterBar?.removeFromSuperview()
        filterBar = bar
        bar.translatesAutoresizingMaskIntoConstraints = true
        addSubview(bar)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func installBulkActionBar(_ bar: BulkActionBarView) {
        bulkActionBar?.removeFromSuperview()
        bulkActionBar = bar
        bar.translatesAutoresizingMaskIntoConstraints = true
        bar.isHidden = true
        addSubview(bar)
        needsLayout = true
    }

    func setBulkActionsVisible(_ visible: Bool) {
        bulkActionBar?.isHidden = !visible
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func focusSearch() {
        guard let window else { return }
        window.makeFirstResponder(searchField)
    }

    /// Clears the live search query and notifies the controller.
    func clearSearch() {
        guard !searchField.stringValue.isEmpty else { return }
        searchField.stringValue = ""
        lastQuery = ""
        onQueryChanged?("")
    }

    /// Returns `true` when the search field (or its field editor) is the first responder.
    func isSearchFieldFirstResponder(_ responder: NSResponder?) -> Bool {
        guard let responder else { return false }
        if responder === searchField {
            return true
        }
        if let editor = responder as? NSTextView, editor.delegate === searchField {
            return true
        }
        return false
    }

    func showQuickPreview(for item: ClipboardItem?) {
        guard let item else { return }
        quickPreview.show(item: item)
    }

    func dismissQuickPreview() {
        quickPreview.dismiss()
    }

    // MARK: - Tabs

    private func rebuildTabsIfNeeded(pinboards: [Pinboard], activePinboardID: UUID?) {
        var state: [TabState] = [
            TabState(id: nil, name: L10n.tr(L10nKey.allPinboard), colorHex: "#6C7BFF", selected: activePinboardID == nil)
        ]
        for pinboard in pinboards {
            state.append(TabState(
                id: pinboard.id,
                name: pinboard.name,
                colorHex: pinboard.colorHex,
                selected: pinboard.id == activePinboardID
            ))
        }
        guard state != lastTabState else { return }
        lastTabState = state

        for view in tabStack.arrangedSubviews {
            tabStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        for entry in state {
            let color = entry.id == nil
                ? NSColor.controlAccentColor
                : HexColor.nsColor(entry.colorHex)
            let tab = PinboardTabView(title: entry.name, color: color, pinboardID: entry.id)
            tab.isSelectedTab = entry.selected
            tab.onClick = { [weak self] id in
                self?.onPinboardSelected?(id)
            }
            tab.onContextMenu = { [weak self] id, view, event in
                self?.onPinboardContextMenu?(id, view, event)
            }
            tab.translatesAutoresizingMaskIntoConstraints = false
            tab.heightAnchor.constraint(equalToConstant: DrawerTheme.tabHeight).isActive = true
            tabStack.addArrangedSubview(tab)
        }
        tabStack.needsLayout = true
        needsLayout = true
    }

    // MARK: - Cards

    private func rebuildCards() {
        while cards.count > items.count {
            let card = cards.removeLast()
            cardStack.removeArrangedSubview(card)
            card.removeFromSuperview()
        }
        while cards.count < items.count {
            let card = DrawerCardView()
            card.translatesAutoresizingMaskIntoConstraints = false
            card.widthAnchor.constraint(equalToConstant: DrawerTheme.cardWidth).isActive = true
            card.heightAnchor.constraint(equalToConstant: DrawerTheme.cardHeight).isActive = true
            card.onClick = { [weak self] index, clickCount in
                let modifiers = NSApp.currentEvent?.modifierFlags
                    .intersection(.deviceIndependentFlagsMask) ?? []
                self?.onCardClicked?(index, clickCount, modifiers)
            }
            card.onContextMenu = { [weak self] index, event in
                self?.onCardContextMenu?(index, event)
            }
            card.itemsForDrag = { [weak self, weak card] in
                guard let self, let card else { return [] }
                return self.dragItems(for: card.index)
            }
            card.onActivate = { [weak self] index in
                self?.onCardActivated?(index)
            }
            cards.append(card)
            cardStack.addArrangedSubview(card)
        }
        for (index, card) in cards.enumerated() {
            let isSelected = index < items.count && selectedIDs.contains(items[index].id)
            card.configure(with: items[index], index: index, isSelected: isSelected)
        }
        cardStack.needsLayout = true
    }

    private func dragItems(for index: Int) -> [ClipboardItem] {
        guard index >= 0, index < items.count else { return [] }
        let item = items[index]
        if selectedIDs.count > 1, selectedIDs.contains(item.id) {
            return items.filter { selectedIDs.contains($0.id) }
        }
        return [item]
    }

    private func rebuildRows() {
        while rows.count > items.count {
            let row = rows.removeLast()
            row.removeFromSuperview()
        }
        while rows.count < items.count {
            let row = DrawerListRowView()
            row.onClick = { [weak self] index, clickCount in
                let modifiers = NSApp.currentEvent?.modifierFlags
                    .intersection(.deviceIndependentFlagsMask) ?? []
                self?.onCardClicked?(index, clickCount, modifiers)
            }
            row.onContextMenu = { [weak self] index, event in
                self?.onCardContextMenu?(index, event)
            }
            row.itemsForDrag = { [weak self, weak row] in
                guard let self, let row else { return [] }
                return self.dragItems(for: row.index)
            }
            row.onActivate = { [weak self] index in
                self?.onCardActivated?(index)
            }
            rows.append(row)
            listDocumentView.addSubview(row)
        }
        for (index, row) in rows.enumerated() {
            let isSelected = index < items.count && selectedIDs.contains(items[index].id)
            row.configure(with: items[index], index: index, isSelected: isSelected)
        }
    }

    private func updateEmptyState() {
        let isEmpty = items.isEmpty
        cardScrollView.isHidden = isEmpty || layoutMode != .grid
        listScrollView.isHidden = isEmpty || layoutMode != .list
        emptyLabel.isHidden = !isEmpty
        guard isEmpty else { return }

        let hasQuery = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasQuery {
            emptyLabel.stringValue = L10n.tr(L10nKey.noMatchingItems)
        } else if activePinboardID != nil {
            emptyLabel.stringValue = L10n.tr(L10nKey.emptyPinboard)
        } else {
            emptyLabel.stringValue = L10n.tr(L10nKey.emptyHistory)
        }
    }

    private func scrollSelectionIntoView() {
        guard selectedIndex >= 0 else { return }
        layoutSubtreeIfNeeded()

        switch layoutMode {
        case .grid:
            guard selectedIndex < cards.count else { return }
            let card = cards[selectedIndex]
            card.scrollToVisible(card.bounds)
        case .list:
            guard selectedIndex < rows.count else { return }
            let row = rows[selectedIndex]
            row.scrollToVisible(row.bounds)
        }
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height
        let margin = DrawerTheme.contentMargin
        let topY = DrawerTheme.topRowY
        let topHeight = DrawerTheme.topRowHeight

        let closeSize: CGFloat = 14
        closeButton.frame = NSRect(
            x: margin,
            y: topY + (topHeight - closeSize) / 2,
            width: closeSize,
            height: closeSize
        )

        let searchWidth = min(240, max(170, width * 0.22))
        searchField.frame = NSRect(
            x: max(margin, width - margin - searchWidth),
            y: topY + 1,
            width: searchWidth,
            height: 28
        )

        addButton.frame = NSRect(x: searchField.frame.minX - 32, y: topY + 2, width: 26, height: 26)
        manageButton.frame = NSRect(x: addButton.frame.minX - 30, y: topY + 2, width: 26, height: 26)
        layoutButton.frame = NSRect(x: manageButton.frame.minX - 30, y: topY + 2, width: 26, height: 26)

        let tabsX = closeButton.frame.maxX + 10
        let tabsWidth = max(0, layoutButton.frame.minX - 10 - tabsX)
        tabScrollView.frame = NSRect(x: tabsX, y: topY, width: tabsWidth, height: topHeight)
        layoutTabs()

        var contentY = topY + topHeight + 10
        if let filterBar {
            filterBar.frame = NSRect(
                x: margin,
                y: contentY,
                width: max(0, width - margin * 2),
                height: 28
            )
            contentY = filterBar.frame.maxY + 6
        }
        if let bulkActionBar, !bulkActionBar.isHidden {
            bulkActionBar.frame = NSRect(
                x: margin,
                y: contentY,
                width: max(0, width - margin * 2),
                height: 36
            )
            contentY = bulkActionBar.frame.maxY + 6
        }

        let contentHeight = max(0, height - contentY - 14)
        cardScrollView.frame = NSRect(x: margin, y: contentY, width: max(0, width - margin * 2), height: contentHeight)
        layoutCards()
        listScrollView.frame = cardScrollView.frame
        layoutList()

        emptyLabel.frame = NSRect(
            x: margin + 20,
            y: cardScrollView.frame.midY - 24,
            width: max(0, width - (margin + 20) * 2),
            height: 48
        )

        dragHandle.frame = NSRect(x: 0, y: 0, width: width, height: 10)
        quickPreview.frame = bounds
    }

    private func layoutTabs() {
        let visible = tabScrollView.contentSize
        tabStack.layoutSubtreeIfNeeded()
        let fitting = tabStack.fittingSize
        tabStack.frame = NSRect(
            x: 0,
            y: 0,
            width: max(visible.width, fitting.width),
            height: max(visible.height, DrawerTheme.tabHeight)
        )
        tabStack.layoutSubtreeIfNeeded()
    }

    private func layoutCards() {
        guard !items.isEmpty else {
            cardStack.frame = NSRect(origin: .zero, size: cardScrollView.contentSize)
            return
        }
        let visible = cardScrollView.contentSize
        let count = CGFloat(items.count)
        let contentWidth = count * DrawerTheme.cardWidth
            + max(0, count - 1) * DrawerTheme.cardSpacing
            + 8
        cardStack.frame = NSRect(
            x: 0,
            y: 0,
            width: max(visible.width, contentWidth),
            height: max(visible.height, DrawerTheme.cardHeight)
        )
        cardStack.layoutSubtreeIfNeeded()
    }

    private func layoutList() {
        let visible = listScrollView.contentSize
        guard !items.isEmpty else {
            listDocumentView.frame = NSRect(origin: .zero, size: visible)
            return
        }

        let inset = DrawerTheme.listInset
        let rowHeight = DrawerTheme.listRowHeight
        let spacing = DrawerTheme.listRowSpacing
        let rowsHeight = CGFloat(rows.count) * rowHeight
            + CGFloat(max(0, rows.count - 1)) * spacing
        let contentHeight = inset * 2 + rowsHeight
        listDocumentView.frame = NSRect(
            x: 0,
            y: 0,
            width: max(visible.width, 1),
            height: max(visible.height, contentHeight)
        )

        for (index, row) in rows.enumerated() {
            row.frame = NSRect(
                x: inset,
                y: inset + CGFloat(index) * (rowHeight + spacing),
                width: max(0, visible.width - inset * 2),
                height: rowHeight
            )
        }
    }

    private func updateLayoutButton() {
        layoutButton.image = DrawerTheme.symbol(
            layoutMode.toggleSymbolName,
            size: 13,
            weight: .semibold
        )
        layoutButton.toolTip = layoutMode.toggleToolTip
    }

    // MARK: - Actions

    @objc private func addButtonPressed() {
        onAddPinboard?()
    }

    @objc private func manageButtonPressed() {
        onManagePinboards?(manageButton)
    }

    @objc private func closeButtonPressed() {
        onCloseRequested?()
    }

    @objc private func layoutButtonPressed() {
        layoutMode = layoutMode == .grid ? .list : .grid
        onLayoutModeChanged?(layoutMode)
    }

    @objc private func searchFieldAction() {
        emitQueryIfNeeded()
    }

    private func emitQueryIfNeeded() {
        let query = searchField.stringValue
        guard query != lastQuery else { return }
        lastQuery = query
        onQueryChanged?(query)
    }
}

extension DrawerContentView: NSSearchFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSSearchField) === searchField else { return }
        emitQueryIfNeeded()
    }
}
