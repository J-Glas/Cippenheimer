import AppKit
import QuartzCore

/// The preview area inside a clipboard card.
private final class CardPreviewView: FlippedView {
    private enum Mode {
        case text
        case image
        case color
        case url
        case file
    }

    private let textLabel = NSTextField(wrappingLabelWithString: "")
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let imageView = NSImageView()
    private let iconView = NSImageView()
    private let swatch = ColorSwatchView()

    private var mode: Mode = .text
    private var currentThumbnailID: UUID?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        textLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        textLabel.textColor = .labelColor
        textLabel.maximumNumberOfLines = 7
        textLabel.lineBreakMode = .byWordWrapping

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.maximumNumberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail

        detailLabel.font = .systemFont(ofSize: 10, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.maximumNumberOfLines = 1
        detailLabel.lineBreakMode = .byTruncatingTail

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 8
        imageView.layer?.masksToBounds = true
        imageView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.08).cgColor

        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = .secondaryLabelColor

        addSubview(textLabel)
        addSubview(titleLabel)
        addSubview(detailLabel)
        addSubview(imageView)
        addSubview(iconView)
        addSubview(swatch)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with item: ClipboardItem) {
        titleLabel.alignment = .left
        detailLabel.alignment = .left
        textLabel.isHidden = true
        titleLabel.isHidden = true
        detailLabel.isHidden = true
        imageView.isHidden = true
        iconView.isHidden = true
        swatch.isHidden = true
        currentThumbnailID = item.id

        switch item.kind {
        case .image:
            mode = .image
            imageView.isHidden = false
            imageView.image = nil
            let thumbnailSize = NSSize(width: 172, height: 150)
            if let cached = ThumbnailCache.shared.cachedThumbnail(for: item, size: thumbnailSize) {
                imageView.image = cached
            } else {
                ThumbnailCache.shared.thumbnail(for: item, size: thumbnailSize) { [weak self] image in
                    guard let self,
                          self.currentThumbnailID == item.id,
                          let image else {
                        return
                    }
                    self.imageView.image = image
                }
            }
            detailLabel.stringValue = DrawerTheme.byteCount(item.byteSize)
            detailLabel.isHidden = false
        case .color:
            mode = .color
            swatch.isHidden = false
            swatch.color = HexColor.nsColor(item.colorHex ?? "#6C7BFF")
            detailLabel.stringValue = item.colorHex ?? L10n.tr(L10nKey.colorType)
            detailLabel.alignment = .center
            detailLabel.isHidden = false
        case .url:
            mode = .url
            iconView.isHidden = false
            if let faviconData = item.faviconData, let favicon = NSImage(data: faviconData) {
                iconView.image = favicon
                iconView.contentTintColor = nil
            } else {
                iconView.image = DrawerTheme.symbol("link", size: 20, weight: .semibold)
                iconView.contentTintColor = .secondaryLabelColor
            }
            titleLabel.stringValue = item.urlTitle?.isEmpty == false ? item.urlTitle! : (item.urlString ?? L10n.tr(L10nKey.linkType))
            titleLabel.isHidden = false
            detailLabel.stringValue = item.urlString ?? ""
            detailLabel.alignment = .left
            detailLabel.isHidden = false
        case .file:
            mode = .file
            iconView.isHidden = false
            if let path = item.filePaths.first {
                iconView.image = NSWorkspace.shared.icon(forFile: path)
            } else {
                iconView.image = DrawerTheme.symbol("doc.fill", size: 34, weight: .regular)
            }
            iconView.contentTintColor = nil
            let name = item.filePaths.count == 1
                ? ((item.filePaths.first as NSString?)?.lastPathComponent ?? L10n.tr(L10nKey.fileType))
                : L10n.format("%d files", item.filePaths.count)
            titleLabel.stringValue = name
            titleLabel.alignment = .center
            titleLabel.isHidden = false
            detailLabel.stringValue = item.filePaths.first ?? ""
            detailLabel.alignment = .center
            detailLabel.isHidden = false
        case .text, .richText, .html:
            mode = .text
            let value = item.text ?? item.previewText
            textLabel.stringValue = String(value.prefix(1200))
            textLabel.isHidden = false
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let bounds = self.bounds

        switch mode {
        case .text:
            textLabel.frame = bounds
        case .image:
            let imageHeight = max(0, bounds.height - 20)
            imageView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: imageHeight)
            detailLabel.frame = NSRect(x: 0, y: imageHeight + 4, width: bounds.width, height: 14)
        case .color:
            let side = min(92, min(bounds.width, bounds.height - 22))
            swatch.frame = NSRect(x: (bounds.width - side) / 2, y: 0, width: side, height: side)
            detailLabel.frame = NSRect(x: 0, y: side + 8, width: bounds.width, height: 14)
        case .url:
            iconView.frame = NSRect(x: 0, y: 0, width: 26, height: 26)
            titleLabel.frame = NSRect(x: 0, y: 36, width: bounds.width, height: 42)
            detailLabel.frame = NSRect(x: 0, y: 82, width: bounds.width, height: 14)
        case .file:
            iconView.frame = NSRect(x: (bounds.width - 40) / 2, y: 4, width: 40, height: 40)
            titleLabel.frame = NSRect(x: 0, y: 56, width: bounds.width, height: 38)
            detailLabel.frame = NSRect(x: 0, y: 98, width: bounds.width, height: 14)
        }
    }
}

/// Colored header with the source application name and a type badge.
private final class CardHeaderView: FlippedView {
    private let appLabel = NSTextField(labelWithString: "")
    private let badge = DrawerBadge()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = DrawerTheme.cardCornerRadius
        layer?.masksToBounds = true

        appLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        appLabel.textColor = .white
        appLabel.lineBreakMode = .byTruncatingTail
        appLabel.maximumNumberOfLines = 1

        addSubview(appLabel)
        addSubview(badge)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with item: ClipboardItem) {
        appLabel.stringValue = item.sourceAppName
        let sourceColor = HexColor.nsColor(item.sourceColorHex).usingColorSpace(.sRGB) ?? .systemIndigo
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        let luminance = linear(sourceColor.redComponent) * 0.2126
            + linear(sourceColor.greenComponent) * 0.7152
            + linear(sourceColor.blueComponent) * 0.0722
        let foreground: NSColor = luminance > 0.179 ? .black : .white
        appLabel.textColor = foreground
        let background = foreground.withAlphaComponent(0.08)
        badge.configure(
            symbolName: item.kind.symbolName,
            text: item.kind.displayName,
            tint: foreground,
            background: background
        )
        layer?.backgroundColor = sourceColor.cgColor
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let badgeSize = badge.fittingSize
        let badgeWidth = min(max(28, badgeSize.width), 96)
        let badgeHeight = max(16, badgeSize.height)
        badge.frame = NSRect(
            x: max(8, bounds.width - badgeWidth - 10),
            y: (bounds.height - badgeHeight) / 2,
            width: badgeWidth,
            height: badgeHeight
        )
        let appWidth = max(20, badge.frame.minX - 22)
        appLabel.frame = NSRect(x: 12, y: (bounds.height - 16) / 2, width: appWidth, height: 16)
    }
}

/// A single clipboard history card.
final class DrawerCardView: NSView {
    var onClick: ((Int, Int) -> Void)?
    var onActivate: ((Int) -> Void)?
    var onContextMenu: ((Int, NSEvent) -> Void)?
    var itemsForDrag: (() -> [ClipboardItem])?

    private(set) var item: ClipboardItem?
    private(set) var index = 0
    private(set) var isSelectedCard = false

    private let headerView = CardHeaderView()
    private let previewView = CardPreviewView()
    private let footer = FlippedView()
    private let timeLabel = NSTextField(labelWithString: "")
    private let pinView = NSImageView()
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?
    private var mouseDownPoint: NSPoint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = DrawerTheme.cardCornerRadius
        layer?.masksToBounds = true

        timeLabel.font = .systemFont(ofSize: 9, weight: .medium)
        timeLabel.textColor = .tertiaryLabelColor
        timeLabel.alignment = .right

        pinView.image = DrawerTheme.symbol("pin.fill", size: 9, weight: .semibold)
        pinView.contentTintColor = .controlAccentColor
        pinView.isHidden = true

        footer.addSubview(timeLabel)
        footer.addSubview(pinView)
        addSubview(headerView)
        addSubview(previewView)
        addSubview(footer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    func configure(with item: ClipboardItem, index: Int, isSelected: Bool) {
        self.item = item
        self.index = index
        self.isSelectedCard = isSelected

        headerView.configure(with: item)
        previewView.configure(with: item)
        timeLabel.stringValue = DrawerTheme.relativeTime(from: item.createdAt)
        pinView.isHidden = !item.isPinned
        needsDisplay = true
        needsLayout = true
    }

    func setSelected(_ selected: Bool) {
        guard selected != isSelectedCard else { return }
        isSelectedCard = selected
        needsDisplay = true
        setAccessibilityHelp(AccessibilityConfigurator.itemHelp(isSelected: selected))
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        headerView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 48)
        footer.frame = NSRect(x: 0, y: height - 26, width: bounds.width, height: 26)
        previewView.frame = NSRect(
            x: 12,
            y: 58,
            width: max(0, bounds.width - 24),
            height: max(0, height - 58 - 28)
        )
        pinView.frame = NSRect(x: 12, y: (footer.bounds.height - 12) / 2, width: 12, height: 12)
        timeLabel.frame = NSRect(
            x: 30,
            y: (footer.bounds.height - 13) / 2,
            width: max(0, bounds.width - 42),
            height: 13
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }
        let tracking = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(tracking)
        trackingAreaRef = tracking
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        onClick?(index, event.clickCount)
        if event.clickCount >= 2 {
            onActivate?(index)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
        guard let items = itemsForDrag?(), !items.isEmpty else { return }
        mouseDownPoint = nil
        ClipboardDragHelper.beginDrag(items: items, from: self, event: event)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onActivate else { return false }
        onActivate(index)
        return true
    }

    override func rightMouseDown(with event: NSEvent) {
        onContextMenu?(index, event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        let dark = DrawerTheme.isDark(effectiveAppearance)
        let accent = NSColor.controlAccentColor
        let contrast = DrawerTheme.prefersIncreasedContrast

        if isSelectedCard {
            layer?.backgroundColor = accent.withAlphaComponent(dark ? 0.22 : 0.18).cgColor
            layer?.borderColor = accent.withAlphaComponent(0.9).cgColor
            layer?.borderWidth = 2
        } else if isHovered {
            layer?.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.12) : NSColor.white.withAlphaComponent(0.72)).cgColor
            layer?.borderColor = (dark
                ? NSColor.white.withAlphaComponent(contrast ? 0.32 : 0.16)
                : NSColor.black.withAlphaComponent(contrast ? 0.24 : 0.10)).cgColor
            layer?.borderWidth = 1
        } else {
            layer?.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.07) : NSColor.white.withAlphaComponent(0.52)).cgColor
            layer?.borderColor = (dark
                ? NSColor.white.withAlphaComponent(contrast ? 0.24 : 0.10)
                : NSColor.black.withAlphaComponent(contrast ? 0.18 : 0.07)).cgColor
            layer?.borderWidth = 1
        }
        layer?.cornerRadius = DrawerTheme.cardCornerRadius
    }
}
