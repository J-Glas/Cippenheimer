import Foundation
import Testing
@testable import Cippenheimer

/// Covers the lossless backup format, its password encryption and the merge
/// semantics used when restoring into a live history.
struct HistoryBackupTests {
    private let password = "correct horse battery staple"

    private func makePayload() -> HistoryBackupPayload {
        let board = Pinboard(name: "Work", colorHex: "#FF6B6B")
        let tag = Tag(name: "important", colorHex: "#00C896")
        let text = ClipboardItem(
            kind: .text,
            text: "hello backup",
            sourceAppName: "Notes",
            contentHash: "hash-text",
            isPinned: true,
            pinboardIDs: [board.id]
        )
        let image = ClipboardItem(
            kind: .image,
            imagePNGData: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]),
            contentHash: "hash-image",
            byteSize: 6
        )
        let rich = ClipboardItem(
            kind: .richText,
            text: "rich",
            rtfData: Data("{\\rtf1 rich}".utf8),
            html: "<b>rich</b>",
            contentHash: "hash-rich"
        )
        var query = ClipboardQuery()
        query.searchText = "hello"
        let filter = SmartFilter(name: "Greetings", query: query)
        return HistoryBackupPayload(
            items: [text, image, rich],
            pinboards: [board],
            tags: [tag],
            tagAssignments: [text.id.uuidString: [tag.id.uuidString]],
            smartFilters: [filter]
        )
    }

    // MARK: - Round trips

    @Test func plainBackupRoundTripsEverything() throws {
        let payload = makePayload()
        let data = try HistoryBackupCodec.encode(payload, password: nil)
        #expect(!HistoryBackupCodec.isEncrypted(data))
        #expect(data.starts(with: HistoryBackupCodec.plainMagic))

        let restored = try HistoryBackupCodec.decode(data, password: nil)
        #expect(restored.items == payload.items)
        #expect(restored.pinboards == payload.pinboards)
        #expect(restored.tags == payload.tags)
        #expect(restored.tagAssignments == payload.tagAssignments)
        #expect(restored.smartFilters == payload.smartFilters)
        #expect(restored.items[1].imagePNGData == payload.items[1].imagePNGData)
        #expect(restored.items[2].rtfData == payload.items[2].rtfData)
    }

    @Test func encryptedBackupRoundTripsWithThePassword() throws {
        let payload = makePayload()
        let data = try HistoryBackupCodec.encode(payload, password: password)
        #expect(HistoryBackupCodec.isEncrypted(data))
        #expect(!data.starts(with: HistoryBackupCodec.plainMagic))
        // The plaintext content must not appear anywhere in the file.
        #expect(data.range(of: Data("hello backup".utf8)) == nil)

        let restored = try HistoryBackupCodec.decode(data, password: password)
        #expect(restored.items == payload.items)
        #expect(restored.smartFilters == payload.smartFilters)
    }

    @Test func backupFileRoundTripsThroughDisk() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let payload = makePayload()
        let url = directory.appendingPathComponent("Cippenheimer-Test.cipbackup")

        try HistoryBackupCodec.encode(payload, password: password).write(to: url, options: .atomic)
        let data = try Data(contentsOf: url)
        #expect(HistoryBackupCodec.isEncrypted(data))
        let restored = try HistoryBackupCodec.decode(data, password: password)
        #expect(restored.items == payload.items)
        #expect(restored.pinboards == payload.pinboards)
    }

    @Test func emptyPasswordProducesAPlainBackup() throws {
        let data = try HistoryBackupCodec.encode(makePayload(), password: "")
        #expect(!HistoryBackupCodec.isEncrypted(data))
    }

    // MARK: - Failure modes

    @Test func wrongPasswordFailsClosed() throws {
        let data = try HistoryBackupCodec.encode(makePayload(), password: password)
        #expect(throws: HistoryBackupError.wrongPassword) {
            try HistoryBackupCodec.decode(data, password: "not the password")
        }
    }

    @Test func missingPasswordIsReported() throws {
        let data = try HistoryBackupCodec.encode(makePayload(), password: password)
        #expect(throws: HistoryBackupError.passwordRequired) {
            try HistoryBackupCodec.decode(data, password: nil)
        }
    }

    @Test func tamperedCiphertextIsRejected() throws {
        var data = try HistoryBackupCodec.encode(makePayload(), password: password)
        // Flip a byte inside the ciphertext (after magic + salt).
        let index = HistoryBackupCodec.encryptedMagic.count + HistoryBackupCodec.saltLength + 3
        data[index] ^= 0xFF
        #expect(throws: HistoryBackupError.wrongPassword) {
            try HistoryBackupCodec.decode(data, password: password)
        }
    }

    @Test func foreignFilesAreRejected() {
        #expect(throws: HistoryBackupError.notABackup) {
            try HistoryBackupCodec.decode(Data("just some text".utf8), password: nil)
        }
        #expect(throws: HistoryBackupError.notABackup) {
            try HistoryBackupCodec.decode(Data(), password: nil)
        }
        let truncated = HistoryBackupCodec.encryptedMagic + Data([1, 2, 3])
        #expect(throws: HistoryBackupError.notABackup) {
            try HistoryBackupCodec.decode(truncated, password: password)
        }
    }

    @Test func unsupportedFormatVersionIsRejected() throws {
        var payload = makePayload()
        payload.formatVersion = 99
        let data = try HistoryBackupCodec.encode(payload, password: nil)
        #expect(throws: HistoryBackupError.unsupportedVersion(99)) {
            try HistoryBackupCodec.decode(data, password: nil)
        }
    }

    @Test func corruptedPlainJSONIsRejected() {
        let data = HistoryBackupCodec.plainMagic + Data("{ not json".utf8)
        #expect(throws: HistoryBackupError.notABackup) {
            try HistoryBackupCodec.decode(data, password: nil)
        }
    }

    // MARK: - Merge semantics

    @Test func mergeDeduplicatesByHashAndMatchesPinboardsByName() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        let localBoard = Pinboard(name: "Work", colorHex: "#FF6B6B")
        var localItem = ClipboardItem(
            kind: .text,
            text: "shared content",
            contentHash: "hash-shared",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        // Import recomputes hashes from payloads; seed the local item with the
        // same genuine hash so duplicate detection behaves like production.
        localItem.contentHash = ClipboardStore.recomputedContentHash(for: localItem)
        let store = try makeStore(directory: directory, items: [localItem], pinboards: [localBoard])
        #expect(store.items.count == 1)

        // The backup carries the same content under a different identity, plus
        // a new item, a case-variant pinboard name and a genuinely new board.
        let importedBoard = Pinboard(name: "work", colorHex: "#000000")
        let newBoard = Pinboard(name: "Ideas", colorHex: "#FFB84D")
        let duplicate = ClipboardItem(
            kind: .text,
            text: "shared content",
            contentHash: "hash-shared",
            createdAt: Date(timeIntervalSince1970: 1_699_999_000),
            pinboardIDs: [importedBoard.id]
        )
        let newcomer = ClipboardItem(
            kind: .text,
            text: "new content",
            contentHash: "hash-new",
            createdAt: Date(timeIntervalSince1970: 1_700_000_100),
            pinboardIDs: [newBoard.id]
        )

        let report = store.mergeImportedItems([duplicate, newcomer], pinboards: [importedBoard, newBoard])
        #expect(report.addedItems == 1)
        #expect(report.skippedDuplicates == 1)
        #expect(report.addedPinboards == 1)
        #expect(report.itemIDMap[duplicate.id] == localItem.id)
        #expect(report.pinboardIDMap[importedBoard.id] == localBoard.id)
        #expect(store.items.count == 2)
        #expect(store.pinboards.count == 2)

        // The duplicate kept its local identity and gained no phantom board.
        let merged = try #require(store.item(withID: localItem.id))
        #expect(merged.pinboardIDs == [localBoard.id])
        // The newcomer is pinned to the newly created board and sorts first.
        let addedID = try #require(report.itemIDMap[newcomer.id])
        let added = try #require(store.item(withID: addedID))
        #expect(added.isPinned)
        #expect(store.items.first?.id == added.id)
    }

    @Test func mergeIsIdempotent() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)
        let item = ClipboardItem(kind: .text, text: "once", contentHash: "hash-once")

        let first = store.mergeImportedItems([item], pinboards: [])
        #expect(first.addedItems == 1)
        let second = store.mergeImportedItems([item], pinboards: [])
        #expect(second.addedItems == 0)
        #expect(second.skippedDuplicates == 1)
        #expect(store.items.count == 1)
    }

    @Test func mergeGivesCollidingIdentifiersAFreshIdentity() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let existing = ClipboardItem(kind: .text, text: "local", contentHash: "hash-local")
        let store = try makeStore(directory: directory, items: [existing])

        // Same UUID as the local item but different content.
        let collider = ClipboardItem(
            id: existing.id,
            kind: .text,
            text: "imported",
            contentHash: "hash-imported"
        )
        let report = store.mergeImportedItems([collider], pinboards: [])
        #expect(report.addedItems == 1)
        let localID = try #require(report.itemIDMap[collider.id])
        #expect(localID != existing.id)
        #expect(store.items.count == 2)
        #expect(Set(store.items.map(\.id)).count == 2)
    }
}