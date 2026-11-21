import AppKit
import Foundation
import Testing
@testable import Cippenheimer

/// Verifies that the settings window is a floating, movable, resizable panel
/// whose content stays scrollable when the window shrinks.
@MainActor
@Suite("Settings window", .serialized)
struct SettingsWindowTests {
    private struct WindowSnapshot {
        var found = false
        var levelIsFloating = false
        var isResizable = false
        var minSize = NSSize.zero
        var defaultContentSize = NSSize.zero
        var expectedContentHeight: CGFloat = 720
        var hidesOnDeactivate = true
        var isMovableByWindowBackground = false
        var movesToActiveSpace = false
        var isFullScreenAuxiliary = false
        var hasScrollView = false
        var hasDocumentView = false
    }

    @Test func settingsWindowIsFloatingAndFreelyResizable() throws {
        // AppKit windows need a screen; skip on truly headless machines.
        guard NSScreen.main != nil || !NSScreen.screens.isEmpty else { return }

        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)

        let snapshot = onMain { () -> WindowSnapshot in
            var snapshot = WindowSnapshot()

            let controller = StatusItemController(
                store: store,
                drawer: DrawerController(store: store),
                hotkeyManager: HotkeyManager()
            )
            controller.retentionManager = RetentionManager(store: store)
            controller.showSettings()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))

            let title = L10n.tr(L10nKey.settingsTitle)
            guard let window = NSApp.windows.first(where: { $0.title == title }) else {
                return snapshot
            }
            defer { window.close() }

            snapshot.found = true
            snapshot.levelIsFloating = window.level == .floating
            snapshot.isResizable = window.styleMask.contains(.resizable)
            snapshot.minSize = window.minSize
            snapshot.defaultContentSize = window.contentLayoutRect.size
            snapshot.expectedContentHeight = expectedSettingsContentHeight(for: window)
            snapshot.hidesOnDeactivate = window.hidesOnDeactivate
            snapshot.isMovableByWindowBackground = window.isMovableByWindowBackground
            snapshot.movesToActiveSpace = window.collectionBehavior.contains(.moveToActiveSpace)
            snapshot.isFullScreenAuxiliary = window.collectionBehavior.contains(.fullScreenAuxiliary)

            // Shrink the window and make sure the content stays inside a scroll view.
            window.setContentSize(NSSize(width: 440, height: 400))
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            window.contentView?.layoutSubtreeIfNeeded()

            if let scrollView = window.contentView as? NSScrollView {
                snapshot.hasScrollView = true
                snapshot.hasDocumentView = scrollView.documentView != nil
            }
            return snapshot
        }

        #expect(snapshot.found, "The settings window should be created by showSettings()")
        #expect(snapshot.levelIsFloating)
        #expect(snapshot.isResizable)
        #expect(snapshot.minSize.width <= 460)
        #expect(snapshot.minSize.height <= 400)
        #expect(!snapshot.hidesOnDeactivate)
        #expect(snapshot.isMovableByWindowBackground)
        #expect(snapshot.movesToActiveSpace)
        #expect(snapshot.isFullScreenAuxiliary)
        #expect(abs(snapshot.defaultContentSize.width - 580) <= 10)
        #expect(
            abs(snapshot.defaultContentSize.height - snapshot.expectedContentHeight) < 2,
            "content height \(snapshot.defaultContentSize.height) does not match the screen-clamped default \(snapshot.expectedContentHeight)"
        )
        #expect(snapshot.hasScrollView)
        #expect(snapshot.hasDocumentView)
    }
}
