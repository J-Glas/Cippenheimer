import AppKit
import Foundation
import Testing
@testable import Cippenheimer

@Suite("Encrypted history recovery", .serialized)
@MainActor
struct HistoryArchiveTests {
    @Test func corruptLegacyDataRemainsIntactAcrossSaveAndReload() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let original = Data("unreadable history".utf8)
        let url = directory.appendingPathComponent("items.json")
        try original.write(to: url)
        let store = ClipboardStore(storageDirectory: directory, pasteboard: .withUniqueName())
        #expect(store.persistenceIssue != nil)
        store.clearHistory(keepPinned: false)
        store.save()
        #expect(try Data(contentsOf: url) == original)

        try Data("[]".utf8).write(to: url)
        store.reload()
        #expect(store.persistenceIssue == nil)
        #expect(StoreCipher.shared.isEncryptedFile(at: url))
    }

    @Test func migrationPreservesAnImmutableImageAcrossUnrelatedEdits() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let payload = Data(repeating: 0xA5, count: 128 * 1024)
        let image = ClipboardItem(kind: .image, imagePNGData: payload, contentHash: "image")
        let note = ClipboardItem(kind: .text, text: "A", contentHash: "text")
        let store = try makeStore(directory: directory, items: [image, note])
        #expect(store.persistenceIssue == nil)
        let records = directory.appendingPathComponent("records")
        let files = try FileManager.default.contentsOfDirectory(at: records, includingPropertiesForKeys: nil)
        let imageURL = try #require(files.first { url in
            // Records are AAD-bound to their UUID filename; derive the same AAD.
            let aad = Data("record:\(url.deletingPathExtension().lastPathComponent)".utf8)
            guard let data = try? StoreCipher.shared.readEncryptedFile(at: url, authenticating: aad),
                  let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return record["kind"] as? String == "image"
        })
        let ciphertext = try Data(contentsOf: imageURL)
        _ = store.updateItemText(id: note.id, text: "B")
        #expect(try Data(contentsOf: imageURL) == ciphertext)
        let restored = ClipboardStore(storageDirectory: directory, pasteboard: .withUniqueName())
        #expect(restored.item(withID: image.id)?.imagePNGData == payload)
        #expect(restored.item(withID: note.id)?.text == "B")
        restored.clearHistory(keepPinned: false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: records.path).isEmpty)
    }

    @Test func staleInstanceCannotOverwriteAnotherWriter() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let first = try makeStore(directory: directory)
        let stale = ClipboardStore(storageDirectory: directory, pasteboard: .withUniqueName())
        let board = first.addPinboard(name: "Keep")
        _ = stale.addPinboard(name: "Stale")
        #expect(stale.persistenceIssue != nil)
        stale.reload()
        #expect(stale.pinboards.map(\.id) == [board.id])
        #expect(stale.persistenceIssue == nil)
    }

    @Test func auxiliaryPlaintextFilesAreEncryptedWithoutChangingContents() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let data = Data(#"{"version":1}"#.utf8)
        let urls = ["tags.json", "smart-filters.json"].map { directory.appendingPathComponent($0) }
        for url in urls { try data.write(to: url) }
        let result = StoreCipher.shared.migrateStore(at: directory)
        #expect(result.encryptedCount == 2)
        for url in urls { #expect(try StoreCipher.shared.readEncryptedFile(at: url) == data) }
        #expect(StoreCipher.shared.migrateStore(at: directory).encryptedCount == 0)
    }

    @Test func declaredSourceExclusionIsCheckedBeforePayloadCapture() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let store = ClipboardStore(storageDirectory: directory, pasteboard: pasteboard)
        let previous = store.excludedBundleIDs
        defer { store.excludedBundleIDs = previous }
        store.excludedBundleIDs = previous.union(["  com.Example.Private  "])
        let item = NSPasteboardItem()
        #expect(item.setString("excluded", forType: .string))
        #expect(item.setString("com.example.private", forType: .init("org.nspasteboard.source")))
        _ = pasteboard.clearContents()
        #expect(pasteboard.writeObjects([item]))
        #expect(store.capturePasteboard() == nil)
        #expect(store.items.isEmpty)
    }

    @Test func pausedCopyIsSkippedAfterResume() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let store = ClipboardStore(storageDirectory: directory, pasteboard: pasteboard)
        store.isPaused = true
        _ = pasteboard.clearContents()
        #expect(pasteboard.setString("private", forType: .string))
        #expect(store.capturePasteboard() == nil)
        store.isPaused = false
        #expect(store.pollNow() == nil)
        #expect(store.items.isEmpty)
    }
}
