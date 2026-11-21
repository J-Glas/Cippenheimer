import AppKit
import Foundation
import Testing
@testable import Cippenheimer

@Suite("Drawer overflow menu")
struct OverflowMenuTests {
    @Test func pinboardMenuUpdatesMultipleItemsAndPersists() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let items = ["One", "Two"].map { ClipboardItem(kind: .text, text: $0, contentHash: $0) }
        let store = try makeStore(directory: directory, items: items)
        let board = store.addPinboard(name: "Project")
        let ids = Set(items.map(\.id))
        try onMain {
            let drawer = DrawerController(store: store)
            drawer.show()
            defer { drawer.hide() }
            for expectedState: NSControl.StateValue in [.off, .on] {
                let menu = drawer.makeAssignmentMenu(for: ids)
                let entry = try #require(menu.item(withTitle: board.name))
                #expect(entry.state == expectedState)
                let action = try #require(entry.action)
                #expect(NSApplication.shared.sendAction(action, to: entry.target, from: entry))
                let reopened = ClipboardStore(storageDirectory: directory)
                let expected = expectedState == .off ? ids : Set<UUID>()
                #expect(Set(reopened.items(in: board.id).map(\.id)) == expected)
            }
        }
    }

    @Test func overflowMenuOffersSettings() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)
        let settingsTitle = L10n.tr(L10nKey.settings)

        let item = onMain { () -> NSMenuItem? in
            let drawer = DrawerController(store: store)
            let menu = drawer.makePinboardMenu(pinboardID: nil)
            return menu.items.first { $0.title == settingsTitle }
        }

        #expect(item != nil)
        #expect(item?.action != nil)
    }

    @Test func settingsMenuActionPostsNotification() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)

        let received = onMain { () -> Bool in
            let drawer = DrawerController(store: store)
            let menu = drawer.makePinboardMenu(pinboardID: nil)
            guard let item = menu.items.first(where: { $0.title == L10n.tr(L10nKey.settings) }),
                  let action = item.action else {
                return false
            }

            var posted = false
            let observer = NotificationCenter.default.addObserver(
                forName: Notification.Name("Cippenheimer.openSettings"),
                object: nil,
                queue: nil
            ) { _ in
                posted = true
            }
            defer { NotificationCenter.default.removeObserver(observer) }

            NSApplication.shared.sendAction(action, to: item.target, from: item)
            return posted
        }

        #expect(received)
    }
}
