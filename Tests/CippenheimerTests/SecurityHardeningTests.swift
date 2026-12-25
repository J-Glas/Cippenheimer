import AppKit
import CommonCrypto
import CryptoKit
import Foundation
import Testing
@testable import Cippenheimer

/// Regression tests for the pre-publication security audit fixes.
struct SecurityHardeningTests {
    // MARK: - File permissions (CIP-05)

    @Test func ensureDirectoryIsOwnerOnly() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CippenheimerPermissions-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        try AppPaths.ensureDirectory(directory)

        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        #expect(permissions == 0o700)
    }

    @Test func recordDirectoryIsOwnerOnly() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let archive = HistoryArchive(directory: directory)
        try archive.write(HistoryArchive.Snapshot(items: [ClipboardItem(kind: .text, text: "x", contentHash: "x")], boards: []))
        let records = directory.appendingPathComponent("records")
        let attributes = try FileManager.default.attributesOfItem(atPath: records.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        #expect(permissions == 0o700)
    }

    @Test func existingDirectoryIsTightened() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CippenheimerPermissions-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)

        try AppPaths.ensureDirectory(directory)

        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        #expect(permissions == 0o700)
    }

    // MARK: - Capture limits (CIP-01)

    @Test func oversizedPasteboardTextIsTruncated() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let pasteboard = NSPasteboard.withUniqueName()
        let store = ClipboardStore(storageDirectory: directory, pasteboard: pasteboard)

        let huge = String(repeating: "a", count: 3 * 1024 * 1024)
        pasteboard.clearContents()
        pasteboard.setString(huge, forType: .string)
        let item = try #require(store.capturePasteboard())
        let text = try #require(item.text)
        #expect(text.utf8.count <= 2 * 1024 * 1024)
        #expect(!text.isEmpty)
    }

    @Test func normalPasteboardTextIsUnchanged() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let pasteboard = NSPasteboard.withUniqueName()
        let store = ClipboardStore(storageDirectory: directory, pasteboard: pasteboard)

        pasteboard.clearContents()
        pasteboard.setString("hello security audit", forType: .string)
        let item = try #require(store.capturePasteboard())
        #expect(item.text == "hello security audit")
    }

    // MARK: - Fingerprint integrity (CIP-09)

    @Test func fingerprintCannotAliasMetadataWithSeparators() {
        let id = UUID()
        let first = ClipboardItem(
            id: id, kind: .url, urlString: "https://example.com",
            urlTitle: "x\u{1E}y", sourceAppName: "z", contentHash: "same-hash"
        )
        let second = ClipboardItem(
            id: id, kind: .url, urlString: "https://example.com",
            urlTitle: "x", sourceAppName: "y\u{1E}z", contentHash: "same-hash"
        )
        #expect(HistoryArchive.fingerprint(of: first) != HistoryArchive.fingerprint(of: second))
    }

    @Test func identicalItemsShareAFingerprint() {
        let item = ClipboardItem(kind: .text, text: "stable", contentHash: "h")
        #expect(HistoryArchive.fingerprint(of: item) == HistoryArchive.fingerprint(of: item))
    }

    // MARK: - Plaintext downgrade rejection (CIP-04)

    @Test func plaintextIndexIsRejectedOnceRecordsExist() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let archive = HistoryArchive(directory: directory)
        let item = ClipboardItem(kind: .text, text: "genuine", contentHash: "genuine-hash")
        try archive.write(HistoryArchive.Snapshot(items: [item], boards: []))

        // Replace the encrypted index with a plaintext legacy array.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let injected = ClipboardItem(kind: .text, text: "injected", contentHash: "injected-hash")
        try encoder.encode([injected]).write(to: directory.appendingPathComponent("items.json"))

        var rejected = false
        do {
            _ = try archive.load()
        } catch {
            rejected = true
        }
        #expect(rejected, "a plaintext index must not be adopted once encrypted records exist")
    }

    @Test func genuineLegacyPlaintextStoreStillMigrates() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let item = ClipboardItem(kind: .text, text: "legacy", contentHash: "legacy-hash")
        try encoder.encode([item]).write(to: directory.appendingPathComponent("items.json"))

        let archive = HistoryArchive(directory: directory)
        let snapshot = try archive.load()
        #expect(snapshot.items.count == 1)
        #expect(archive.needsMigration)
    }

    // MARK: - Backup KDF compatibility (CIP-06)

    @Test func legacyIterationBackupsStillDecode() throws {
        let payload = HistoryBackupPayload(
            items: [ClipboardItem(kind: .text, text: "legacy backup", contentHash: "h")],
            pinboards: []
        )
        let data = try HistoryBackupCodec.encode(
            payload, password: "audit-password", rounds: HistoryBackupCodec.legacyPBKDF2Rounds
        )
        let restored = try HistoryBackupCodec.decode(data, password: "audit-password")
        #expect(restored.items == payload.items)
    }

    @Test func currentIterationBackupsDecode() throws {
        let payload = HistoryBackupPayload(
            items: [ClipboardItem(kind: .text, text: "current backup", contentHash: "h")],
            pinboards: []
        )
        let data = try HistoryBackupCodec.encode(payload, password: "audit-password")
        #expect(data.starts(with: HistoryBackupCodec.parameterizedMagic))
        let restored = try HistoryBackupCodec.decode(data, password: "audit-password")
        #expect(restored.items == payload.items)
    }

    @Test func legacyHeaderlessEncryptedBackupStillDecodes() throws {
        // Construct a CIPBKP1E file (no rounds header) with the legacy 210k KDF,
        // exercising the decode probe for pre-parameterization backups.
        let payload = HistoryBackupPayload(
            items: [ClipboardItem(kind: .text, text: "old", contentHash: "h")], pinboards: []
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, enc in
            var container = enc.singleValueContainer()
            try container.encode(String(date.timeIntervalSinceReferenceDate))
        }
        encoder.outputFormatting = [.sortedKeys]
        let json = try encoder.encode(payload)
        let password = "legacy-password"
        let salt = Data((0..<16).map { _ in UInt8.random(in: UInt8.min...UInt8.max) })
        var derived = Data(count: 32)
        let passwordBytes = Array(password.utf8)
        let status = derived.withUnsafeMutableBytes { derivedBuffer in
            salt.withUnsafeBytes { saltBuffer in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2), password, passwordBytes.count,
                    saltBuffer.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    HistoryBackupCodec.legacyPBKDF2Rounds,
                    derivedBuffer.bindMemory(to: UInt8.self).baseAddress, 32
                )
            }
        }
        #expect(status == kCCSuccess)
        let sealed = try AES.GCM.seal(json, using: SymmetricKey(data: derived))
        let legacy = HistoryBackupCodec.encryptedMagic + salt + sealed.combined!
        let restored = try HistoryBackupCodec.decode(legacy, password: password)
        #expect(restored.items.first?.text == "old")
    }

    @Test func parameterizedHeaderRejectsAbsurdRounds() throws {
        let payload = HistoryBackupPayload(
            items: [ClipboardItem(kind: .text, text: "x", contentHash: "h")], pinboards: []
        )
        var data = try HistoryBackupCodec.encode(payload, password: "x")
        // Overwrite the 4-byte round count (after the 8-byte magic) with 0xFFFFFFFF.
        data[8] = 0xFF; data[9] = 0xFF; data[10] = 0xFF; data[11] = 0xFF
        #expect(throws: HistoryBackupError.notABackup) {
            try HistoryBackupCodec.decode(data, password: "x")
        }
    }

    // MARK: - AAD record binding (CIP-08)

    @Test func swappedRecordsAreRejected() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let archive = HistoryArchive(directory: directory)
        let first = ClipboardItem(kind: .text, text: "A", contentHash: "ha")
        let second = ClipboardItem(kind: .text, text: "B", contentHash: "hb")
        try archive.write(HistoryArchive.Snapshot(items: [first, second], boards: []))

        let records = directory.appendingPathComponent("records")
        let files = try FileManager.default.contentsOfDirectory(at: records, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "enc" }
        #expect(files.count == 2)
        let data0 = try Data(contentsOf: files[0])
        let data1 = try Data(contentsOf: files[1])
        try data1.write(to: files[0])
        try data0.write(to: files[1])

        var rejected = false
        do {
            _ = try archive.load()
        } catch {
            rejected = true
        }
        #expect(rejected, "swapping AAD-bound records between filenames must fail closed")
    }

    @Test func legacyRecordsWithoutAADStillLoad() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let archive = HistoryArchive(directory: directory)
        let item = ClipboardItem(kind: .text, text: "legacy", contentHash: "hl")
        try archive.write(HistoryArchive.Snapshot(items: [item], boards: []))

        // Rewrite the record without AAD to simulate a pre-binding file.
        let records = directory.appendingPathComponent("records")
        let file = try #require(
            FileManager.default.contentsOfDirectory(at: records, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "enc" }
        )
        let aad = Data("record:\(file.deletingPathExtension().lastPathComponent)".utf8)
        let plaintext = try StoreCipher.shared.readEncryptedFile(at: file, authenticating: aad)
        try StoreCipher.shared.writeEncryptedFile(data: plaintext, to: file)

        let snapshot = try archive.load()
        #expect(snapshot.items.count == 1)
        #expect(snapshot.items.first?.text == "legacy")
    }

    // MARK: - Symlink / fallback hardening (CIP-17)

    @Test func symlinkedLockFileIsRejected() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let target = directory.appendingPathComponent("elsewhere.lock")
        FileManager.default.createFile(atPath: target.path, contents: Data())
        try FileManager.default.createSymbolicLink(
            at: directory.appendingPathComponent(".history.lock"),
            withDestinationURL: target
        )

        let archive = HistoryArchive(directory: directory)
        var rejected = false
        do {
            _ = try archive.load()
        } catch {
            rejected = true
        }
        #expect(rejected, "a symlinked lock file must fail closed (O_NOFOLLOW)")
    }

    @Test func applicationSupportFallbackIsUserPrivate() {
        // The fallback must never be the world-writable temporary directory.
        let path = AppPaths.applicationSupport.path
        #expect(!path.hasPrefix(FileManager.default.temporaryDirectory.path))
        #expect(path.hasSuffix("Cippenheimer"))
    }

    // MARK: - Import policy (CIP-07)

    @Test func importSkipsPasswordManagerSourcesWhenPolicyEnabled() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)
        let previous = store.ignoreSensitiveContent
        store.ignoreSensitiveContent = true
        defer { store.ignoreSensitiveContent = previous }

        let secret = ClipboardItem(
            kind: .text, text: "pw",
            sourceBundleID: "com.1password.1password", sourceAppName: "1Password",
            contentHash: "secret-hash"
        )
        let normal = ClipboardItem(kind: .text, text: "ok", contentHash: "normal-hash")
        let report = store.mergeImportedItems([secret, normal], pinboards: [])
        #expect(report.skippedSensitive == 1)
        #expect(report.addedItems == 1)
        #expect(store.items.count == 1)
        #expect(store.items.first?.text == "ok")
    }

    @Test func importRecomputesForgedHashes() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)
        let forged = ClipboardItem(kind: .text, text: "one", contentHash: "forged-hash")
        _ = store.mergeImportedItems([forged], pinboards: [])
        let added = try #require(store.items.first)
        #expect(added.contentHash != "forged-hash")
        #expect(added.contentHash == ClipboardStore.recomputedContentHash(for: added))
    }

    @Test func importedFilePathsAreSanitized() {
        let paths = ["/Users/me/file.txt", "relative/path", "/tmp/a\u{0}b", "/tmp/line\nbreak", String(repeating: "/x", count: 3000)]
        let clean = ClipboardStore.sanitizedFilePaths(paths)
        // Tab/newline are legal APFS characters and must survive (no data loss).
        #expect(clean == ["/Users/me/file.txt", "/tmp/line\nbreak"])
    }

    // MARK: - CIP-04 review fixes (index-shaped bypass, TOCTOU, migration lockout)

    @Test func plaintextIndexShapedObjectIsRejected() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let archive = HistoryArchive(directory: directory)
        let item = ClipboardItem(kind: .text, text: "genuine", contentHash: "g")
        try archive.write(HistoryArchive.Snapshot(items: [item], boards: []))

        // Inject a plaintext INDEX-SHAPED object (the old guard missed this).
        let injected = Data(#"{"version":1,"generation":"\#(UUID().uuidString)","records":[],"boards":[]}"#.utf8)
        try injected.write(to: directory.appendingPathComponent("items.json"))

        var rejected = false
        do { _ = try archive.load() } catch { rejected = true }
        #expect(rejected, "a plaintext index-shaped object must be rejected once records exist")
    }

    @Test func completedMigrationRejectsPlaintextArrayDowngrade() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let archive = HistoryArchive(directory: directory)
        try archive.write(HistoryArchive.Snapshot(items: [ClipboardItem(kind: .text, text: "x", contentHash: "x")], boards: []))
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([ClipboardItem(kind: .text, text: "evil", contentHash: "e")])
            .write(to: directory.appendingPathComponent("items.json"))
        var rejected = false
        do { _ = try archive.load() } catch { rejected = true }
        #expect(rejected)
    }

    @Test func interruptedFirstMigrationSelfHeals() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let archive = HistoryArchive(directory: directory)
        try archive.write(HistoryArchive.Snapshot(items: [ClipboardItem(kind: .text, text: "x", contentHash: "x")], boards: []))
        // Simulate a crash before the index commit: records exist, marker removed,
        // and the old plaintext legacy array is still present.
        try FileManager.default.removeItem(at: directory.appendingPathComponent(".encrypted-store"))
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let legacy = ClipboardItem(kind: .text, text: "legacy", contentHash: "l")
        try encoder.encode([legacy]).write(to: directory.appendingPathComponent("items.json"))

        let snapshot = try archive.load()
        #expect(snapshot.items.map(\.text) == ["legacy"])
        #expect(archive.needsMigration)
    }

    // MARK: - CIP-08 rollback detection (generation counter)

    @Test func replayedOlderIndexIsRejected() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let archive = HistoryArchive(directory: directory)
        let first = ClipboardItem(kind: .text, text: "v1", contentHash: "h1")
        try archive.write(HistoryArchive.Snapshot(items: [first], boards: []))
        let olderIndex = try Data(contentsOf: directory.appendingPathComponent("items.json"))

        let second = ClipboardItem(kind: .text, text: "v2", contentHash: "h2")
        try archive.write(HistoryArchive.Snapshot(items: [first, second], boards: []))

        // Replay the older (lower-sequence) index over the newer one.
        try olderIndex.write(to: directory.appendingPathComponent("items.json"))
        var rejected = false
        do { _ = try archive.load() } catch { rejected = true }
        #expect(rejected, "a replayed older index must be rejected (rollback)")
    }

    // MARK: - CIP-04 tags/filters downgrade protection

    @Test func plaintextTagsRejectedAfterMigration() throws {
        configureTestCipher()
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = TagStore(storageDirectory: directory)
        _ = store.createTag(name: "Real")
        try Data(#"{"version":1,"tags":[],"assignments":{}}"#.utf8)
            .write(to: directory.appendingPathComponent("tags.json"))
        let reloaded = TagStore(storageDirectory: directory)
        #expect(reloaded.tags.isEmpty)
    }

    @Test func legacyPlaintextTagsStillLoad() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let json = ##"{"version":1,"tags":[{"id":"\##(UUID().uuidString)","name":"Legacy","colorHex":"#FF0000","createdAt":"2026-01-01T00:00:00Z"}],"assignments":{}}"##
        try Data(json.utf8).write(to: directory.appendingPathComponent("tags.json"))
        let store = TagStore(storageDirectory: directory)
        #expect(store.tags.count == 1)
        #expect(store.tags.first?.name == "Legacy")
    }

    // MARK: - CIP-02/07 review fixes (per-item cap, timestamp clamp)

    @Test func importSkipsOversizedItemPayloads() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)
        let huge = ClipboardItem(kind: .image, imagePNGData: Data(count: 33 * 1024 * 1024), contentHash: "huge")
        let normal = ClipboardItem(kind: .text, text: "ok", contentHash: "ok")
        let report = store.mergeImportedItems([huge, normal], pinboards: [])
        #expect(report.skippedOversized == 1)
        #expect(report.addedItems == 1)
        #expect(store.items.count == 1)
    }

    @Test func importClampsFarFutureTimestamps() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)
        let future = ClipboardItem(kind: .text, text: "future", contentHash: "f", createdAt: Date().addingTimeInterval(86_400 * 365))
        _ = store.mergeImportedItems([future], pinboards: [])
        let added = try #require(store.items.first)
        #expect(added.createdAt <= Date())
    }

    @Test func importSkipsOversizedHTMLPayloads() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)
        let html = String(repeating: "a", count: 2 * 1024 * 1024 + 1)
        let hostile = ClipboardItem(kind: .html, html: html, contentHash: "hostile")
        let report = store.mergeImportedItems([hostile], pinboards: [])
        #expect(report.skippedOversized == 1)
        #expect(report.addedItems == 0)
        #expect(store.items.isEmpty)
    }

    @Test func importKeepsCaptureBoundaryTruncatedHTML() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)
        let limit = 2 * 1024 * 1024
        let source = String(repeating: "a", count: limit - 1) + "é"
        let boundaryTruncated = String(decoding: Data(source.utf8).prefix(limit), as: UTF8.self)
        #expect(boundaryTruncated.utf8.count == limit + 2)

        let captured = ClipboardItem(kind: .html, html: boundaryTruncated, contentHash: "captured")
        let report = store.mergeImportedItems([captured], pinboards: [])
        #expect(report.skippedOversized == 0)
        #expect(report.addedItems == 1)
        #expect(store.items.first?.html == boundaryTruncated)
    }

    @Test func importSkipsEditedTextOneByteOverCap() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)
        let limit = 2 * 1024 * 1024
        let edited = ClipboardItem(
            kind: .text,
            text: String(repeating: "a", count: limit + 1),
            contentHash: "edited"
        )

        let report = store.mergeImportedItems([edited], pinboards: [])
        #expect(report.skippedOversized == 1)
        #expect(report.addedItems == 0)
    }

    @Test func importSkipsUnreadableImagePayloadBelowByteCap() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)
        let hostile = ClipboardItem(kind: .image, imagePNGData: Data([1, 2, 3]), contentHash: "hostile")
        let report = store.mergeImportedItems([hostile], pinboards: [])
        #expect(report.skippedOversized == 1)
        #expect(report.addedItems == 0)
        #expect(store.items.isEmpty)
    }

    @Test func importKeepsValidSmallImage() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)
        let png = try #require(smallPNG())
        let valid = ClipboardItem(kind: .image, imagePNGData: png, contentHash: "valid")
        let report = store.mergeImportedItems([valid], pinboards: [])
        #expect(report.skippedOversized == 0)
        #expect(report.addedItems == 1)
        #expect(store.items.first?.imagePNGData == png)
    }

    @Test func importStripsUnsafeFaviconButKeepsItem() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)
        let hostile = ClipboardItem(
            kind: .url,
            urlString: "https://example.com",
            faviconData: Data([1, 2, 3]),
            contentHash: "hostile"
        )
        let report = store.mergeImportedItems([hostile], pinboards: [])
        #expect(report.skippedOversized == 0)
        #expect(report.addedItems == 1)
        #expect(store.items.first?.faviconData == nil)
    }

    @Test func importBoundsFilePathCount() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)
        let paths = (0...500).map { "/tmp/file-\($0)" }
        let hostile = ClipboardItem(kind: .file, filePaths: paths, contentHash: "hostile")
        let report = store.mergeImportedItems([hostile], pinboards: [])
        #expect(report.addedItems == 1)
        #expect(store.items.first?.filePaths.count == 500)
    }

    // MARK: - Import limits (CIP-02)

    @Test func importLimitsRejectOversizedPayloads() {
        let manyItems = (0...StatusItemController.maximumImportItems).map {
            ClipboardItem(kind: .text, text: "x", contentHash: "h\($0)")
        }
        let payload = HistoryBackupPayload(items: manyItems, pinboards: [])
        #expect(StatusItemController.importLimitsExceeded(payload))

        let normal = HistoryBackupPayload(
            items: [ClipboardItem(kind: .text, text: "x", contentHash: "h")], pinboards: []
        )
        #expect(!StatusItemController.importLimitsExceeded(normal))
    }

    @Test func ownerOnlyWriteCreatesAndReplacesWith0600Permissions() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let url = directory.appendingPathComponent("export.txt")

        try StatusItemController.writeOwnerOnly(Data("first".utf8), to: url)
        var attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: url.path)
        try StatusItemController.writeOwnerOnly(Data("second".utf8), to: url)
        attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try String(decoding: Data(contentsOf: url), as: UTF8.self) == "second")
    }

    @Test func ownerOnlyWriteRemovesInheritedACLs() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        runSystemTool(
            "/bin/chmod",
            ["+a", "everyone allow read,write,execute,file_inherit,directory_inherit", directory.path]
        )
        let url = directory.appendingPathComponent("acl-test.txt")

        try StatusItemController.writeOwnerOnly(Data("acl".utf8), to: url)

        let listing = runSystemTool("/bin/ls", ["-le", url.path])
        #expect(!listing.contains("group:everyone"))
    }

    @Test func ownerOnlyWriteSupportsLongDestinationNames() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let url = directory.appendingPathComponent(String(repeating: "n", count: 240) + ".txt")

        try StatusItemController.writeOwnerOnly(Data("long-name".utf8), to: url)
        #expect(try String(decoding: Data(contentsOf: url), as: UTF8.self) == "long-name")
    }

    @discardableResult
    private func runSystemTool(_ launchPath: String, _ arguments: [String]) -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
        } catch {
            #expect(Bool(false))
            return ""
        }
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    private func smallPNG() -> Data? {
        guard let representation = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 1,
            pixelsHigh: 1,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        return representation.representation(using: .png, properties: [:])
    }
}
