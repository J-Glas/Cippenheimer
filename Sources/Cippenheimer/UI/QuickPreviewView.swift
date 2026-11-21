import AppKit
import ImageIO
import QuartzCore

/// Large preview shown when the user presses Space on a selected card.
final class QuickPreviewView: NSView {
    var onDismiss: (() -> Void)?

    private let container = NSVisualEffectView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private let body = QuickPreviewBody()
    private let hintLabel = NSTextField(labelWithString: L10n.tr(L10nKey.previewHint))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor

        container.material = .popover
        container.blendingMode = .withinWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 16
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1

        subtitleLabel.font = .systemFont(ofSize: 11, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1

        closeButton.image = DrawerTheme.symbol("xmark.circle.fill", size: 16, weight: .regular)
        closeButton.isBordered = false
        closeButton.bezelStyle = .inline
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeButtonPressed)
        closeButton.toolTip = L10n.tr(L10nKey.closePreview)

        hintLabel.font = .systemFont(ofSize: 10, weight: .regular)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.alignment = .center

        addSubview(container)
        container.addSubview(titleLabel)
        container.addSubview(subtitleLabel)
        container.addSubview(closeButton)
        container.addSubview(body)
        container.addSubview(hintLabel)
        applyChrome()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    var isShowing: Bool { !isHidden }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyChrome()
    }

    /// Resolves the scrim and hairline for the active light/dark appearance.
    private func applyChrome() {
        let dark = DrawerTheme.isDark(effectiveAppearance)
        layer?.backgroundColor = NSColor.black.withAlphaComponent(dark ? 0.45 : 0.28).cgColor
        container.layer?.borderColor = DrawerTheme.panelBorderColor(dark: dark).cgColor
    }

    func show(item: ClipboardItem) {
        apply(item: item)
        alphaValue = 0
        isHidden = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        guard !DrawerTheme.prefersReducedMotion else {
            alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            self.animator().alphaValue = 1
        }
    }

    /// Updates a visible preview in place, e.g. while arrowing through results.
    func update(item: ClipboardItem) {
        guard !isHidden else { return }
        apply(item: item)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func apply(item: ClipboardItem) {
        titleLabel.stringValue = item.displayTitle
        subtitleLabel.stringValue = "\(item.sourceAppName) · \(item.kind.displayName)"
        body.configure(with: item)
    }

    func dismiss() {
        guard !isHidden else { return }
        isHidden = true
        alphaValue = 1
        body.clear()
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 24
        let maxWidth = max(320, min(640, bounds.width - inset * 2))
        let maxHeight = max(220, min(340, bounds.height - inset * 2))
        let width = min(maxWidth, bounds.width)
        let height = min(maxHeight, bounds.height)
        let containerFrame = NSRect(
            x: (bounds.width - width) / 2,
            y: (bounds.height - height) / 2,
            width: width,
            height: height
        )
        container.frame = containerFrame

        let padding: CGFloat = 24
        let innerWidth = max(0, width - padding * 2)
        titleLabel.frame = NSRect(x: padding, y: 18, width: innerWidth - 36, height: 20)
        subtitleLabel.frame = NSRect(x: padding, y: 40, width: innerWidth - 36, height: 15)
        closeButton.frame = NSRect(x: width - padding - 20, y: 16, width: 20, height: 20)
        body.frame = NSRect(x: padding, y: 66, width: innerWidth, height: max(0, height - 66 - 34))
        hintLabel.frame = NSRect(x: padding, y: height - 26, width: innerWidth, height: 14)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !container.frame.contains(point) {
            onDismiss?()
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    @objc private func closeButtonPressed() {
        onDismiss?()
    }
}

/// Body content for the quick preview, tailored to the item kind.
private final class QuickPreviewBody: FlippedView {
    private enum Mode {
        case text
        case image
        case color
        case url
        case file
    }

    private let scrollView = NSScrollView()
    private let textView = NSTextView()
    private let imageView = NSImageView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let swatch = ColorSwatchView()
    private var mode: Mode = .text
    /// Cancels stale asynchronous image decodes when the preview moves on.
    private var imageToken = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = textView

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: 13)
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 10
        imageView.layer?.masksToBounds = true

        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = .secondaryLabelColor

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.maximumNumberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail

        detailLabel.font = .systemFont(ofSize: 11, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.maximumNumberOfLines = 1

        addSubview(scrollView)
        addSubview(imageView)
        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(detailLabel)
        addSubview(swatch)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with item: ClipboardItem) {
        clear()

        switch item.kind {
        case .image:
            mode = .image
            imageView.isHidden = false
            guard let data = item.imagePNGData else { return }
            // Decode a capped thumbnail off the main thread: a 20 MP screenshot
            // decoded synchronously would visibly hitch the overlay.
            imageToken += 1
            let token = imageToken
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let image = Self.previewImage(from: data)
                DispatchQueue.main.async {
                    guard let self, self.imageToken == token else { return }
                    self.imageView.image = image
                }
            }
        case .color:
            mode = .color
            swatch.isHidden = false
            swatch.color = HexColor.nsColor(item.colorHex ?? "#6C7BFF")
            detailLabel.stringValue = item.colorHex ?? L10n.tr("Color")
            detailLabel.alignment = .center
            detailLabel.isHidden = false
        case .url:
            mode = .url
            iconView.isHidden = false
            iconView.image = DrawerTheme.symbol("link", size: 38, weight: .semibold)
            if let title = item.urlTitle, !title.isEmpty {
                titleLabel.stringValue = title
            } else {
                titleLabel.stringValue = item.urlString ?? L10n.tr("Link")
            }
            titleLabel.alignment = .left
            titleLabel.isHidden = false
            detailLabel.stringValue = item.urlString ?? ""
            detailLabel.alignment = .left
            detailLabel.isHidden = false
        case .file:
            mode = .file
            iconView.isHidden = false
            iconView.image = DrawerTheme.symbol("doc.fill", size: 52, weight: .regular)
            let names = item.filePaths.map { ($0 as NSString).lastPathComponent }
            titleLabel.stringValue = names.isEmpty ? L10n.tr("File") : names.joined(separator: "\n")
            titleLabel.alignment = .center
            titleLabel.maximumNumberOfLines = 3
            titleLabel.isHidden = false
            detailLabel.stringValue = item.filePaths.first ?? ""
            detailLabel.alignment = .center
            detailLabel.isHidden = false
        case .text, .richText, .html:
            mode = .text
            scrollView.isHidden = false
            let text = item.text ?? item.previewText
            let limit = 200_000
            if text.count > limit {
                textView.string = String(text.prefix(limit))
                    + "\n\n" + L10n.tr("Preview truncated — copy the item to see the full text.")
            } else {
                textView.string = text
            }
            textView.scrollToBeginningOfDocument(nil)
        }
        needsLayout = true
    }

    /// Renders a capped preview image from encoded data.
    private static func previewImage(from data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return NSImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return NSImage(data: data)
        }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    func clear() {
        imageToken += 1
        scrollView.isHidden = true
        imageView.isHidden = true
        imageView.image = nil
        iconView.isHidden = true
        titleLabel.isHidden = true
        detailLabel.isHidden = true
        swatch.isHidden = true
        textView.string = ""
    }

    override func layout() {
        super.layout()
        let bounds = self.bounds
        scrollView.frame = bounds
        let contentWidth = max(0, scrollView.contentSize.width)
        textView.frame = NSRect(x: 0, y: 0, width: contentWidth, height: max(textView.frame.height, scrollView.contentSize.height))
        textView.textContainer?.containerSize = NSSize(width: contentWidth, height: .greatestFiniteMagnitude)

        switch mode {
        case .text:
            break
        case .image:
            imageView.frame = bounds
        case .color:
            let side = min(150, min(bounds.width, bounds.height - 24))
            swatch.frame = NSRect(x: (bounds.width - side) / 2, y: 0, width: side, height: side)
            detailLabel.frame = NSRect(x: 0, y: side + 10, width: bounds.width, height: 16)
        case .url:
            iconView.frame = NSRect(x: 0, y: 0, width: 44, height: 44)
            titleLabel.frame = NSRect(x: 0, y: 58, width: bounds.width, height: 42)
            detailLabel.frame = NSRect(x: 0, y: 106, width: bounds.width, height: 16)
        case .file:
            iconView.frame = NSRect(x: (bounds.width - 60) / 2, y: 0, width: 60, height: 60)
            titleLabel.frame = NSRect(x: 0, y: 72, width: bounds.width, height: 62)
            detailLabel.frame = NSRect(x: 0, y: bounds.height - 18, width: bounds.width, height: 16)
        }
    }
}
