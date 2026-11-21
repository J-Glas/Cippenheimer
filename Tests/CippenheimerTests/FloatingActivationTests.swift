import AppKit
import Foundation
import Testing
@testable import Cippenheimer

/// Verifies that opening settings activates the accessory app, presents a
/// floating key window and reuses that window when reopened.
///
/// The test runner is not the packaged `.app`, so the test sets the accessory
/// activation policy explicitly. Some test runners are not allowed by macOS to
/// bring a background process to the front. In that case the key-window
/// assertion is skipped and the floating-window contract is still verified;
/// real activation is exercised by launching the packaged application.
@MainActor
@Suite("Floating settings activation", .serialized)
struct FloatingActivationTests {
    private struct Snapshot {
        var found = false
        var levelIsFloating = false
        var canBecomeKey = false
        var isVisible = false
        var isResizable = false
        var hidesOnDeactivate = true
        var isMovableByWindowBackground = false
        var defaultContentSize = NSSize.zero
        var expectedContentHeight: CGFloat = 720
        var appPolicy: NSApplication.ActivationPolicy = .prohibited
        var appIsActive = false
        var windowIsKey = false
        var reusedSameWindow = false
    }

    @Test func settingsWindowActivatesFloatsAndReusesWindow() throws {
        // AppKit windows need a screen; skip on truly headless machines.
        guard NSScreen.main != nil || !NSScreen.screens.isEmpty else { return }

        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)

        let snapshot = onMain { () -> Snapshot in
            var snapshot = Snapshot()
            // `NSApp` is nil until AppKit's shared application is created.
            _ = NSApplication.shared
            let previousPolicy = NSApp.activationPolicy()
            // Match the packaged accessory app while this test runs.
            _ = NSApp.setActivationPolicy(.accessory)
            defer { _ = NSApp.setActivationPolicy(previousPolicy) }

            let controller = StatusItemController(
                store: store,
                drawer: DrawerController(store: store),
                hotkeyManager: HotkeyManager()
            )
            controller.retentionManager = RetentionManager(store: store)

            // Identify the window created by this controller without relying
            // on a global title lookup, which could race parallel UI tests.
            let existingWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
            controller.showSettings()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))

            let title = L10n.tr(L10nKey.settingsTitle)
            guard let window = NSApp.windows.first(where: {
                !existingWindows.contains(ObjectIdentifier($0)) && $0.title == title
            }) else {
                return snapshot
            }
            defer { window.close() }

            snapshot.found = true
            snapshot.levelIsFloating = window.level == .floating
            snapshot.canBecomeKey = window.canBecomeKey
            snapshot.isVisible = window.isVisible
            snapshot.isResizable = window.styleMask.contains(.resizable)
            snapshot.hidesOnDeactivate = window.hidesOnDeactivate
            snapshot.isMovableByWindowBackground = window.isMovableByWindowBackground
            snapshot.defaultContentSize = window.contentLayoutRect.size
            snapshot.expectedContentHeight = expectedSettingsContentHeight(for: window)
            snapshot.appPolicy = NSApp.activationPolicy()
            snapshot.appIsActive = NSApp.isActive
            snapshot.windowIsKey = window.isKeyWindow

            // Reopening while visible must present the same window instance.
            let windowsBeforeReopen = Set(NSApp.windows.map(ObjectIdentifier.init))
            controller.showSettings()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let createdOnReopen = NSApp.windows.filter {
                !windowsBeforeReopen.contains(ObjectIdentifier($0))
            }
            snapshot.reusedSameWindow =
                createdOnReopen.isEmpty
                && NSApp.windows.contains(where: { $0 === window })
            return snapshot
        }

        #expect(snapshot.found, "showSettings() must create the settings window")
        #expect(snapshot.levelIsFloating, "Settings must stay above normal windows")
        #expect(snapshot.canBecomeKey, "Settings must be able to receive keyboard focus")
        #expect(snapshot.isVisible, "Settings must be visible after showSettings()")
        #expect(snapshot.isResizable)
        #expect(!snapshot.hidesOnDeactivate, "Settings must remain visible when focus moves")
        #expect(snapshot.isMovableByWindowBackground)
        #expect(abs(snapshot.defaultContentSize.width - 580) <= 10)
        #expect(
            abs(snapshot.defaultContentSize.height - snapshot.expectedContentHeight) < 2,
            "content height \(snapshot.defaultContentSize.height) does not match the screen-clamped default \(snapshot.expectedContentHeight)"
        )
        #expect(snapshot.appPolicy == .accessory)
        #expect(snapshot.reusedSameWindow, "A second showSettings() must reuse the window")

        // macOS may refuse to activate the test-runner process. Only assert
        // key-window state when the runner actually permits activation; the
        // packaged app verifies the active path without this limitation.
        if snapshot.appIsActive {
            #expect(snapshot.windowIsKey, "The settings window must become key when active")
        }
    }
}
