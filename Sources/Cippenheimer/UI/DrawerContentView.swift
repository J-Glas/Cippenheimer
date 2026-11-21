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
    /// Called when the effective appearance (light/dark) changes.
    var onAppearanceChanged: (() -> Void)?

    private let tabScrollView = NSScrollView()
    private let tabStack = NSStackView()
    private let addButton = NSButton()
    private let manageButton = NSButton()
    private let layoutButton = NSButton()
    private let closeButton = TrafficLightCloseButton()
    private let searchField = NSSearchField()
    private let historyScroll = NSScrollView()
    private let collection = NSCollectionView()
    private let historyLayout = HistoryCollectionLayout()
    private lazy var historySource = NSCollectionViewDiffableDataSource<Int, UUID>(collectionView: collection) {
        [weak self] collection, path, id in
        guard let self, self.items.indices.contains(path.item), self.items[path.item].id == id else { return nil }
        return self.makeCell(in: collection, at: path)
    }
    private var displayedIDs: [UUID] = []
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let emptyIcon = NSImageView()
    private let quickPreview = QuickPreviewView()
    private let dragHandle = DrawerDragHandleView()

    private(set) var filterBar: ClipboardFilterBarView?
    private(set) var bulkActionBar: BulkActionBarView?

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
        setupCollection()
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }

    /// Let the borderless drawer be dragged from empty top-bar/background areas.
    override var mouseDownCanMoveWindow: Bool { true }

    var searchText: String { searchField.stringValue }

    var isQuickPreviewVisible: Bool { quickPreview.isShowing }

    /// Current card presentation. The controller restores and persists this value.
    var layoutMode: DrawerLayoutMode = .grid {
        didSet {
            guard oldValue != layoutMode else { return }
            historyLayout.mode = layoutMode
            collection.reloadData()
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

    private func setupCollection() {
        collection.collectionViewLayout = historyLayout
        _ = historySource
        collection.isSelectable = false
        collection.backgroundColors = [.clear]
        collection.register(DrawerCollectionItem.self, forItemWithIdentifier: .init("History"))
        historyScroll.documentView = collection
        historyScroll.drawsBackground = false
        historyScroll.borderType = .noBorder
        historyScroll.autohidesScrollers = true
        historyScroll.scrollerStyle = .overlay
        addSubview(historyScroll)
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

        emptyIcon.imageScaling = .scaleProportionallyDown
        emptyIcon.contentTintColor = .tertiaryLabelColor
        emptyIcon.isHidden = true
        addSubview(emptyIcon)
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
        let previousItems = self.items
        self.items = items
        self.selectedIndex = selectedIndex
        if selectedIDs.isEmpty {
            if selectedIndex >= 0, selectedIndex < items.count {
                self.selectedIDs = [items[selectedIndex].id]
            } else {
                self.selectedIDs = []
            }
        } else {
            self.selectedIDs = selectedIDs
        }
        let ids = items.map(\.id)
        let visible = collection.visibleItems().compactMap { cell -> (UUID, Int)? in
            guard let path = collection.indexPath(for: cell), previousItems.indices.contains(path.item) else { return nil }
            return (previousItems[path.item].id, path.item)
        }
        var visibleChanges: [UUID] = []
        if !visible.isEmpty {
            let oldPositions = Dictionary(visible, uniquingKeysWith: { first, _ in first })
            for (newPosition, id) in ids.enumerated() {
                guard let oldPosition = oldPositions[id] else { continue }
                if oldPosition != newPosition || previousItems[oldPosition] != items[newPosition] {
                    visibleChanges.append(id)
                }
            }
        }
        if displayedIDs != ids || !visibleChanges.isEmpty {
            var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
            snapshot.appendSections([0])
            snapshot.appendItems(ids)
            snapshot.reloadItems(visibleChanges)
            historySource.apply(snapshot, animatingDifferences: false)
            displayedIDs = ids
        }
        setSelection(ids: self.selectedIDs, primaryIndex: selectedIndex)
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
        for case let cell as DrawerCollectionItem in collection.visibleItems() {
            cell.setSelected(ids.contains(cell.itemID))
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

    /// Appends typed characters to the search query (type-to-filter).
    func insertSearchText(_ text: String) {
        searchField.stringValue += text
        lastQuery = searchField.stringValue
        if let editor = searchField.currentEditor() {
            editor.moveToEndOfDocument(nil)
        }
        onQueryChanged?(searchField.stringValue)
    }

    /// Frame of the item at `index` in this view's coordinates, or `nil` when it
    /// has no layout attributes yet. Used to anchor popups to the selection.
    /// Updates an open quick preview while the selection moves.
    func refreshQuickPreviewIfVisible(for item: ClipboardItem) {
        quickPreview.update(item: item)
    }

    func anchorRect(forItemIndex index: Int) -> NSRect? {
        guard index >= 0, index < items.count else { return nil }
        let path = IndexPath(item: index, section: 0)
        guard let attributes = collection.layoutAttributesForItem(at: path) else { return nil }
        return collection.convert(attributes.frame, to: self)
    }

    func setSearchText(_ text: String) {
        guard searchField.stringValue != text else { return }
        searchField.stringValue = text
        lastQuery = text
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

    private func dragItems(for index: Int) -> [ClipboardItem] {
        guard index >= 0, index < items.count else { return [] }
        let item = items[index]
        if selectedIDs.count > 1, selectedIDs.contains(item.id) {
            return items.filter { selectedIDs.contains($0.id) }
        }
        return [item]
    }

    private func updateEmptyState() {
        let isEmpty = items.isEmpty
        historyScroll.isHidden = isEmpty
        emptyLabel.isHidden = !isEmpty
        emptyIcon.isHidden = !isEmpty
        guard isEmpty else { return }

        let hasQuery = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let symbol: String
        if hasQuery {
            emptyLabel.stringValue = L10n.tr(L10nKey.noMatchingItems)
            symbol = "magnifyingglass"
        } else if activePinboardID != nil {
            emptyLabel.stringValue = L10n.tr(L10nKey.emptyPinboard)
            symbol = "pin"
        } else {
            emptyLabel.stringValue = L10n.tr(L10nKey.emptyHistory)
            symbol = "doc.on.clipboard"
        }
        emptyIcon.image = DrawerTheme.symbol(symbol, size: 34, weight: .regular)
    }

    private func scrollSelectionIntoView() {
        guard items.indices.contains(selectedIndex) else { return }
        let path = IndexPath(item: selectedIndex, section: 0)
        collection.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge.union(.nearestVerticalEdge))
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
        historyScroll.frame = NSRect(x: margin, y: contentY, width: max(0, width - margin * 2), height: contentHeight)
        layoutHistory()

        emptyLabel.frame = NSRect(
            x: margin + 20,
            y: historyScroll.frame.midY - 24,
            width: max(0, width - (margin + 20) * 2),
            height: 48
        )
        emptyIcon.frame = NSRect(
            x: (width - 34) / 2,
            y: emptyLabel.frame.minY - 44,
            width: 34,
            height: 34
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

    private func layoutHistory() {
        let size = historyScroll.contentSize
        guard size.width > 0, size.height > 0 else { return }
        let grid = layoutMode == .grid
        historyScroll.hasHorizontalScroller = grid
        historyScroll.hasVerticalScroller = !grid
        historyLayout.viewport = size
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

private extension DrawerContentView {
    func makeCell(in collectionView: NSCollectionView, at path: IndexPath) -> NSCollectionViewItem {
        let cell = collectionView.makeItem(withIdentifier: .init("History"), for: path) as! DrawerCollectionItem
        let item = items[path.item]
        let surface = cell.surface(for: layoutMode)
        surface.onClick = { [weak self] index, count in
            let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
            self?.onCardClicked?(index, count, flags)
        }
        surface.onActivate = { [weak self] in self?.onCardActivated?($0) }
        surface.onContextMenu = { [weak self] in self?.onCardContextMenu?($0, $1) }
        surface.itemsForDrag = { [weak self, weak surface] in
            guard let self, let surface else { return [] }
            return self.dragItems(for: surface.index)
        }
        cell.itemID = item.id
        surface.configure(with: item, index: path.item, isSelected: selectedIDs.contains(item.id))
        AccessibilityConfigurator.configureDrawer(root: surface)
        return cell
    }
}

private protocol DrawerItemSurface: NSView {
    var index: Int { get }
    var onClick: ((Int, Int) -> Void)? { get set }
    var onActivate: ((Int) -> Void)? { get set }
    var onContextMenu: ((Int, NSEvent) -> Void)? { get set }
    var itemsForDrag: (() -> [ClipboardItem])? { get set }
    func configure(with item: ClipboardItem, index: Int, isSelected: Bool)
    func setSelected(_ selected: Bool)
}

extension DrawerCardView: DrawerItemSurface {}
extension DrawerListRowView: DrawerItemSurface {}

private final class DrawerCollectionItem: NSCollectionViewItem {
    var itemID = UUID()
    private var mode: DrawerLayoutMode?
    private var currentSurface: (any DrawerItemSurface)?

    override func loadView() { view = NSView() }

    func surface(for mode: DrawerLayoutMode) -> any DrawerItemSurface {
        if self.mode == mode, let currentSurface { return currentSurface }
        currentSurface?.removeFromSuperview()
        let surface: any DrawerItemSurface = mode == .grid ? DrawerCardView() : DrawerListRowView()
        surface.frame = view.bounds
        surface.autoresizingMask = [.width, .height]
        view.addSubview(surface)
        currentSurface = surface
        self.mode = mode
        return surface
    }

    func setSelected(_ selected: Bool) { currentSurface?.setSelected(selected) }
}

/// Fixed-size cards and rows permit constant-time geometry and viewport-only layout attributes.
private final class HistoryCollectionLayout: NSCollectionViewLayout {
    var mode: DrawerLayoutMode = .grid {
        didSet { if mode != oldValue { invalidateLayout() } }
    }
    var viewport = NSSize.zero {
        didSet { if viewport != oldValue { invalidateLayout() } }
    }

    private var count: Int {
        guard let collectionView, collectionView.numberOfSections > 0 else { return 0 }
        return collectionView.numberOfItems(inSection: 0)
    }

    private var stride: CGFloat {
        mode == .grid
            ? DrawerTheme.cardWidth + DrawerTheme.cardSpacing
            : DrawerTheme.listRowHeight + DrawerTheme.listRowSpacing
    }

    override var collectionViewContentSize: NSSize {
        let extent = CGFloat(count) * stride
        if mode == .grid {
            return NSSize(width: max(viewport.width, 8 + extent - DrawerTheme.cardSpacing), height: max(1, viewport.height))
        }
        return NSSize(width: max(1, viewport.width), height: max(viewport.height, DrawerTheme.listInset * 2 + extent - DrawerTheme.listRowSpacing))
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        let grid = mode == .grid
        let inset: CGFloat = grid ? 4 : DrawerTheme.listInset
        let limit = CGFloat(count)
        let first = floor(((grid ? rect.minX : rect.minY) - inset) / stride)
        let last = ceil(((grid ? rect.maxX : rect.maxY) - inset) / stride) + 1
        let start = Int(min(limit, max(0, first)))
        let end = Int(min(limit, max(0, last)))
        guard start < end else { return [] }
        return (start..<end).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
    }

    override func layoutAttributesForItem(at path: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard path.section == 0, path.item >= 0, path.item < count else { return nil }
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: path)
        let offset = CGFloat(path.item) * stride
        if mode == .grid {
            let height = min(DrawerTheme.cardHeight, viewport.height)
            attributes.frame = NSRect(x: 4 + offset, y: floor((viewport.height - height) / 2),
                                      width: DrawerTheme.cardWidth, height: height)
        } else {
            let inset = DrawerTheme.listInset
            attributes.frame = NSRect(x: inset, y: inset + offset, width: max(1, viewport.width - 2 * inset),
                                      height: DrawerTheme.listRowHeight)
        }
        return attributes
    }
}
