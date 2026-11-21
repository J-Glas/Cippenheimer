import AppKit
import Foundation
import Testing
@testable import Cippenheimer

/// Independent audit of the settings window's floating, dragging and resizing
/// contract.
///
/// These expectations describe the behaviour the settings window is supposed to
/// have. They are intentionally stronger than `SettingsWindowTests`: in
/// particular, requesting a 440-point-wide content area must actually produce a
/// window no wider than 460 points. The current branch clamps the window to its
/// content's fitting width (524 points), so that expectation fails until the
/// settings content is allowed to compress.
@MainActor
@Suite("Floating window audit", .serialized)
struct FloatingWindowAuditTests {
    private struct Traits {
        var levelRaw = 0
        var isResizable = false
        var isMovable = false
        var isMovableByWindowBackground = false
        var isReleasedWhenClosed = true
        var hasTitleBar = false
        var minWidth: CGFloat = 0
        var minHeight: CGFloat = 0
        var contentMinWidth: CGFloat = 0
        var contentMinHeight: CGFloat = 0
        var defaultContentWidth: CGFloat = 0
        var defaultContentHeight: CGFloat = 0
        var expectedContentHeight: CGFloat = 0
        var hidesOnDeactivate = true
        var movesToActiveSpace = false
        var isFullScreenAuxiliary = false
        var contentViewIsScrollView = false
        var documentViewExists = false
    }

    private struct ResizeResult {
        var requestedWidth: CGFloat = 0
        var actualContentWidth: CGFloat = 0
        var actualContentHeight: CGFloat = 0
        var actualFrameWidth = 0.0
        var actualFrameWidthAfterSetFrame = 0.0
        var contentViewFittingWidth: CGFloat = 0
        var effectiveMinimumWidth: CGFloat = 0
    }

    private struct ReuseResult {
        var windowCount = 0
        var sameInstance = false
        var canBecomeKey = false
        var appIsActive = false
        var isKeyWindow = false
    }

    // MARK: - Tests

    @Test("window is floating, movable, resizable and scrollable")
    func floatingMovableResizableWindow() throws {
        guard NSScreen.main != nil || !NSScreen.screens.isEmpty else { return }

        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)

        let traits = try #require(onMain { () -> Traits? in
            withSettingsWindow(store: store, marker: directory.lastPathComponent) { _, window in
                let scrollView = window.contentView as? NSScrollView
                return Traits(
                    levelRaw: window.level.rawValue,
                    isResizable: window.styleMask.contains(.resizable),
                    isMovable: window.isMovable,
                    isMovableByWindowBackground: window.isMovableByWindowBackground,
                    isReleasedWhenClosed: window.isReleasedWhenClosed,
                    hasTitleBar: window.styleMask.contains(.titled),
                    minWidth: window.minSize.width,
                    minHeight: window.minSize.height,
                    contentMinWidth: window.contentMinSize.width,
                    contentMinHeight: window.contentMinSize.height,
                    defaultContentWidth: window.contentLayoutRect.width,
                    defaultContentHeight: window.contentLayoutRect.height,
                    expectedContentHeight: expectedSettingsContentHeight(for: window),
                    hidesOnDeactivate: window.hidesOnDeactivate,
                    movesToActiveSpace: window.collectionBehavior.contains(.moveToActiveSpace),
                    isFullScreenAuxiliary: window.collectionBehavior.contains(.fullScreenAuxiliary),
                    contentViewIsScrollView: scrollView != nil,
                    documentViewExists: scrollView?.documentView != nil
                )
            }
        })

        #expect(traits.levelRaw == NSWindow.Level.floating.rawValue)
        #expect(traits.isResizable, "The settings window must be resizable")
        #expect(traits.isMovable, "The settings window must be movable")
        #expect(
            traits.isMovableByWindowBackground,
            "Dragging the settings window by its background must be enabled"
        )
        #expect(traits.hasTitleBar, "A titled window provides the standard drag area")
        #expect(!traits.isReleasedWhenClosed, "Reopening must be able to reuse the window")
        #expect(traits.minWidth <= 460, "minSize.width is \(traits.minWidth), expected <= 460")
        #expect(traits.minHeight <= 400, "minSize.height is \(traits.minHeight), expected <= 400")
        #expect(
            traits.contentMinWidth <= 460,
            "contentMinSize.width is \(traits.contentMinWidth), expected <= 460"
        )
        #expect(
            traits.contentMinHeight <= 400,
            "contentMinSize.height is \(traits.contentMinHeight), expected <= 400"
        )
        #expect(!traits.hidesOnDeactivate)
        #expect(traits.movesToActiveSpace)
        #expect(traits.isFullScreenAuxiliary)
        #expect(abs(traits.defaultContentWidth - 580) <= 10)
        #expect(
            abs(traits.defaultContentHeight - traits.expectedContentHeight) < 2,
            "content height \(traits.defaultContentHeight) does not match the screen-clamped default \(traits.expectedContentHeight)"
        )
        #expect(traits.contentViewIsScrollView)
        #expect(traits.documentViewExists, "The scroll view must host a document view")
    }

    @Test("requested 440x400 content size is honoured")
    func settingsWindowShrinksToRequestedSize() throws {
        guard NSScreen.main != nil || !NSScreen.screens.isEmpty else { return }

        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)

        let result = try #require(onMain { () -> ResizeResult? in
            withSettingsWindow(store: store, marker: directory.lastPathComponent) { _, window in
                var result = ResizeResult()
                result.requestedWidth = 440
                result.contentViewFittingWidth = window.contentView?.fittingSize.width ?? 0

                window.setContentSize(NSSize(width: 440, height: 400))
                RunLoop.main.run(until: Date().addingTimeInterval(0.15))
                window.contentView?.layoutSubtreeIfNeeded()
                result.actualContentWidth = window.contentLayoutRect.width
                result.actualContentHeight = window.contentLayoutRect.height
                result.actualFrameWidth = Double(window.frame.width)

                // The same effective minimum must not block a frame-level resize
                // either: a 440-point-wide frame plus the standard title bar.
                let target = NSRect(
                    x: window.frame.origin.x,
                    y: window.frame.origin.y,
                    width: 440,
                    height: 432
                )
                window.setFrame(target, display: true)
                RunLoop.main.run(until: Date().addingTimeInterval(0.15))
                window.contentView?.layoutSubtreeIfNeeded()
                result.actualFrameWidthAfterSetFrame = Double(window.frame.width)
                result.effectiveMinimumWidth = window.contentLayoutRect.width
                return result
            }
        })

        #expect(
            result.actualContentWidth <= 460,
            """
            setContentSize(440x400) produced a \(result.actualContentWidth)-point content width \
            (frame \(result.actualFrameWidth) pt); expected <= 460. \
            contentView.fittingSize.width=\(result.contentViewFittingWidth).
            """
        )
        #expect(
            result.actualFrameWidthAfterSetFrame <= 460,
            """
            setFrame(width: 440) produced a \(result.actualFrameWidthAfterSetFrame)-point frame; \
            the effective content minimum is \(result.effectiveMinimumWidth) pt.
            """
        )
    }

    @Test("reopening reuses the window and it can become key")
    func settingsWindowReusesInstance() throws {
        guard NSScreen.main != nil || !NSScreen.screens.isEmpty else { return }

        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)

        let result = try #require(onMain { () -> ReuseResult? in
            withSettingsWindow(store: store, marker: directory.lastPathComponent) { controller, first in
                let firstNumber = first.windowNumber
                controller.showSettings()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))

                let matches = settingsWindows(marker: directory.lastPathComponent)
                return ReuseResult(
                    windowCount: matches.count,
                    sameInstance: matches.count == 1 && matches[0] === first,
                    canBecomeKey: first.canBecomeKey,
                    appIsActive: NSApp.isActive,
                    isKeyWindow: matches.first(where: { $0.windowNumber == firstNumber })?.isKeyWindow ?? false
                )
            }
        })

        #expect(result.windowCount == 1, "Reopening must not create a second settings window")
        #expect(result.sameInstance, "Reopening must reuse the same NSWindow instance")
        #expect(result.canBecomeKey, "The settings window must be able to become key")

        // A bare `swift test` process is not a LaunchServices foreground app, so
        // NSApp.activate() may be denied and no window can become key. Only
        // assert key status when the host genuinely became active; otherwise the
        // limitation is documented here instead of producing a flaky failure.
        if result.appIsActive {
            #expect(
                result.isKeyWindow,
                "In an active app, makeKeyAndOrderFront should make the settings window key"
            )
        }
    }

    // MARK: - Helpers

    /// Shows the settings window, locates the instance belonging to `marker`, runs
    /// `body`, then closes the window. `marker` is the unique storage directory
    /// name that appears in the window's storage-path label.
    private func withSettingsWindow<T>(
        store: ClipboardStore,
        marker: String,
        _ body: (StatusItemController, NSWindow) -> T
    ) -> T? {
        let controller = StatusItemController(
            store: store,
            drawer: DrawerController(store: store),
            hotkeyManager: HotkeyManager()
        )
        controller.retentionManager = RetentionManager(store: store)
        controller.showSettings()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        guard let window = settingsWindows(marker: marker).first else {
            controller.remove()
            return nil
        }

        // Isolate this window from SettingsWindowTests, which finds the window by
        // its localized title. The title change is local to this test and is not
        // restored because the window is closed immediately afterwards.
        window.title = "\(window.title) [\(marker)]"

        defer {
            window.close()
            controller.remove()
        }
        return body(controller, window)
    }

    private func settingsWindows(marker: String) -> [NSWindow] {
        NSApp.windows.filter { window in
            guard let content = window.contentView else { return false }
            return descendants(of: content).contains { view in
                if let field = view as? NSTextField {
                    return field.stringValue.contains(marker)
                }
                if let button = view as? NSButton {
                    return button.title.contains(marker)
                }
                return false
            }
        }
    }
}
