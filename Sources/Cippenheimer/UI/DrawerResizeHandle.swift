import AppKit
import Foundation

/// Edges of a borderless window that can be dragged to resize it.
struct DrawerResizeEdge: OptionSet {
    let rawValue: Int

    static let left = DrawerResizeEdge(rawValue: 1 << 0)
    static let right = DrawerResizeEdge(rawValue: 1 << 1)
    static let bottom = DrawerResizeEdge(rawValue: 1 << 2)
    static let top = DrawerResizeEdge(rawValue: 1 << 3)
}

/// Pure resize math for the borderless drawer.
///
/// Kept free of AppKit state so the clamping rules can be unit tested: the
/// opposite edge stays fixed, the dragged edge follows the pointer, and the
/// result never leaves the screen or violates the allowed size range.
enum DrawerResizeGeometry {
    /// Edge (or corner) under `point`, which is expressed in the handle's
    /// bottom-left based coordinate space.
    static func edge(at point: NSPoint, in bounds: NSRect, thickness: CGFloat) -> DrawerResizeEdge {
        var edge: DrawerResizeEdge = []
        guard bounds.width > thickness * 2, bounds.height > thickness * 2 else { return edge }
        if point.x <= bounds.minX + thickness { edge.insert(.left) }
        if point.x >= bounds.maxX - thickness { edge.insert(.right) }
        if point.y <= bounds.minY + thickness { edge.insert(.bottom) }
        if point.y >= bounds.maxY - thickness { edge.insert(.top) }
        return edge
    }

    /// Applies a pointer translation to the dragged edges.
    ///
    /// - Parameters:
    ///   - original: Frame at the start of the drag.
    ///   - translation: Pointer movement since the drag started.
    ///   - edge: Edge or corner being dragged.
    ///   - minimum: Smallest allowed frame size.
    ///   - maximum: Largest allowed frame size.
    ///   - screen: Visible screen frame; the result stays inside it.
    static func frame(
        original: NSRect,
        translation: NSSize,
        edge: DrawerResizeEdge,
        minimum: NSSize,
        maximum: NSSize,
        screen: NSRect?
    ) -> NSRect {
        var frame = original

        let minWidth = max(1, minimum.width)
        let minHeight = max(1, minimum.height)
        let screenMinX = screen?.minX ?? -CGFloat.greatestFiniteMagnitude
        let screenMaxX = screen?.maxX ?? CGFloat.greatestFiniteMagnitude
        let screenMinY = screen?.minY ?? -CGFloat.greatestFiniteMagnitude
        let screenMaxY = screen?.maxY ?? CGFloat.greatestFiniteMagnitude

        let maxWidth = min(maximum.width, screenMaxX - screenMinX)
        let maxHeight = min(maximum.height, screenMaxY - screenMinY)

        if edge.contains(.right) {
            let limit = min(original.minX + maxWidth, screenMaxX)
            let maxX = min(max(original.maxX + translation.width, original.minX + minWidth), limit)
            frame.size.width = maxX - original.minX
        } else if edge.contains(.left) {
            let limit = max(original.maxX - maxWidth, screenMinX)
            let minX = max(min(original.minX + translation.width, original.maxX - minWidth), limit)
            frame.origin.x = minX
            frame.size.width = original.maxX - minX
        }

        if edge.contains(.top) {
            let limit = min(original.minY + maxHeight, screenMaxY)
            let maxY = min(max(original.maxY + translation.height, original.minY + minHeight), limit)
            frame.size.height = maxY - original.minY
        } else if edge.contains(.bottom) {
            let limit = max(original.maxY - maxHeight, screenMinY)
            let minY = max(min(original.minY + translation.height, original.maxY - minHeight), limit)
            frame.origin.y = minY
            frame.size.height = original.maxY - minY
        }

        return frame
    }
}

/// Transparent overlay that turns the drawer's edges into resize handles.
///
/// A borderless `NSPanel` has no window frame to grab, so the edges are drawn as
/// cursor regions here and the frame is adjusted while dragging. Clicks away from
/// the edges fall through to the content and keep moving the window.
final class DrawerResizeHandleView: NSView {
    /// Thickness of the interactive border.
    static let thickness: CGFloat = 8

    var minimumSize: NSSize = NSSize(width: 720, height: 360)
    var maximumSize: NSSize = NSSize(width: 1200, height: 900)
    /// Called when a resize drag finishes so the controller can persist the size.
    var onResizeFinished: ((NSSize) -> Void)?

    private var startFrame: NSRect = .zero
    private var startLocation: NSPoint = .zero
    private var activeEdge: DrawerResizeEdge = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        // The top-centre grip keeps moving the drawer; the top edge resizes only
        // to its left and right.
        guard !gripExclusionRect.contains(local) else { return nil }
        return DrawerResizeGeometry.edge(at: local, in: bounds, thickness: Self.thickness).isEmpty
            ? nil
            : self
    }

    /// Area reserved for the drag grip drawn by `DrawerDragHandleView`.
    private var gripExclusionRect: NSRect {
        let width = min(120, bounds.width * 0.25)
        return NSRect(
            x: bounds.midX - width / 2,
            y: bounds.maxY - Self.thickness,
            width: width,
            height: Self.thickness
        )
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard bounds.width > Self.thickness * 2, bounds.height > Self.thickness * 2 else { return }
        for rect in edgeRects() {
            addCursorRect(rect, cursor: cursor(for: rect))
        }
    }

    private func edgeRects() -> [NSRect] {
        let t = Self.thickness
        let w = bounds.width
        let h = bounds.height
        let exclusion = gripExclusionRect
        // Split the top edge around the grip so the cursor matches the behavior.
        let topLeftWidth = max(0, exclusion.minX)
        let topRightWidth = max(0, w - exclusion.maxX)
        return [
            NSRect(x: 0, y: t, width: t, height: h - t * 2),
            NSRect(x: w - t, y: t, width: t, height: h - t * 2),
            NSRect(x: t, y: 0, width: w - t * 2, height: t),
            NSRect(x: 0, y: h - t, width: topLeftWidth, height: t),
            NSRect(x: exclusion.maxX, y: h - t, width: topRightWidth, height: t),
            NSRect(x: 0, y: 0, width: t, height: t),
            NSRect(x: w - t, y: 0, width: t, height: t),
            NSRect(x: 0, y: h - t, width: t, height: t),
            NSRect(x: w - t, y: h - t, width: t, height: t)
        ]
    }

    private func cursor(for rect: NSRect) -> NSCursor {
        let onLeft = rect.minX <= 0
        let onRight = rect.maxX >= bounds.width
        let onBottom = rect.minY <= 0
        let onTop = rect.maxY >= bounds.height

        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition
            switch (onLeft, onRight, onBottom, onTop) {
            case (true, _, true, _): position = .bottomLeft
            case (true, _, _, true): position = .topLeft
            case (_, true, true, _): position = .bottomRight
            case (_, true, _, true): position = .topRight
            case (true, _, _, _): position = .left
            case (_, true, _, _): position = .right
            case (_, _, true, _): position = .bottom
            default: position = .top
            }
            return .frameResize(position: position, directions: .outward)
        }

        // macOS 14 has no diagonal frame cursors; axis cursors still read correctly.
        if onLeft || onRight { return .resizeLeftRight }
        return .resizeUpDown
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let local = convert(event.locationInWindow, from: nil)
        activeEdge = DrawerResizeGeometry.edge(at: local, in: bounds, thickness: Self.thickness)
        guard !activeEdge.isEmpty else { return }
        startFrame = window.frame
        startLocation = NSEvent.mouseLocation
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, !activeEdge.isEmpty else { return }
        let current = NSEvent.mouseLocation
        let translation = NSSize(
            width: current.x - startLocation.x,
            height: current.y - startLocation.y
        )
        let frame = DrawerResizeGeometry.frame(
            original: startFrame,
            translation: translation,
            edge: activeEdge,
            minimum: minimumSize,
            maximum: maximumSize,
            screen: (window.screen ?? NSScreen.main)?.visibleFrame
        )
        window.setFrame(frame, display: true)
    }

    override func mouseUp(with event: NSEvent) {
        defer { activeEdge = [] }
        guard !activeEdge.isEmpty, let window else { return }
        onResizeFinished?(window.frame.size)
    }
}