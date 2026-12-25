import AppKit
import Foundation
import Testing
@testable import Cippenheimer

@MainActor
@Suite("History limit and text editing", .serialized)
struct HistoryAndEditingTests {
    private func seededItems() -> [ClipboardItem] {
        let now = Date()
        return (0..<5).map { index in
            ClipboardItem(
                kind: .text,
                text: "entry \(index)",
                sourceAppName: "Tests",
                contentHash: "limit-\(index)",
                createdAt: now.addingTimeInterval(TimeInterval(-index))
            )
        }
    }

    @Test func limitTrimsOldestUnpinnedItems() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory, items: seededItems())
        let board = store.addPinboard(name: "Keep")
        let oldest = store.items.last!
        store.setPinned(true, itemID: oldest.id, pinboardID: board.id)

        store.setHistoryLimit(2, persist: false)

        let unpinned = store.items.filter { !$0.isPinned }
        #expect(unpinned.count == 2)
        #expect(store.items.count == 3)
        #expect(store.items.contains { $0.id == oldest.id })
        #expect(store.historyLimit == 2)
    }

    @Test func unlimitedLimitKeepsEverything() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory, items: seededItems())
        store.setHistoryLimit(0, persist: false)
        #expect(store.historyLimit == 0)
        #expect(store.items.count == 5)
    }

    @Test func limitPersistsAcrossReload() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let defaults = UserDefaults.standard
        let key = "Cippenheimer.historyLimit"
        let previous = defaults.object(forKey: key)
        defer {
            if let previous {
                defaults.set(previous, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }

        let store = try makeStore(directory: directory, items: seededItems())
        store.setHistoryLimit(3, persist: true)

        let reloaded = ClipboardStore(storageDirectory: directory)
        #expect(reloaded.historyLimit == 3)
        #expect(reloaded.items.count == 3)
    }

    @Test func negativeLimitIsNormalizedToUnlimited() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let defaults = UserDefaults.standard
        let key = "Cippenheimer.historyLimit"
        let previous = defaults.object(forKey: key)
        defer {
            if let previous {
                defaults.set(previous, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }

        defaults.set(-1, forKey: key)
        let store = try makeStore(directory: directory, items: seededItems())
        #expect(store.historyLimit == ClipboardStore.unlimitedHistoryLimit)
        #expect(store.items.count == 5)
    }

    @Test func editedTextIsPersistedAndCopiedByCaller() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let item = ClipboardItem(
            kind: .text,
            text: "original",
            sourceAppName: "Tests",
            contentHash: "edit-hash"
        )
        let store = try makeStore(directory: directory, items: [item])
        let updated = try #require(store.updateItemText(id: item.id, text: "edited text"))
        #expect(updated.text == "edited text")
        #expect(updated.kind == .text)
        #expect(updated.byteSize == "edited text".utf8.count)
        #expect(updated.contentHash != item.contentHash)

        let reloaded = ClipboardStore(storageDirectory: directory)
        #expect(reloaded.item(withID: item.id)?.text == "edited text")
    }

    @Test func emptyEditIsRejected() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let item = ClipboardItem(kind: .text, text: "keep", sourceAppName: "Tests", contentHash: "keep-hash")
        let store = try makeStore(directory: directory, items: [item])
        #expect(store.updateItemText(id: item.id, text: "   \n ") == nil)
        #expect(store.item(withID: item.id)?.text == "keep")
    }
}
