import AppKit
import ImageIO
import QuartzCore

/// Compact row used by the vertical list layout.
final class DrawerListRowView: NSView {
    var onClick: ((Int, Int) -> Void)?
    var onActivate: ((Int) -> Void)?
    var onContextMenu: ((Int, NSEvent) -> Void)?
    var itemsForDrag: (() -> [ClipboardItem])?

    private(set) var index = 0
    private(set) var isSelectedRow = false

    private let accentView = NSView()
    private let thumbView = NSImageView()
    private let swatch = ColorSwatchView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let metaLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private let pinView = NSImageView()
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?
    private var currentThumbnailID: UUID?
    private var mouseDownPoint: NSPoint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = DrawerTheme.listRowCornerRadius
        layer?.masksToBounds = true

        accentView.wantsLayer = true
        accentView.layer?.cornerRadius = 1.5
        accentView.layer?.masksToBounds = true

        thumbView.imageScaling = .scaleProportionallyUpOrDown
        thumbView.imageAlignment = .alignCenter
        thumbView.wantsLayer = true
        thumbView.layer?.cornerRadius = 8
        thumbView.layer?.masksToBounds = true
        thumbView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.08).cgColor

        swatch.isHidden = true

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1

        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1

        metaLabel.font = .systemFont(ofSize: 10)
        metaLabel.textColor = .tertiaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.maximumNumberOfLines = 1

        timeLabel.font = .systemFont(ofSize: 10, weight: .medium)
        timeLabel.textColor = .tertiaryLabelColor
        timeLabel.alignment = .right

        pinView.image = DrawerTheme.symbol("pin.fill", size: 10, weight: .semibold)
        pinView.contentTintColor = .controlAccentColor
        pinView.isHidden = true

        addSubview(accentView)
        addSubview(thumbView)
        addSubview(swatch)
        addSubview(titleLabel)
        addSubview(subtitleLabel)
        addSubview(metaLabel)
        addSubview(timeLabel)
        addSubview(pinView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    func configure(with item: ClipboardItem, index: Int, isSelected: Bool) {
        self.index = index
        self.isSelectedRow = isSelected
        self.currentThumbnailID = item.id

        accentView.layer?.backgroundColor = HexColor.nsColor(item.sourceColorHex).cgColor
        thumbView.isHidden = false
        swatch.isHidden = true
        thumbView.image = nil
        thumbView.contentTintColor = .secondaryLabelColor

        switch item.kind {
        case .image:
            thumbView.image = DrawerTheme.symbol("photo", size: 20, weight: .medium)
        case .color:
            thumbView.isHidden = true
            swatch.isHidden = false
            swatch.color = HexColor.nsColor(item.colorHex ?? "#6C7BFF")
        default:
            thumbView.image = DrawerTheme.symbol(item.kind.symbolName, size: 20, weight: .medium)
        }

        if item.kind != .color {
            let thumbnailSize = NSSize(width: 38, height: 38)
            if let cached = ThumbnailCache.shared.cachedThumbnail(for: item, size: thumbnailSize) {
                thumbView.image = cached
                thumbView.contentTintColor = nil
            } else {
                ThumbnailCache.shared.thumbnail(for: item, size: thumbnailSize) { [weak self] image in
                    guard let self,
                          self.currentThumbnailID == item.id,
                          let image else {
                        return
                    }
                    self.thumbView.image = image
                    self.thumbView.contentTintColor = nil
                }
            }
        }

        titleLabel.stringValue = Self.title(for: item)
        subtitleLabel.stringValue = Self.subtitle(for: item)
        metaLabel.stringValue = "\(item.sourceAppName) · \(item.kind.displayName)"
        timeLabel.stringValue = DrawerTheme.relativeTime(from: item.createdAt)
        pinView.isHidden = !item.isPinned

        needsDisplay = true
        needsLayout = true
    }

    func setSelected(_ selected: Bool) {
        guard selected != isSelectedRow else { return }
        isSelectedRow = selected
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let height = bounds.height

        accentView.frame = NSRect(x: 0, y: 8, width: 3, height: max(0, height - 16))
        thumbView.frame = NSRect(x: 12, y: (height - 38) / 2, width: 38, height: 38)
        swatch.frame = thumbView.frame

        let textX: CGFloat = 60
        let rightReserve: CGFloat = 100
        let textWidth = max(0, width - textX - rightReserve)
        titleLabel.frame = NSRect(x: textX, y: 8, width: textWidth, height: 17)
        subtitleLabel.frame = NSRect(x: textX, y: 27, width: max(0, width - textX - 16), height: 15)
        metaLabel.frame = NSRect(x: textX, y: 44, width: max(0, width - textX - 16), height: 12)

        timeLabel.frame = NSRect(x: max(0, width - 92), y: 8, width: 64, height: 13)
        pinView.frame = NSRect(x: max(0, width - 24), y: 9, width: 12, height: 12)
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

        if isSelectedRow {
            layer?.backgroundColor = accent.withAlphaComponent(dark ? 0.22 : 0.18).cgColor
            layer?.borderColor = accent.withAlphaComponent(0.9).cgColor
            layer?.borderWidth = 2
        } else if isHovered {
            layer?.backgroundColor = (dark
                ? NSColor.white.withAlphaComponent(0.12)
                : NSColor.white.withAlphaComponent(0.72)).cgColor
            layer?.borderColor = (dark
                ? NSColor.white.withAlphaComponent(0.16)
                : NSColor.black.withAlphaComponent(0.10)).cgColor
            layer?.borderWidth = 1
        } else {
            layer?.backgroundColor = (dark
                ? NSColor.white.withAlphaComponent(0.07)
                : NSColor.white.withAlphaComponent(0.52)).cgColor
            layer?.borderColor = (dark
                ? NSColor.white.withAlphaComponent(0.10)
                : NSColor.black.withAlphaComponent(0.07)).cgColor
            layer?.borderWidth = 1
        }
        layer?.cornerRadius = DrawerTheme.listRowCornerRadius
    }

    // MARK: - Content helpers

    private static func title(for item: ClipboardItem) -> String {
        switch item.kind {
        case .image:
            let sizeText: String
            // Read only the image header; decoding the full PNG for two numbers
            // is wasteful while scrolling.
            if let data = item.imagePNGData,
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = properties[kCGImagePropertyPixelWidth] as? Int,
               let height = properties[kCGImagePropertyPixelHeight] as? Int {
                sizeText = " · \(width)×\(height)"
            } else {
                sizeText = ""
            }
            return L10n.tr(L10nKey.imageType) + sizeText
        case .color:
            return item.colorHex ?? L10n.tr(L10nKey.colorType)
        case .file:
            if item.filePaths.count == 1 {
                return (item.filePaths.first as NSString?)?.lastPathComponent
                    ?? L10n.tr(L10nKey.fileType)
            }
            return "\(item.filePaths.count) " + L10n.tr(L10nKey.fileType)
        case .url:
            return item.urlTitle?.isEmpty == false ? singleLine(item.urlTitle!) : (item.urlString ?? L10n.tr(L10nKey.linkType))
        case .text, .richText, .html:
            let value = item.text ?? item.previewText
            return singleLine(value)
        }
    }

    private static func subtitle(for item: ClipboardItem) -> String {
        switch item.kind {
        case .image:
            return DrawerTheme.byteCount(item.byteSize)
        case .color:
            return L10n.tr(L10nKey.colorValue)
        case .file:
            return item.filePaths.first ?? L10n.tr(L10nKey.fileType)
        case .url:
            return item.urlString ?? ""
        case .text, .richText, .html:
            let preview = singleLine(item.previewText)
            let title = title(for: item)
            return preview == title ? item.kind.displayName : preview
        }
    }

    private static func singleLine(_ text: String) -> String {
        let collapsed = text
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(collapsed.prefix(300))
    }
}
