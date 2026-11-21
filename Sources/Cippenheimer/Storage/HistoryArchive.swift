import CryptoKit
import Foundation
import Darwin

/// The encrypted index is the commit point. Records are immutable and written first,
/// so interruption leaves either the previous generation or the new one readable.
final class HistoryArchive {
    struct Snapshot {
        var items: [ClipboardItem]
        var boards: [Pinboard]
    }

    private struct Index: Codable {
        var version = 1
        var generation = UUID()
        /// Monotonic commit counter for rollback detection (nil in legacy indexes).
        var sequence: Int?
        var records: [UUID]
        var boards: [Pinboard]
    }

    enum ArchiveError: Error {
        case unsupportedVersion, duplicateIdentifier, changedOnDisk, lockUnavailable, missingIndex
    }

    private let directory: URL
    private let cipher = StoreCipher.shared
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    /// Content fingerprints of the last committed generation. Storing hashes
    /// instead of full items avoids retaining a second copy of every image/RTF
    /// payload in memory just to detect unchanged records on the next write.
    private var previous: [UUID: String] = [:]
    private var references: [UUID: UUID] = [:]
    private var generation: UUID?
    private var lastBoards: [Pinboard]?
    private(set) var needsMigration = false
    private var indexURL: URL { directory.appendingPathComponent("items.json") }
    private var boardsURL: URL { directory.appendingPathComponent("pinboards.json") }
    private var recordsURL: URL { directory.appendingPathComponent("records", isDirectory: true) }

    init(directory: URL) {
        self.directory = directory
        decoder.dateDecodingStrategy = .iso8601
        encoder.dateEncodingStrategy = .iso8601
    }

    func load() throws -> Snapshot {
        try withStoreLock {
            // Read the index ONCE and derive both the encryption flag and the
            // content from the same buffer (no TOCTOU between two reads).
            let rawIndex = try? Data(contentsOf: indexURL)
            let indexWasEncrypted = rawIndex.map { cipher.isEncrypted($0) } ?? false
            let data: Data?
            if let rawIndex, indexWasEncrypted {
                data = (try? cipher.decrypt(rawIndex, authenticating: Self.indexAAD))
                    ?? (try? cipher.decrypt(rawIndex))
            } else {
                data = rawIndex
            }
            // Only an ENCRYPTED index-shaped document is a valid commit point.
            if let data, indexWasEncrypted, isIndex(data) {
                let index = try decodeIndex(data)
                let sequence = index.sequence ?? 0
                let highWater = readHighWater()
                guard sequence >= highWater else {
                    // An older index replayed over a newer one: reject the rollback.
                    throw ArchiveError.changedOnDisk
                }
                if sequence > highWater { writeHighWater(sequence) }
                var items: [ClipboardItem] = []
                var mapped: [UUID: UUID] = [:]
                for reference in index.records {
                    let record = try readRecord(reference)
                    let item = try decoder.decode(ClipboardItem.self, from: record)
                    guard mapped.updateValue(reference, forKey: item.id) == nil else {
                        throw ArchiveError.duplicateIdentifier
                    }
                    items.append(item)
                }
                generation = index.generation
                references = mapped
                previous = Dictionary(uniqueKeysWithValues: items.map { ($0.id, Self.fingerprint(of: $0)) })
                lastBoards = index.boards
                needsMigration = false
                // Repair the compatibility copy after an interrupted commit.
                let boardsData = (try? cipher.readEncryptedFile(at: boardsURL, authenticating: Self.boardsAAD))
                    ?? (try? cipher.readEncryptedFile(at: boardsURL))
                if boardsData.flatMap({ try? decoder.decode([Pinboard].self, from: $0) }) != index.boards {
                    try cipher.writeEncryptedFile(data: encoder.encode(index.boards), to: boardsURL, authenticating: Self.boardsAAD)
                }
                try removeOrphans(keeping: Set(index.records))
                return Snapshot(items: items, boards: index.boards)
            }

            if hasEncryptedRecords() {
                // A completed migration is marked. Any plaintext/missing index
                // afterwards is a downgrade or injection: fail closed.
                if migrationMarkerExists() {
                    throw ArchiveError.missingIndex
                }
                // Interrupted FIRST migration (records written, index not yet
                // committed): allow only a genuine legacy ARRAY to self-heal. An
                // index-shaped plaintext object is never a legitimate legacy
                // store and is always rejected, closing the downgrade bypass.
                guard let data, !isIndex(data) else {
                    throw ArchiveError.missingIndex
                }
            }
            let items = try data.map { try decoder.decode([ClipboardItem].self, from: $0) } ?? []
            let boardsData = try readIfPresent(boardsURL, authenticating: Self.boardsAAD)
            let boards = try boardsData.map { try decoder.decode([Pinboard].self, from: $0) } ?? []
            guard Set(items.map(\.id)).count == items.count else { throw ArchiveError.duplicateIdentifier }
            generation = nil
            references = [:]
            previous = [:]
            lastBoards = nil
            needsMigration = data != nil || boardsData != nil
            return Snapshot(items: items, boards: boards)
        }
    }

    func write(_ snapshot: Snapshot) throws {
        try withStoreLock {
            let existing = try readIfPresent(indexURL, authenticating: Self.indexAAD)
            let current = try existing.flatMap { isIndex($0) ? try decodeIndex($0).generation : nil }
            guard generation == current else { throw ArchiveError.changedOnDisk }

            var mapped: [UUID: UUID] = [:]
            var ordered: [UUID] = []
            for item in snapshot.items {
                let reference: UUID
                if let old = references[item.id], previous[item.id] == Self.fingerprint(of: item) {
                    reference = old
                } else {
                    reference = UUID()
                    let data = try encoder.encode(item)
                    try cipher.writeEncryptedFile(data: data, to: recordURL(reference), authenticating: Self.recordAAD(reference))
                    if needsMigration {
                        guard try cipher.readEncryptedFile(at: recordURL(reference), authenticating: Self.recordAAD(reference)) == data else {
                            throw StoreCipherError.verificationFailed(recordURL(reference))
                        }
                    }
                }
                guard mapped.updateValue(reference, forKey: item.id) == nil else {
                    throw ArchiveError.duplicateIdentifier
                }
                ordered.append(reference)
            }

            // The index includes board memberships and definitions in one atomic commit.
            var index = Index(records: ordered, boards: snapshot.boards)
            index.sequence = readHighWater() + 1
            try cipher.writeEncryptedFile(data: encoder.encode(index), to: indexURL, authenticating: Self.indexAAD)
            writeHighWater(index.sequence ?? 0)
            let obsolete = Set(references.values).subtracting(ordered)
            generation = index.generation
            references = mapped
            previous = Dictionary(uniqueKeysWithValues: snapshot.items.map { ($0.id, Self.fingerprint(of: $0)) })
            needsMigration = false
            // Mark the store as fully migrated so a later plaintext index is rejected.
            try? Data("1".utf8).write(to: markerURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: markerURL.path)
            if lastBoards != snapshot.boards {
                try cipher.writeEncryptedFile(data: encoder.encode(snapshot.boards), to: boardsURL, authenticating: Self.boardsAAD)
                lastBoards = snapshot.boards
            }
            for reference in obsolete {
                try FileManager.default.removeItem(at: recordURL(reference))
            }
        }
    }

    /// Collision-resistant fingerprint covering every stored field.
    ///
    /// `contentHash` already hashes text, HTML, URL, color, files, RTF and the
    /// image payload; the favicon and the metadata fields are added here so an
    /// unchanged record can be reused without re-encoding or re-encrypting it.
    /// Fields are length-prefixed so separator characters inside a value cannot
    /// alias two different metadata tuples.
    static func fingerprint(of item: ClipboardItem) -> String {
        var hasher = SHA256()
        func absorb(_ field: String) {
            let data = Data(field.utf8)
            var length = UInt64(data.count).bigEndian
            withUnsafeBytes(of: &length) { hasher.update(bufferPointer: $0) }
            hasher.update(data: data)
        }
        func absorb(_ payload: Data) {
            var length = UInt64(payload.count).bigEndian
            withUnsafeBytes(of: &length) { hasher.update(bufferPointer: $0) }
            hasher.update(data: payload)
        }
        absorb(item.contentHash)
        absorb(item.faviconData == nil ? "0" : "1")
        if let favicon = item.faviconData {
            absorb(favicon)
        }
        absorb(item.kind.rawValue)
        absorb(item.isPinned ? "1" : "0")
        absorb(item.pinboardIDs.map(\.uuidString).sorted().joined(separator: ","))
        absorb(item.urlTitle ?? "")
        absorb(item.sourceAppName)
        absorb(item.sourceBundleID ?? "")
        absorb(item.sourceColorHex)
        absorb(String(item.createdAt.timeIntervalSinceReferenceDate))
        absorb(String(item.byteSize))
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Additional authenticated data binds each encrypted file to its identity,
    /// so a record swapped to another UUID filename (or a rolled-back generation)
    /// is rejected. Legacy files without AAD remain readable via the fallback.
    private static func recordAAD(_ reference: UUID) -> Data {
        Data("record:\(reference.uuidString)".utf8)
    }
    private static let indexAAD = Data("cippenheimer-index-v1".utf8)
    private static let boardsAAD = Data("cippenheimer-boards-v1".utf8)

    private func readRecord(_ reference: UUID) throws -> Data {
        let url = recordURL(reference)
        if let data = try? cipher.readEncryptedFile(at: url, authenticating: Self.recordAAD(reference)) {
            return data
        }
        // Legacy record written before AAD binding; upgrade it opportunistically.
        let data = try cipher.readEncryptedFile(at: url)
        try? cipher.writeEncryptedFile(data: data, to: url, authenticating: Self.recordAAD(reference))
        return data
    }

    private var markerURL: URL { directory.appendingPathComponent(".encrypted-store") }
    private var generationURL: URL { directory.appendingPathComponent(".generation") }
    private static let generationAAD = Data("cippenheimer-generation".utf8)

    /// Highest committed sequence, stored encrypted so a local attacker cannot
    /// lower it to enable a rollback to an older index.
    private func readHighWater() -> Int {
        guard let data = try? cipher.readEncryptedFile(at: generationURL, authenticating: Self.generationAAD)
            ?? cipher.readEncryptedFile(at: generationURL) else { return 0 }
        return Int(String(decoding: data, as: UTF8.self)) ?? 0
    }

    private func writeHighWater(_ value: Int) {
        try? cipher.writeEncryptedFile(
            data: Data(String(value).utf8), to: generationURL, authenticating: Self.generationAAD
        )
    }

    private func migrationMarkerExists() -> Bool {
        FileManager.default.fileExists(atPath: markerURL.path)
    }

    private func hasEncryptedRecords() -> Bool {
        guard FileManager.default.fileExists(atPath: recordsURL.path),
              let names = try? FileManager.default.contentsOfDirectory(atPath: recordsURL.path) else {
            return false
        }
        return names.contains { $0.hasSuffix(".enc") }
    }

    private func readIfPresent(_ url: URL, authenticating: Data? = nil) throws -> Data? {
        do {
            let data = try Data(contentsOf: url)
            guard cipher.isEncrypted(data) else { return data }
            if let authenticating,
               let decrypted = try? cipher.decrypt(data, authenticating: authenticating) {
                return decrypted
            }
            // Legacy file written before AAD binding (empty AAD).
            return try cipher.decrypt(data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func isIndex(_ data: Data) -> Bool {
        data.first(where: { ![9, 10, 13, 32].contains($0) }) == 123
    }

    private func decodeIndex(_ data: Data) throws -> Index {
        let index = try decoder.decode(Index.self, from: data)
        guard index.version == 1 else { throw ArchiveError.unsupportedVersion }
        return index
    }

    private func recordURL(_ reference: UUID) -> URL {
        recordsURL.appendingPathComponent(reference.uuidString).appendingPathExtension("enc")
    }

    private func removeOrphans(keeping references: Set<UUID>) throws {
        guard FileManager.default.fileExists(atPath: recordsURL.path) else { return }
        for url in try FileManager.default.contentsOfDirectory(at: recordsURL, includingPropertiesForKeys: nil) {
            guard url.pathExtension == "enc",
                  let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  !references.contains(id) else { continue }
            try FileManager.default.removeItem(at: url)
        }
    }

    private func withStoreLock<T>(_ body: () throws -> T) throws -> T {
        try AppPaths.ensureDirectory(directory)
        let descriptor = open(directory.appendingPathComponent(".history.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw ArchiveError.lockUnavailable }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw ArchiveError.lockUnavailable }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}

/// Coalesces live mutations and gives explicit saves, reloads and shutdown a flush barrier.
final class HistoryWriter: @unchecked Sendable {
    private let archive: HistoryArchive
    private let queue = DispatchQueue(label: "io.github.cippenheimer.history", qos: .utility)
    private let lock = NSLock()
    private var pending: HistoryArchive.Snapshot?
    private var scheduled = false
    private var issue: String?

    init(directory: URL) {
        archive = HistoryArchive(directory: directory)
    }

    var persistenceIssue: String? { lock.withLock { issue } }

    func load() throws -> (HistoryArchive.Snapshot, Bool) {
        try queue.sync {
            let snapshot = try archive.load()
            lock.withLock { issue = nil }
            return (snapshot, archive.needsMigration)
        }
    }

    func submit(_ snapshot: HistoryArchive.Snapshot, wait: Bool) {
        lock.lock()
        pending = snapshot
        if !scheduled {
            scheduled = true
            queue.async { self.drain() }
        }
        lock.unlock()
        if wait { flush() }
    }

    func flush() { queue.sync {} }

    private func drain() {
        while true {
            let snapshot: HistoryArchive.Snapshot? = lock.withLock {
                guard let snapshot = pending else {
                    scheduled = false
                    return nil
                }
                pending = nil
                return snapshot
            }
            guard let snapshot else { return }
            do {
                try archive.write(snapshot)
                lock.withLock { issue = nil }
            } catch {
                lock.withLock { issue = "History could not be saved. Check storage access and reload." }
                NSLog("Cippenheimer: encrypted history commit failed.")
            }
        }
    }
}
