import AppKit
import Foundation
import Testing
@testable import Cippenheimer

@MainActor
@Suite("Drawer and settings UI", .serialized)
struct DrawerUITests {
    private func sampleStore() throws -> (store: ClipboardStore, directory: URL) {
        let directory = try makeTemporaryDirectory()
        let items = [
            ClipboardItem(kind: .text, text: "Hello UI", sourceAppName: "Tests", sourceColorHex: "#4ECDC4", contentHash: "ui-h1"),
            ClipboardItem(kind: .url, urlString: "https://example.com", urlTitle: "Example", sourceAppName: "Safari", sourceColorHex: "#5567FF", contentHash: "ui-h2"),
            ClipboardItem(kind: .color, colorHex: "#12AB34", sourceAppName: "Design", sourceColorHex: "#FF8C42", contentHash: "ui-h3")
        ]
        let store = try makeStore(directory: directory, items: items)
        return (store, directory)
    }

    @Test func drawerContentBuildsCardsAndAccessibility() throws {
        let (store, directory) = try sampleStore()
        defer { removeTemporaryDirectory(directory) }

        let (hasCard, hasSearchField, searchLabel) = onMain { () -> (Bool, Bool, String) in
            let content = DrawerContentView(frame: NSRect(x: 0, y: 0, width: 1200, height: 430))
            content.reload(
                pinboards: [],
                activePinboardID: nil,
                items: store.items,
                selectedIndex: 0
            )
            content.layoutSubtreeIfNeeded()
            let views = descendants(of: content)
            AccessibilityConfigurator.configureDrawer(root: content)
            let search = views.compactMap { $0 as? NSSearchField }.first
            return (
                views.contains { $0 is DrawerCardView },
                search != nil,
                search?.accessibilityLabel() ?? ""
            )
        }

        #expect(hasCard)
        #expect(hasSearchField)
        #expect(!searchLabel.isEmpty)
    }

    @Test func drawerCloseButtonInvokesClose() throws {
        var closed = false
        let found = onMain { () -> Bool in
            let content = DrawerContentView(frame: NSRect(x: 0, y: 0, width: 1200, height: 430))
            content.onCloseRequested = { closed = true }
            content.layoutSubtreeIfNeeded()
            let button = descendants(of: content).compactMap { $0 as? NSButton }.first {
                $0.toolTip == L10n.tr(L10nKey.closeDrawer)
            }
            button?.performClick(nil)
            return button != nil
        }
        #expect(found)
        #expect(closed)
    }

    @Test func drawerShowHideAndFrame() throws {
        guard NSScreen.main != nil || !NSScreen.screens.isEmpty else { return }
        let (store, directory) = try sampleStore()
        defer { removeTemporaryDirectory(directory) }

        let (visible, frame, hiddenAfter) = onMain { () -> (Bool, NSRect, Bool) in
            let drawer = DrawerController(store: store)
            drawer.show()
            let visible = drawer.isVisible
            let frame = drawer.frame
            drawer.hide()
            return (visible, frame, !drawer.isVisible)
        }

        #expect(visible)
        #expect(frame.height >= 400)
        #expect(frame.width > 600)
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            #expect(abs(frame.minY - (screen.visibleFrame.minY + 12)) < 30)
        }
        #expect(hiddenAfter)
    }

    @Test func settingsWindowBuilds() throws {
        guard NSScreen.main != nil || !NSScreen.screens.isEmpty else { return }
        let (store, directory) = try sampleStore()
        defer { removeTemporaryDirectory(directory) }

        let (hasScrollView, hasDocument) = onMain { () -> (Bool, Bool) in
            let drawer = DrawerController(store: store)
            let manager = HotkeyManager()
            let controller = StatusItemController(
                store: store,
                drawer: drawer,
                hotkeyManager: manager
            )
            controller.retentionManager = RetentionManager(store: store)
            controller.perform(#selector(StatusItemController.openSettings))
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))

            let title = L10n.tr(L10nKey.settingsTitle)
            guard let window = NSApp.windows.first(where: { $0.title == title }) else {
                return (false, false)
            }
            defer { window.close() }
            let scroll = window.contentView as? NSScrollView
            return (scroll != nil, scroll?.documentView != nil)
        }

        #expect(hasScrollView)
        #expect(hasDocument)
    }
}
