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

/// macOS-style red close control used at the top-left of the drawer.
///
/// It draws the familiar traffic-light circle and shows a white close cross,
/// with the cross becoming fully opaque on hover. The standard NSButton target
/// and action behavior is preserved.
final class TrafficLightCloseButton: NSButton {
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        bezelStyle = .inline
        imagePosition = .noImage
        title = ""
        focusRingType = .none
        setButtonType(.momentaryChange)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 14, height: 14)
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

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        let circleRect = bounds.insetBy(dx: 0.75, dy: 0.75)
        let fillColor = isHovered
            ? NSColor(srgbRed: 1.00, green: 0.37, blue: 0.33, alpha: 1)
            : NSColor(srgbRed: 0.99, green: 0.33, blue: 0.29, alpha: 1)
        fillColor.setFill()
        NSBezierPath(ovalIn: circleRect).fill()

        NSColor.black.withAlphaComponent(0.16).setStroke()
        let border = NSBezierPath(ovalIn: circleRect)
        border.lineWidth = 0.5
        border.stroke()

        let inset: CGFloat = 4.1
        let cross = NSBezierPath()
        cross.lineWidth = 1.45
        cross.lineCapStyle = .round
        cross.move(to: NSPoint(x: inset, y: inset))
        cross.line(to: NSPoint(x: bounds.width - inset, y: bounds.height - inset))
        cross.move(to: NSPoint(x: bounds.width - inset, y: inset))
        cross.line(to: NSPoint(x: inset, y: bounds.height - inset))
        NSColor.white.withAlphaComponent(isHovered ? 0.98 : 0.72).setStroke()
        cross.stroke()
    }
}

/// Slim title-bar replacement for the borderless clipboard drawer.
///
/// Dragging the top strip moves the floating panel. A centered grip makes the
/// affordance discoverable without interfering with tabs or controls.
final class DrawerDragHandleView: NSView {
    private var startScreenLocation: NSPoint?
    private var startWindowOrigin: NSPoint?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.tr("Move drawer"))
        setAccessibilityHelp(L10n.tr("Drag the top edge to move the clipboard drawer."))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let gripWidth: CGFloat = 36
        let grip = NSRect(
            x: (bounds.width - gripWidth) / 2,
            y: 3,
            width: gripWidth,
            height: 4
        )
        NSColor.secondaryLabelColor.withAlphaComponent(0.42).setFill()
        NSBezierPath(roundedRect: grip, xRadius: 2, yRadius: 2).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        startWindowOrigin = window.frame.origin
        startScreenLocation = NSPoint(
            x: window.frame.origin.x + event.locationInWindow.x,
            y: window.frame.origin.y + event.locationInWindow.y
        )
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startScreenLocation,
              let startWindowOrigin,
              let window else {
            return
        }
        let current = NSPoint(
            x: window.frame.origin.x + event.locationInWindow.x,
            y: window.frame.origin.y + event.locationInWindow.y
        )
        var origin = NSPoint(
            x: startWindowOrigin.x + current.x - startScreenLocation.x,
            y: startWindowOrigin.y + current.y - startScreenLocation.y
        )
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            let size = window.frame.size
            origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
            origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        }
        window.setFrameOrigin(origin)
    }

    override func mouseUp(with event: NSEvent) {
        startScreenLocation = nil
        startWindowOrigin = nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .openHand)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}
