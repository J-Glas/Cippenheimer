import AppKit
import Foundation
import Testing
@testable import Cippenheimer

/// Verifies that the settings window can actually shrink to the advertised
/// minimum and that it stays floating and draggable while doing so.
@MainActor
@Suite("Floating settings window resizing", .serialized)
struct FloatingResizeTests {
    private struct Snapshot {
        var found = false
        var usesSettingsWindowSubclass = false
        var isResizable = false
        var isMovableByWindowBackground = false
        var levelIsFloating = false
        var minSize = NSSize.zero
        var contentMinSize = NSSize.zero
        var defaultContentSize = NSSize.zero
        var expectedContentHeight: CGFloat = 720
        var shrunkContentSize = NSSize.zero
        var hasScrollView = false
        var hasDocumentView = false
        var clipWidth: CGFloat = 0
        var documentWidth: CGFloat = 0
        var documentHeight: CGFloat = 0
        var contentStackWidth: CGFloat = 0
        var originBeforeDrag = NSPoint.zero
        var dragDelta = NSSize.zero
        var originAfterDrag = NSPoint.zero
        var levelAfterDrag: NSWindow.Level = .normal
    }

    @Test func settingsWindowShrinksToMinimumAndStaysDraggable() throws {
        // AppKit windows need a screen; skip on truly headless machines.
        guard NSScreen.main != nil || !NSScreen.screens.isEmpty else { return }

        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)

        let snapshot = onMain { () -> Snapshot in
            var snapshot = Snapshot()

            let controller = StatusItemController(
                store: store,
                drawer: DrawerController(store: store),
                hotkeyManager: HotkeyManager()
            )
            controller.retentionManager = RetentionManager(store: store)
            controller.showSettings()

            guard let window = controller.settingsWindowForTesting else {
                return snapshot
            }
            defer { window.close() }

            // Give the window a unique title so the other settings-window test
            // cannot accidentally pick this instance out of `NSApp.windows`.
            window.title = "Cippenheimer Settings (floating resize test \(UUID().uuidString))"

            RunLoop.main.run(until: Date().addingTimeInterval(0.2))

            snapshot.found = true
            snapshot.usesSettingsWindowSubclass = window is SettingsWindow
            snapshot.isResizable = window.styleMask.contains(.resizable)
            snapshot.isMovableByWindowBackground = window.isMovableByWindowBackground
            snapshot.levelIsFloating = window.level == .floating
            snapshot.minSize = window.minSize
            snapshot.contentMinSize = window.contentMinSize
            snapshot.defaultContentSize = window.contentLayoutRect.size
            snapshot.expectedContentHeight = expectedSettingsContentHeight(for: window)

            // Shrink to a size well below the previous 524-point minimum.
            window.setContentSize(NSSize(width: 440, height: 400))
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            window.contentView?.layoutSubtreeIfNeeded()

            snapshot.shrunkContentSize = window.contentLayoutRect.size

            // With tabs the default Capture tab can fit without scrolling. The
            // Data tab is tall and must still scroll inside the shrunk window.
            func allViews(_ view: NSView) -> [NSView] {
                [view] + view.subviews.flatMap(allViews)
            }
            if let scrollView = window.contentView as? NSScrollView,
               let document = scrollView.documentView,
               let segmented = allViews(document)
                .compactMap({ $0 as? NSSegmentedControl })
                .first(where: { $0.segmentCount == 4 }) {
                segmented.selectedSegment = 1
                segmented.sendAction(segmented.action, to: segmented.target)
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                document.layoutSubtreeIfNeeded()
            }

            if let scrollView = window.contentView as? NSScrollView {
                snapshot.hasScrollView = true
                snapshot.hasDocumentView = scrollView.documentView != nil
                snapshot.clipWidth = scrollView.contentView.bounds.width
                snapshot.documentWidth = scrollView.documentView?.frame.width ?? 0
                snapshot.documentHeight = scrollView.documentView?.frame.height ?? 0
                // The settings stack is the first arranged container inside the
                // scrolled document view.
                snapshot.contentStackWidth = scrollView.documentView?.subviews.first?.frame.width ?? 0
            }

            // Programmatic drag sanity check: moving the window must change the
            // frame origin and must not change its floating level. Center first:
            // after shrinking, the window can sit against a screen edge on small
            // displays, and AppKit would correctly clamp the requested move.
            window.center()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            let originBefore = window.frame.origin
            let visible = (window.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
            let dx = min(32, max(0, visible.maxX - window.frame.maxX))
            let dy = min(24, max(0, visible.maxY - window.frame.maxY))
            window.setFrameOrigin(NSPoint(x: originBefore.x + dx, y: originBefore.y + dy))
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            snapshot.originBeforeDrag = originBefore
            snapshot.originAfterDrag = window.frame.origin
            snapshot.dragDelta = NSSize(width: dx, height: dy)
            snapshot.levelAfterDrag = window.level

            return snapshot
        }

        #expect(snapshot.found, "The settings window should be created by showSettings()")
        #expect(snapshot.usesSettingsWindowSubclass, "Background dragging needs the SettingsWindow subclass")
        #expect(snapshot.isResizable)
        #expect(snapshot.isMovableByWindowBackground)
        #expect(snapshot.levelIsFloating)

        #expect(snapshot.minSize.width <= 460, "The frame minimum width must stay narrow")
        #expect(snapshot.minSize.height <= 400, "The frame minimum height must stay small")
        #expect(snapshot.contentMinSize.width <= 460, "The content minimum width must stay narrow")
        #expect(snapshot.contentMinSize.height <= 400, "The content minimum height must stay small")

        // The default 580x720 appearance must be preserved.
        #expect(abs(snapshot.defaultContentSize.width - 580) <= 10)
        #expect(
            abs(snapshot.defaultContentSize.height - snapshot.expectedContentHeight) < 2,
            "content height \(snapshot.defaultContentSize.height) does not match the screen-clamped default \(snapshot.expectedContentHeight)"
        )

        // The old layout forced 524 points; the window must now honour 440.
        #expect(snapshot.shrunkContentSize.width <= 460)
        #expect(
            abs(snapshot.shrunkContentSize.width - 440) <= 12,
            "Expected the content width to be approximately 440, got \(snapshot.shrunkContentSize.width)"
        )
        #expect(abs(snapshot.shrunkContentSize.height - 400) <= 12)

        // The content must still live inside a usable scroll view.
        #expect(snapshot.hasScrollView)
        #expect(snapshot.hasDocumentView)
        #expect(snapshot.clipWidth <= snapshot.shrunkContentSize.width + 1)
        #expect(snapshot.clipWidth >= 380)
        #expect(snapshot.documentWidth <= snapshot.clipWidth + 1)
        #expect(snapshot.documentHeight > snapshot.shrunkContentSize.height)
        #expect(snapshot.contentStackWidth > 300, "The settings stack must remain laid out and usable")
        #expect(snapshot.contentStackWidth <= snapshot.documentWidth + 1)

        // Dragging moves the window without dropping it out of the floating level.
        #expect(abs(snapshot.originAfterDrag.x - snapshot.originBeforeDrag.x - snapshot.dragDelta.width) <= 1)
        #expect(abs(snapshot.originAfterDrag.y - snapshot.originBeforeDrag.y - snapshot.dragDelta.height) <= 1)
        #expect(snapshot.levelAfterDrag == .floating)
    }
}
