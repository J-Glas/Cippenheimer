import AppKit
import Foundation

/// The two supported presentations of the clipboard history.
enum DrawerLayoutMode: String, CaseIterable {
    case grid
    case list

    /// Symbol shown on the layout toggle for the *other* mode.
    var toggleSymbolName: String {
        switch self {
        case .grid: return "list.bullet"
        case .list: return "square.grid.2x2"
        }
    }

    var toggleToolTip: String {
        switch self {
        case .grid: return L10n.tr(L10nKey.switchToListView)
        case .list: return L10n.tr(L10nKey.switchToGridView)
        }
    }
}

/// Shared metrics, colors and formatting helpers for the drawer UI.
enum DrawerTheme {
    // Panel geometry
    static let panelHeight: CGFloat = 430
    static let minimumPanelWidth: CGFloat = 720
    static let minimumPanelHeight: CGFloat = 360
    static let maximumPanelWidth: CGFloat = 1040
    /// Default width as a fraction of the screen. The drawer used to span almost
    /// the full display; a proportional width feels like an app window instead.
    static let panelWidthRatio: CGFloat = 0.62
    /// Smallest gap kept between the drawer and the screen edges.
    static let panelEdgeInset: CGFloat = 24
    static let bottomInset: CGFloat = 12
    static let panelCornerRadius: CGFloat = 20
    static let panelSlideDistance: CGFloat = 14
    static let animationDuration: TimeInterval = 0.16

    // Card geometry
    static let cardWidth: CGFloat = 200
    static let cardHeight: CGFloat = 250
    static let cardCornerRadius: CGFloat = 14
    static let cardSpacing: CGFloat = 14

    // List geometry
    static let listRowHeight: CGFloat = 64
    static let listRowSpacing: CGFloat = 6
    static let listRowCornerRadius: CGFloat = 10
    static let listInset: CGFloat = 8

    // Layout
    static let contentMargin: CGFloat = 18
    static let topRowY: CGFloat = 12
    static let topRowHeight: CGFloat = 30
    static let tabHeight: CGFloat = 28

    /// Whether the given appearance resolves to the dark variant.
    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// Frosted panel material that adapts to light and dark mode.
    ///
    /// `.hudWindow` is permanently dark, which made the light-mode card, tab and
    /// label colors unreadable. `.popover` resolves per appearance instead.
    static let panelMaterial: NSVisualEffectView.Material = .popover

    /// Hairline around the panel, resolved for the active appearance.
    static func panelBorderColor(dark: Bool) -> NSColor {
        let increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        if dark {
            return NSColor.white.withAlphaComponent(increasedContrast ? 0.34 : 0.14)
        }
        return NSColor.black.withAlphaComponent(increasedContrast ? 0.28 : 0.10)
    }

    /// Whether the user asked for stronger separation between surfaces.
    static var prefersIncreasedContrast: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    /// Resolves the drawer size for the current screen.
    ///
    /// - Parameters:
    ///   - visible: Visible frame of the target screen.
    ///   - stored: Size the user chose by resizing the drawer, if any.
    /// - Returns: A size that fits the screen and respects the minimum bounds.
    static func drawerSize(for visible: NSRect, stored: NSSize?) -> NSSize {
        let inset = panelEdgeInset
        let maxWidth = max(minimumPanelWidth, visible.width - inset * 2)
        let maxHeight = max(minimumPanelHeight, visible.height - inset * 2)

        let proposedWidth = stored?.width
            ?? min(maximumPanelWidth, max(minimumPanelWidth, visible.width * panelWidthRatio))
        let proposedHeight = stored?.height ?? panelHeight

        return NSSize(
            width: min(max(proposedWidth, minimumPanelWidth), maxWidth),
            height: min(max(proposedHeight, minimumPanelHeight), maxHeight)
        )
    }

    /// Whether animations should be suppressed.
    static var prefersReducedMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// A small filled dot used by pinboard tabs.
    static func dotImage(color: NSColor, diameter: CGFloat = 7) -> NSImage {
        let size = NSSize(width: diameter, height: diameter)
        let image = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Resolves an SF Symbol with the requested point size and weight.
    static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
    }

    /// Shared formatter for older entries. Creating one per cell during scrolling
    /// is measurable, so it is cached and only reconfigured when the locale changes.
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB]
        formatter.countStyle = .file
        return formatter
    }()

    /// Compact relative timestamp for card footers.
    static func relativeTime(from date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 {
            return L10n.tr("Just now")
        }
        if seconds < 3600 {
            return L10n.format("%dm ago", Int(seconds / 60))
        }
        if seconds < 86_400 {
            return L10n.format("%dh ago", Int(seconds / 3600))
        }
        if seconds < 604_800 {
            return L10n.format("%dd ago", Int(seconds / 86_400))
        }
        return dateFormatter.string(from: date)
    }

    /// Human readable byte count for image cards.
    static func byteCount(_ bytes: Int) -> String {
        byteFormatter.string(fromByteCount: Int64(max(0, bytes)))
    }
}
