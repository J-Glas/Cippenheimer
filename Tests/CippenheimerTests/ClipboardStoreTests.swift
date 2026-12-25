import AppKit
import Foundation
import Testing
@testable import Cippenheimer

private let sensitiveFilterKey = "Cippenheimer.ignoreSensitiveContent"

private func withSensitiveFilterDisabled(_ body: () throws -> Void) rethrows {
    let defaults = UserDefaults.standard
    let previous = defaults.object(forKey: sensitiveFilterKey)
    defaults.set(false, forKey: sensitiveFilterKey)
    defer {
        if let previous {
            defaults.set(previous, forKey: sensitiveFilterKey)
        } else {
            defaults.removeObject(forKey: sensitiveFilterKey)
        }
    }
    try body()
}

@MainActor
@Suite("ClipboardStore capture", .serialized)
struct ClipboardStoreCaptureTests {
    @Test func capturePlainText() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let snapshot = PasteboardSnapshot()
        defer { snapshot.restore() }

        try withSensitiveFilterDisabled {
            let store = try makeStore(directory: directory)
            let marker = uniqueTextMarker()
            #expect(writePasteboardString(marker))

            let captured = try #require(store.capturePasteboard())
            #expect(captured.kind == .text)
            #expect(captured.text == marker)
            #expect(captured.contentHash.count == 64)
            #expect(!captured.sourceAppName.isEmpty)
            #expect(store.items.count == 1)
            #expect(FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("items.json").path
            ))
        }
    }

    @Test func identicalContentIsDeduplicated() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let snapshot = PasteboardSnapshot()
        defer { snapshot.restore() }

        try withSensitiveFilterDisabled {
            let store = try makeStore(directory: directory)
            let marker = uniqueTextMarker()
            #expect(writePasteboardString(marker))
            let first = try #require(store.capturePasteboard())
            #expect(writePasteboardString(marker))
            let second = try #require(store.capturePasteboard())

            #expect(first.id == second.id)
            #expect(store.items.count == 1)
            #expect(store.items.filter { $0.text == marker }.count == 1)
        }
    }

    @Test func rgbTextBecomesColor() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let snapshot = PasteboardSnapshot()
        defer { snapshot.restore() }

        try withSensitiveFilterDisabled {
            let store = try makeStore(directory: directory)
            #expect(writePasteboardString("rgb(18, 171, 52)"))
            let captured = try #require(store.capturePasteboard())
            #expect(captured.kind == .color)
            #expect(captured.colorHex == "#12AB34")
        }
    }

    @Test func persistenceUsesEncryptedEnvelope() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let snapshot = PasteboardSnapshot()
        defer { snapshot.restore() }

        try withSensitiveFilterDisabled {
            let store = try makeStore(directory: directory)
            let marker = uniqueTextMarker()
            #expect(writePasteboardString(marker))
            let captured = try #require(store.capturePasteboard())
            let data = try Data(contentsOf: directory.appendingPathComponent("items.json"))
            #expect(StoreCipher.shared.isEncrypted(data))

            let reloaded = ClipboardStore(storageDirectory: directory)
            let restored = try #require(reloaded.item(withID: captured.id))
            #expect(restored.text == marker)
        }
    }

    @Test func ownWritesAndPausedPollingAreIgnored() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let snapshot = PasteboardSnapshot()
        defer { snapshot.restore() }

        try withSensitiveFilterDisabled {
            let store = try makeStore(directory: directory)
            #expect(writePasteboardString(uniqueTextMarker()))
            store.noteOwnWrite(changeCount: captureTestPasteboard.changeCount)
            #expect(store.pollNow() == nil)

            store.isPaused = true
            #expect(writePasteboardString(uniqueTextMarker()))
            #expect(store.pollNow() == nil)
            #expect(store.items.isEmpty)
        }
    }
}

@MainActor
@Suite("ClipboardStore pinboards", .serialized)
struct ClipboardStorePinboardTests {
    private func seededStore() throws -> (store: ClipboardStore, directory: URL, item: ClipboardItem) {
        let directory = try makeTemporaryDirectory()
        let item = ClipboardItem(
            kind: .text,
            text: "Pinned text",
            sourceAppName: "Tests",
            sourceColorHex: "#6C7BFF",
            contentHash: "seeded-hash"
        )
        let store = try makeStore(directory: directory, items: [item])
        return (store, directory, item)
    }

    @Test func lifecycle() throws {
        let (store, directory, item) = try seededStore()
        defer { removeTemporaryDirectory(directory) }

        let board = store.addPinboard(name: "Reading", colorHex: "#abc")
        #expect(board.colorHex == "#AABBCC")
        store.setPinned(true, itemID: item.id, pinboardID: board.id)
        #expect(store.isPinned(itemID: item.id, pinboardID: board.id))
        #expect(store.items(in: board.id).map(\.id) == [item.id])

        store.renamePinboard(id: board.id, to: "Later")
        store.setPinboardColor(id: board.id, colorHex: "rgb(255, 0, 0)")
        #expect(store.pinboards.first?.name == "Later")
        #expect(store.pinboards.first?.colorHex == "#FF0000")

        let reloaded = ClipboardStore(storageDirectory: directory)
        #expect(reloaded.pinboards.first?.id == board.id)
        #expect(reloaded.isPinned(itemID: item.id, pinboardID: board.id))

        reloaded.deletePinboard(id: board.id)
        #expect(reloaded.pinboards.isEmpty)
        #expect(!reloaded.isPinned(itemID: item.id, pinboardID: board.id))
        #expect(reloaded.item(withID: item.id)?.isPinned == false)
    }

    @Test func searchAndClearAndDelete() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let items = [
            ClipboardItem(kind: .text, text: "Quarterly report", sourceAppName: "Notes", contentHash: "h1"),
            ClipboardItem(kind: .url, urlString: "https://example.com/docs", urlTitle: "Docs", sourceAppName: "Safari", contentHash: "h2"),
            ClipboardItem(kind: .color, colorHex: "#12AB34", sourceAppName: "Design", contentHash: "h3")
        ]
        let store = try makeStore(directory: directory, items: items)

        #expect(store.filteredItems(pinboardID: nil, query: "report").map(\.contentHash) == ["h1"])
        #expect(store.filteredItems(pinboardID: nil, query: "safari").map(\.contentHash) == ["h2"])
        #expect(store.filteredItems(pinboardID: nil, query: "#12ab34").map(\.contentHash) == ["h3"])
        #expect(store.filteredItems(pinboardID: nil, query: "nothing").isEmpty)

        let pinned = store.items.first { $0.contentHash == "h1" }!
        let board = store.addPinboard(name: "Keep")
        store.setPinned(true, itemID: pinned.id, pinboardID: board.id)
        store.clearHistory(keepPinned: true)
        #expect(store.items.map(\.id) == [pinned.id])
        store.clearHistory(keepPinned: false)
        #expect(store.items.isEmpty)

        let another = ClipboardItem(kind: .text, text: "delete me", contentHash: "h4")
        let second = try makeStore(directory: directory, items: [another])
        second.deleteItem(id: another.id)
        #expect(second.items.isEmpty)
        #expect(ClipboardStore(storageDirectory: directory).items.isEmpty)
    }
}

@MainActor
@Suite("ClipboardStore privacy", .serialized)
struct ClipboardStorePrivacyTests {
    @Test func passwordManagerDetection() {
        #expect(ClipboardStore.isPasswordManagerSource(bundleID: "com.1password.1password", appName: "1Password"))
        #expect(ClipboardStore.isPasswordManagerSource(bundleID: "com.bitwarden.desktop", appName: "Bitwarden"))
        #expect(ClipboardStore.isPasswordManagerSource(bundleID: nil, appName: "Proton Pass"))
        #expect(!ClipboardStore.isPasswordManagerSource(bundleID: "com.apple.Safari", appName: "Safari"))
    }

    @Test(
        "Sensitive pasteboard types are not captured",
        arguments: [
            "org.nspasteboard.ConcealedType",
            "org.nspasteboard.TransientType",
            "com.Example.SensitiveType",
            "com.Example.PasswordType",
            "com.Example.SecretType",
            "com.Example.AutogeneratedType",
            "com.Example.Auto-GeneratedType"
        ]
    )
    func sensitivePasteboardTypesAreNotCaptured(_ rawType: String) throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        configureTestCipher()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let store = ClipboardStore(storageDirectory: directory, pasteboard: pasteboard)
        let item = NSPasteboardItem()
        let sensitiveType = NSPasteboard.PasteboardType(rawType)
        try #require(item.setString("synthetic private content", forType: .string))
        try #require(item.setString("1", forType: sensitiveType))
        _ = pasteboard.clearContents()
        try #require(pasteboard.writeObjects([item]))
        try #require(pasteboard.pasteboardItems?.contains { $0.types.contains(sensitiveType) } == true)
        #expect(store.capturePasteboard() == nil)
        #expect(store.items.isEmpty)
    }

    @Test func legacyPasswordManagerEntriesArePurged() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let secret = ClipboardItem(
            kind: .text,
            text: "legacy-secret",
            sourceBundleID: "com.1password.1password",
            sourceAppName: "1Password",
            contentHash: "secret-hash"
        )
        let regular = ClipboardItem(
            kind: .text,
            text: "harmless",
            sourceBundleID: "com.apple.Safari",
            sourceAppName: "Safari",
            contentHash: "regular-hash"
        )
        let store = try makeStore(directory: directory, items: [secret, regular])
        #expect(store.items.contains { $0.contentHash == "regular-hash" })
        #expect(!store.items.contains { $0.contentHash == "secret-hash" })

        let data = try Data(contentsOf: directory.appendingPathComponent("items.json"))
        let raw = String(data: data, encoding: .utf8) ?? ""
        #expect(!raw.contains("legacy-secret"))
    }

    @Test func purgeSensitiveHistoryReturnsCount() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let secret = ClipboardItem(
            kind: .text,
            text: "another-secret",
            sourceBundleID: "com.agilebits.onepassword7",
            sourceAppName: "1Password 7",
            contentHash: "secret-hash-2"
        )
        let regular = ClipboardItem(
            kind: .text,
            text: "keep-me",
            sourceBundleID: "com.apple.TextEdit",
            sourceAppName: "TextEdit",
            contentHash: "regular-hash-2"
        )

        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: sensitiveFilterKey)
        defer {
            if let previous {
                defaults.set(previous, forKey: sensitiveFilterKey)
            } else {
                defaults.removeObject(forKey: sensitiveFilterKey)
            }
        }

        defaults.set(false, forKey: sensitiveFilterKey)
        let store = try makeStore(directory: directory, items: [secret, regular])
        #expect(store.items.contains { $0.contentHash == "secret-hash-2" })

        defaults.set(true, forKey: sensitiveFilterKey)
        #expect(store.purgeSensitiveHistory() == 1)
        #expect(store.items.map(\.contentHash) == ["regular-hash-2"])
    }
}
