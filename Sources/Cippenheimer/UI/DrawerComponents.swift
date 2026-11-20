import AppKit
import QuartzCore

/// A simple view whose origin is the top-left corner.
class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Small rounded capsule showing a type icon and label.
final class DrawerBadge: NSStackView {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 4
        edgeInsets = NSEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true

        iconView.imageScaling = .scaleProportionallyDown
        label.font = .systemFont(ofSize: 9, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        addArrangedSubview(iconView)
        addArrangedSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(symbolName: String?, text: String, tint: NSColor, background: NSColor) {
        label.stringValue = text
        label.textColor = tint
        iconView.contentTintColor = tint
        iconView.image = symbolName.flatMap { DrawerTheme.symbol($0, size: 9, weight: .semibold) }
        iconView.isHidden = symbolName == nil
        layer?.backgroundColor = background.cgColor
        needsLayout = true
    }
}

/// Colored circle used by color cards and the quick preview.
final class ColorSwatchView: NSView {
    var color: NSColor = .systemBlue {
        didSet { needsDisplay = true }
    }

    override var wantsUpdateLayer: Bool { true }

    override func layout() {
        super.layout()
        needsDisplay = true
    }

    override func updateLayer() {
        layer?.backgroundColor = color.cgColor
        layer?.cornerRadius = min(bounds.width, bounds.height) / 2
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        layer?.masksToBounds = true
    }
}

/// Clickable pinboard tab with an optional colored dot.
final class PinboardTabView: NSView {
    let pinboardID: UUID?
    var onClick: ((UUID?) -> Void)?
    var onContextMenu: ((UUID?, NSView, NSEvent) -> Void)?

    var isSelectedTab = false {
        didSet { updateStyle() }
    }

    private let dotView = NSView()
    private let label = NSTextField(labelWithString: "")
    private let hasDot: Bool

    init(title: String, color: NSColor?, pinboardID: UUID?) {
        self.pinboardID = pinboardID
        self.hasDot = color != nil
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true

        label.stringValue = title
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1

        if let color {
            dotView.wantsLayer = true
            dotView.layer?.backgroundColor = color.cgColor
            dotView.layer?.cornerRadius = 3.5
            addSubview(dotView)
        }
        addSubview(label)
        updateStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        // `NSTextField.intrinsicContentSize` excludes the cell's internal padding,
        // which clips short labels such as "All" down to an ellipsis. Measure the
        // full cell instead and leave enough room for the leading dot and padding.
        let cellWidth: CGFloat
        if let cell = label.cell {
            let measuringBounds = NSRect(x: 0, y: 0, width: 10_000, height: DrawerTheme.tabHeight)
            cellWidth = cell.cellSize(forBounds: measuringBounds).width
        } else {
            cellWidth = label.intrinsicContentSize.width
        }
        let textWidth = ceil(cellWidth)
        let leading: CGFloat = hasDot ? 21 : 10
        let minimumWidth: CGFloat = hasDot ? 0 : 42
        let desiredWidth = max(minimumWidth, leading + textWidth + 12)
        return NSSize(width: min(desiredWidth, 190), height: DrawerTheme.tabHeight)
    }

    override func layout() {
        super.layout()
        let textHeight = ceil(label.intrinsicContentSize.height)
        let labelX: CGFloat = hasDot ? 21 : 10
        label.frame = NSRect(
            x: labelX,
            y: (bounds.height - textHeight) / 2,
            width: max(0, bounds.width - labelX - 10),
            height: textHeight
        )
        if hasDot {
            dotView.frame = NSRect(x: 10, y: (bounds.height - 7) / 2, width: 7, height: 7)
            dotView.layer?.cornerRadius = 3.5
        }
    }

    override func mouseDown(with event: NSEvent) {
        // Give immediate visual feedback even when the clicked tab is already active.
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.06
            animator().alphaValue = 0.62
        }, completionHandler: { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                self.animator().alphaValue = 1.0
            }
        })
        onClick?(pinboardID)
    }

    override func rightMouseDown(with event: NSEvent) {
        onContextMenu?(pinboardID, self, event)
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
        if isSelectedTab {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
        } else {
            layer?.backgroundColor = dark
                ? NSColor.white.withAlphaComponent(0.05).cgColor
                : NSColor.black.withAlphaComponent(0.04).cgColor
        }
        layer?.cornerRadius = 8
    }

    private func updateStyle() {
        label.font = .systemFont(ofSize: 12, weight: isSelectedTab ? .semibold : .medium)
        label.textColor = isSelectedTab ? .labelColor : .secondaryLabelColor
        needsDisplay = true
        needsLayout = true
        invalidateIntrinsicContentSize()
    }
}
