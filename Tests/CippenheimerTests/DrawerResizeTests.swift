import AppKit
import Foundation
import Testing
@testable import Cippenheimer

/// Covers the borderless drawer's resize math and its default size.
///
/// The drawer used to span almost the whole display and could only be moved, so
/// the geometry is verified independently of the window server.
@MainActor
struct DrawerResizeTests {
    private let screen = NSRect(x: 0, y: 25, width: 1440, height: 875)

    // MARK: - Default size

    @Test func defaultSizeIsProportionalAndNotFullScreen() {
        let size = DrawerTheme.drawerSize(for: screen, stored: nil)
        #expect(size.width > DrawerTheme.minimumPanelWidth)
        #expect(size.width < screen.width - 40)
        #expect(size.width <= DrawerTheme.maximumPanelWidth)
        #expect(size.height == DrawerTheme.panelHeight)
    }

    @Test func wideScreensAreCapped() {
        let wide = NSRect(x: 0, y: 0, width: 3000, height: 1400)
        let size = DrawerTheme.drawerSize(for: wide, stored: nil)
        #expect(size.width == DrawerTheme.maximumPanelWidth)
    }

    @Test func narrowScreensRespectTheMinimumAndInsets() {
        let narrow = NSRect(x: 0, y: 0, width: 760, height: 600)
        let size = DrawerTheme.drawerSize(for: narrow, stored: nil)
        #expect(size.width == DrawerTheme.minimumPanelWidth)
        // Tiny displays cannot satisfy the minimum, so the minimum wins: a
        // uselessly small drawer would be worse than slightly off-screen.
        let tiny = NSRect(x: 0, y: 0, width: 600, height: 300)
        let tinySize = DrawerTheme.drawerSize(for: tiny, stored: nil)
        #expect(tinySize.width == DrawerTheme.minimumPanelWidth)
        #expect(tinySize.height == DrawerTheme.minimumPanelHeight)
    }

    @Test func storedSizeWinsButStaysInsideTheBounds() {
        let stored = NSSize(width: 820, height: 500)
        #expect(DrawerTheme.drawerSize(for: screen, stored: stored) == stored)

        let tooLarge = NSSize(width: 5000, height: 5000)
        let clamped = DrawerTheme.drawerSize(for: screen, stored: tooLarge)
        #expect(clamped.width <= screen.width - DrawerTheme.panelEdgeInset * 2)
        #expect(clamped.height <= screen.height - DrawerTheme.panelEdgeInset * 2)

        let tooSmall = NSSize(width: 100, height: 50)
        let grown = DrawerTheme.drawerSize(for: screen, stored: tooSmall)
        #expect(grown.width == DrawerTheme.minimumPanelWidth)
        #expect(grown.height == DrawerTheme.minimumPanelHeight)
    }

    // MARK: - Edge detection

    @Test func detectsEdgesAndCorners() {
        let bounds = NSRect(x: 0, y: 0, width: 800, height: 400)
        let thickness: CGFloat = 8

        #expect(DrawerResizeGeometry.edge(at: NSPoint(x: 2, y: 200), in: bounds, thickness: thickness) == .left)
        #expect(DrawerResizeGeometry.edge(at: NSPoint(x: 798, y: 200), in: bounds, thickness: thickness) == .right)
        #expect(DrawerResizeGeometry.edge(at: NSPoint(x: 400, y: 398), in: bounds, thickness: thickness) == .top)
        #expect(DrawerResizeGeometry.edge(at: NSPoint(x: 400, y: 2), in: bounds, thickness: thickness) == .bottom)
        #expect(
            DrawerResizeGeometry.edge(at: NSPoint(x: 2, y: 398), in: bounds, thickness: thickness)
                == [.left, .top]
        )
        #expect(
            DrawerResizeGeometry.edge(at: NSPoint(x: 400, y: 200), in: bounds, thickness: thickness).isEmpty
        )
    }

    // MARK: - Frame math

    private let minimum = NSSize(width: 720, height: 360)
    private let maximum = NSSize(width: 1200, height: 900)
    private var original: NSRect {
        NSRect(x: 200, y: 25 + 12, width: 892, height: 430)
    }

    @Test func rightEdgeGrowsAndShrinksKeepingTheLeftOrigin() {
        let grown = DrawerResizeGeometry.frame(
            original: original,
            translation: NSSize(width: 100, height: 0),
            edge: .right,
            minimum: minimum,
            maximum: maximum,
            screen: screen
        )
        #expect(grown.minX == original.minX)
        #expect(abs(grown.width - (original.width + 100)) < 0.5)

        let shrunk = DrawerResizeGeometry.frame(
            original: original,
            translation: NSSize(width: -100, height: 0),
            edge: .right,
            minimum: minimum,
            maximum: maximum,
            screen: screen
        )
        #expect(abs(shrunk.width - (original.width - 100)) < 0.5)
    }

    @Test func leftEdgeKeepsTheRightEdgeFixed() {
        let frame = DrawerResizeGeometry.frame(
            original: original,
            translation: NSSize(width: 120, height: 0),
            edge: .left,
            minimum: minimum,
            maximum: maximum,
            screen: screen
        )
        #expect(abs(frame.maxX - original.maxX) < 0.5)
        #expect(abs(frame.width - (original.width - 120)) < 0.5)
    }

    @Test func topEdgeKeepsTheBottomEdgeFixed() {
        let frame = DrawerResizeGeometry.frame(
            original: original,
            translation: NSSize(width: 0, height: 90),
            edge: .top,
            minimum: minimum,
            maximum: maximum,
            screen: screen
        )
        #expect(abs(frame.minY - original.minY) < 0.5)
        #expect(abs(frame.height - (original.height + 90)) < 0.5)
    }

    @Test func bottomEdgeMovesTheOrigin() {
        // Start higher up so the downward growth is not stopped by the screen edge.
        let raised = NSRect(x: 200, y: 200, width: 892, height: 430)
        let frame = DrawerResizeGeometry.frame(
            original: raised,
            translation: NSSize(width: 0, height: -60),
            edge: .bottom,
            minimum: minimum,
            maximum: maximum,
            screen: screen
        )
        #expect(abs(frame.maxY - raised.maxY) < 0.5)
        #expect(abs(frame.height - (raised.height + 60)) < 0.5)
        #expect(abs(frame.minY - (raised.minY - 60)) < 0.5)
    }

    @Test func minimumAndMaximumAreEnforced() {
        let tooSmall = DrawerResizeGeometry.frame(
            original: original,
            translation: NSSize(width: -10_000, height: -10_000),
            edge: [.right, .top],
            minimum: minimum,
            maximum: maximum,
            screen: screen
        )
        #expect(tooSmall.width == minimum.width)
        #expect(tooSmall.height == minimum.height)

        let tooLarge = DrawerResizeGeometry.frame(
            original: original,
            translation: NSSize(width: 10_000, height: 10_000),
            edge: [.right, .top],
            minimum: minimum,
            maximum: maximum,
            screen: screen
        )
        #expect(tooLarge.width == maximum.width)
        #expect(tooLarge.maxY == screen.maxY)
    }

    @Test func resizingNeverLeavesTheScreen() {
        let frame = DrawerResizeGeometry.frame(
            original: original,
            translation: NSSize(width: 10_000, height: 10_000),
            edge: [.left, .bottom],
            minimum: minimum,
            maximum: maximum,
            screen: screen
        )
        #expect(frame.minX >= screen.minX - 0.5)
        #expect(frame.minY >= screen.minY - 0.5)
        #expect(frame.maxY <= screen.maxY + 0.5)
    }

    @Test func cornerResizeChangesBothDimensions() {
        let frame = DrawerResizeGeometry.frame(
            original: original,
            translation: NSSize(width: -80, height: 40),
            edge: [.left, .top],
            minimum: minimum,
            maximum: maximum,
            screen: screen
        )
        #expect(abs(frame.width - (original.width + 80)) < 0.5)
        #expect(abs(frame.height - (original.height + 40)) < 0.5)
    }

    // MARK: - Persistence

    @Test func drawerSizeRoundTripsThroughUserDefaults() {
        let defaults = UserDefaults.standard
        let key = "Cippenheimer.drawerSize"
        let previous = defaults.dictionary(forKey: key)
        defer {
            if let previous {
                defaults.set(previous, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }

        defaults.set(["width": 901.0, "height": 456.0], forKey: key)
        let stored = defaults.dictionary(forKey: key)
        let size = NSSize(
            width: stored?["width"] as? Double ?? 0,
            height: stored?["height"] as? Double ?? 0
        )
        let resolved = DrawerTheme.drawerSize(for: screen, stored: size)
        #expect(abs(resolved.width - 901) < 0.5)
        #expect(abs(resolved.height - 456) < 0.5)
    }
}