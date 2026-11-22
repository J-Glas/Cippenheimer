import AppKit
import CryptoKit
import Foundation
import LocalAuthentication
import Security

// MARK: - Errors

/// Errors thrown by `StoreCipher`.
enum StoreCipherError: Error, LocalizedError {
    case keychainFailure(OSStatus)
    case keyGenerationFailed(OSStatus)
    case invalidKeyData
    case encryptionFailed(Error?)
    case decryptionFailed(Error?)
    case notEncrypted
    case invalidEnvelope
    case unsupportedEnvelopeVersion(UInt8)
    case missingFile(URL)
    case readFailed(URL, Error)
    case writeFailed(URL, Error)
    case verificationFailed(URL)

    var errorDescription: String? {
        switch self {
        case .keychainFailure(let status):
            return "Keychain access failed (\(Self.keychainMessage(status)))."
        case .keyGenerationFailed(let status):
            return "Could not generate the encryption key (\(Self.keychainMessage(status)))."
        case .invalidKeyData:
            return "The stored encryption key has an unexpected format."
        case .encryptionFailed(let error):
            if let error {
                return "Encryption failed: \(error.localizedDescription)"
            }
            return "Encryption failed."
        case .decryptionFailed(let error):
            if let error {
                return "Decryption failed: \(error.localizedDescription)"
            }
            return "Decryption failed."
        case .notEncrypted:
            return "The file does not contain an encrypted Cippenheimer envelope."
        case .invalidEnvelope:
            return "The encrypted file envelope is truncated or corrupt."
        case .unsupportedEnvelopeVersion(let version):
            return "The encrypted file uses unsupported envelope version \(version)."
        case .missingFile(let url):
            return "The file does not exist: \(url.lastPathComponent)."
        case .readFailed(let url, let error):
            return "Could not read \(url.lastPathComponent): \(error.localizedDescription)"
        case .writeFailed(let url, let error):
            return "Could not write \(url.lastPathComponent): \(error.localizedDescription)"
        case .verificationFailed(let url):
            return "Round-trip verification failed for \(url.lastPathComponent)."
        }
    }

    private static func keychainMessage(_ status: OSStatus) -> String {
        if let message = SecCopyErrorMessageString(status, nil) as String? {
            return "\(message) [\(status)]"
        }
        return "OSStatus \(status)"
    }
}

// MARK: - StoreCipher

/// Encrypts clipboard history files at rest with AES-GCM (256-bit key).
///
/// The master key is generated with `SecRandomCopyBytes` on first use and stored in
/// the login keychain as a generic password. The keychain item is accessible after
/// first unlock, has no user-presence access control and never triggers an
/// authentication prompt for the app that created it.
///
/// Encrypted files use a small versioned envelope so they can be told apart from
/// legacy plaintext JSON files:
///
///     "PCENC1" | version (1 byte) | AES.GCM combined box (nonce + ciphertext + tag)
///
/// The cipher caches the master key after the first successful keychain lookup.
/// The cache is guarded by a lock, so `StoreCipher` can be used from several
/// threads (the clipboard store itself is still main-thread bound).
final class StoreCipher {
    static let shared = StoreCipher()

    /// Keychain generic-password attributes used for the master key.
    static let keychainService = "io.github.cippenheimer.app.encryption"
    static let keychainAccount = "master-key"

    /// Files that `migrateStore(at:)` checks for plaintext content.
    static let storeFileNames = ["items.json", "pinboards.json", "tags.json", "smart-filters.json"]

    /// Magic header that identifies an encrypted Cippenheimer file.
    static let magicHeader = Data("PCENC1".utf8)

    /// Current envelope version. Bump when the envelope layout changes.
    static let envelopeVersion: UInt8 = 1

    /// Header size in bytes: magic header plus one version byte.
    static let headerSize = magicHeader.count + 1

    private static let keyByteCount = 32

    private let service: String
    private let account: String

    private let keyLock = NSLock()
    private var cachedKey: SymmetricKey?
    private var injectedKey: SymmetricKey?

    init(
        service: String = StoreCipher.keychainService,
        account: String = StoreCipher.keychainAccount
    ) {
        self.service = service
        self.account = account
    }

    // MARK: Key management

    /// Returns the cached 256-bit master key, loading or creating it on first use.
    func masterKey(createIfMissing: Bool = true) throws -> SymmetricKey {
        keyLock.lock()
        defer { keyLock.unlock() }

        if let cachedKey {
            return cachedKey
        }
        if let injectedKey {
            cachedKey = injectedKey
            return injectedKey
        }
        let key: SymmetricKey
        if createIfMissing {
            key = try loadOrCreateMasterKey()
        } else if let existing = try readMasterKeyFromKeychain() {
            key = existing
        } else {
            throw StoreCipherError.keychainFailure(errSecItemNotFound)
        }
        cachedKey = key
        return key
    }

    /// Uses an ephemeral in-memory key. Intended for unit tests so they never
    /// touch the production keychain or trigger an access prompt.
    func useInMemoryKeyForTesting() {
        keyLock.lock()
        defer { keyLock.unlock() }
        guard injectedKey == nil else { return }
        let key = SymmetricKey(size: .bits256)
        injectedKey = key
        cachedKey = key
    }

    private func baseKeychainQuery() -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [
            kSecUseAuthenticationContext as String: context,
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]
    }

    /// Reads the master key from the keychain. Returns `nil` when no item exists.
    private func readMasterKeyFromKeychain() throws -> SymmetricKey? {
        var query = baseKeychainQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, data.count == Self.keyByteCount else {
                throw StoreCipherError.invalidKeyData
            }
            return SymmetricKey(data: data)
        case errSecItemNotFound:
            return nil
        default:
            throw StoreCipherError.keychainFailure(status)
        }
    }

    private func loadOrCreateMasterKey() throws -> SymmetricKey {
        if let existing = try readMasterKeyFromKeychain() {
            return existing
        }

        var bytes = [UInt8](repeating: 0, count: Self.keyByteCount)
        let randomStatus = bytes.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let baseAddress = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, Self.keyByteCount, baseAddress)
        }
        guard randomStatus == errSecSuccess else {
            throw StoreCipherError.keyGenerationFailed(randomStatus)
        }

        let keyData = Data(bytes)
        var attributes = baseKeychainQuery()
        attributes[kSecValueData as String] = keyData
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        switch addStatus {
        case errSecSuccess:
            return SymmetricKey(data: keyData)
        case errSecDuplicateItem:
            // Another process created the item between the read and the add.
            if let existing = try readMasterKeyFromKeychain() {
                return existing
            }
            throw StoreCipherError.keychainFailure(addStatus)
        default:
            throw StoreCipherError.keychainFailure(addStatus)
        }
    }

    // MARK: Data encryption

    /// Returns true when the data starts with the Cippenheimer encrypted-file header.
    func isEncrypted(_ data: Data) -> Bool {
        data.count >= Self.headerSize && data.starts(with: Self.magicHeader)
    }

    /// Returns true when the file exists and starts with the encrypted-file header.
    ///
    /// Missing, unreadable and corrupt files return `false`; callers can then decide
    /// whether to migrate them.
    func isEncryptedFile(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }

        guard let header = try? handle.read(upToCount: Self.headerSize) else {
            return false
        }
        return isEncrypted(header)
    }

    /// Encrypts arbitrary data and prepends the versioned envelope header.
    func encrypt(_ data: Data, authenticating: Data? = nil) throws -> Data {
        let key = try masterKey()

        let sealed: AES.GCM.SealedBox
        do {
            sealed = try AES.GCM.seal(data, using: key, authenticating: authenticating ?? Data())
        } catch {
            throw StoreCipherError.encryptionFailed(error)
        }
        guard let combined = sealed.combined else {
            throw StoreCipherError.encryptionFailed(nil)
        }

        var envelope = Data()
        envelope.reserveCapacity(Self.headerSize + combined.count)
        envelope.append(Self.magicHeader)
        envelope.append(Self.envelopeVersion)
        envelope.append(combined)
        return envelope
    }

    /// Decrypts data produced by `encrypt(_:)` and validates the envelope.
    func decrypt(_ data: Data, authenticating: Data? = nil) throws -> Data {
        guard isEncrypted(data) else {
            throw StoreCipherError.notEncrypted
        }
        let versionIndex = data.startIndex + Self.magicHeader.count
        let version = data[versionIndex]
        guard version == Self.envelopeVersion else {
            throw StoreCipherError.unsupportedEnvelopeVersion(version)
        }

        let payload = data.dropFirst(Self.headerSize)
        // AES-GCM combined box: 12-byte nonce plus 16-byte authentication tag.
        guard payload.count >= 28 else {
            throw StoreCipherError.invalidEnvelope
        }
        do {
            let box = try AES.GCM.SealedBox(combined: payload)
            return try AES.GCM.open(box, using: try masterKey(createIfMissing: false), authenticating: authenticating ?? Data())
        } catch let error as StoreCipherError {
            throw error
        } catch {
            throw StoreCipherError.decryptionFailed(error)
        }
    }

    // MARK: File helpers

    /// Reads a file and decrypts it. Throws `.notEncrypted` for plaintext files.
    func readEncryptedFile(at url: URL, authenticating: Data? = nil) throws -> Data {
        let data = try readData(at: url)
        guard isEncrypted(data) else {
            throw StoreCipherError.notEncrypted
        }
        return try decrypt(data, authenticating: authenticating)
    }

    /// Reads a file, transparently returning plaintext for legacy unencrypted files.
    ///
    /// This is the recommended helper for store loading: it keeps the app usable
    /// while the startup migration is still pending.
    func readFile(at url: URL) throws -> Data {
        let data = try readData(at: url)
        if isEncrypted(data) {
            return try decrypt(data)
        }
        return data
    }

    /// Encrypts a plaintext file in place, atomically and preserving permissions.
    ///
    /// Returns `true` when the file was encrypted and `false` when it already was.
    @discardableResult
    func encryptFile(at url: URL) throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw StoreCipherError.missingFile(url)
        }
        guard !isEncryptedFile(at: url) else {
            return false
        }

        let plaintext = try readData(at: url)
        let encrypted = try encrypt(plaintext)
        try atomicWrite(encrypted, to: url, verify: { written in
            let roundTrip = try self.decrypt(written)
            guard roundTrip == plaintext else {
                throw StoreCipherError.verificationFailed(url)
            }
        })
        return true
    }

    /// Decrypts an encrypted file in place, atomically and preserving permissions.
    ///
    /// Returns `true` when the file was decrypted and `false` when it already was
    /// plaintext. Corrupt encrypted files are left untouched and throw an error.
    @discardableResult
    func decryptFile(at url: URL) throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw StoreCipherError.missingFile(url)
        }
        guard isEncryptedFile(at: url) else {
            return false
        }

        let data = try readData(at: url)
        let plaintext = try decrypt(data)
        try atomicWrite(plaintext, to: url, verify: { written in
            guard written == plaintext else {
                throw StoreCipherError.verificationFailed(url)
            }
        })
        return true
    }

    /// Encrypts `data` and writes it atomically to `url`.
    ///
    /// Existing file permissions are preserved (new files are created with `0600`).
    func writeEncryptedFile(data: Data, to url: URL, authenticating: Data? = nil) throws {
        let encrypted = try encrypt(data, authenticating: authenticating)
        try atomicWrite(encrypted, to: url)
    }

    // MARK: Migration

    /// Encrypts legacy plaintext store files inside `directory` in place.
    ///
    /// The migration is idempotent and safe to call on every launch:
    /// - already encrypted files are left untouched,
    /// - missing files are reported, not created,
    /// - empty or non-JSON files are skipped, so corrupt data is never destroyed,
    /// - each replacement is written to a temporary file, decrypted and compared
    ///   with the original before the plaintext file is replaced,
    /// - failures are reported and logged without removing the original file.
    ///
    /// - Parameter createBackup: When `true`, a `*.plaintext-backup` copy is created
    ///   before encryption. Backups contain plaintext, so the default is `false`.
    /// - Returns: A report describing every file that was processed.
    @discardableResult
    func migrateStore(at directory: URL, createBackup: Bool = false) -> StoreMigrationReport {
        var report = StoreMigrationReport()
        let fileManager = FileManager.default

        guard fileManager.fileExists(atPath: directory.path) else {
            report.missingFiles = Self.storeFileNames.map {
                directory.appendingPathComponent($0)
            }
            return report
        }

        for fileName in Self.storeFileNames {
            let url = directory.appendingPathComponent(fileName)

            guard fileManager.fileExists(atPath: url.path) else {
                report.missingFiles.append(url)
                continue
            }
            guard !isEncryptedFile(at: url) else {
                report.alreadyEncryptedFiles.append(url)
                continue
            }

            do {
                let plaintext = try readData(at: url)
                guard !plaintext.isEmpty else {
                    report.skippedFiles.append(url)
                    NSLog("Cippenheimer: skipping encryption of empty file \(fileName)")
                    continue
                }
                guard Self.isPlausibleStoreJSON(plaintext) else {
                    report.skippedFiles.append(url)
                    NSLog("Cippenheimer: skipping encryption of non-JSON file \(fileName)")
                    continue
                }
                if createBackup {
                    try writePlaintextBackup(of: plaintext, for: url)
                }

                let encrypted = try encrypt(plaintext)
                try atomicWrite(encrypted, to: url, verify: { written in
                    let roundTrip = try self.decrypt(written)
                    guard roundTrip == plaintext else {
                        throw StoreCipherError.verificationFailed(url)
                    }
                })
                report.encryptedFiles.append(url)
            } catch let error as StoreCipherError {
                report.failures.append(StoreMigrationReport.Failure(url: url, error: error))
                NSLog("Cippenheimer: failed to encrypt \(fileName): \(error.localizedDescription)")
            } catch {
                report.failures.append(StoreMigrationReport.Failure(url: url, error: error))
                NSLog("Cippenheimer: failed to encrypt \(fileName): \(error)")
            }
        }

        return report
    }

    // MARK: Private helpers

    private func readData(at url: URL) throws -> Data {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw StoreCipherError.missingFile(url)
        }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw StoreCipherError.readFailed(url, error)
        }
    }

    /// Writes `data` to `url` through a temporary file in the same directory.
    ///
    /// The temporary file is verified (when `verify` is provided) before it replaces
    /// the original, so a failed write or verification never destroys the source.
    private func atomicWrite(
        _ data: Data,
        to url: URL,
        verify: ((Data) throws -> Void)? = nil
    ) throws {
        let fileManager = FileManager.default
        let directory = url.deletingLastPathComponent()

        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            // The record directory itself must be owner-only; `createDirectory`
            // otherwise leaves it at the umask default (0755), exposing the
            // listing even though the files are 0600.
            try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        } catch {
            throw StoreCipherError.writeFailed(url, error)
        }

        // Encrypted store files are always owner-only, even if a legacy file
        // existed with broader permissions.
        let permissions = NSNumber(value: 0o600)
        let tempURL = directory.appendingPathComponent(
            ".\(url.lastPathComponent).\(UUID().uuidString).tmp"
        )

        do {
            try data.write(to: tempURL, options: .atomic)
            try fileManager.setAttributes(
                [.posixPermissions: permissions],
                ofItemAtPath: tempURL.path
            )
            if let verify {
                let written = try Data(contentsOf: tempURL)
                try verify(written)
            }

            if fileManager.fileExists(atPath: url.path) {
                _ = try fileManager.replaceItemAt(url, withItemAt: tempURL, backupItemName: nil)
            } else {
                try fileManager.moveItem(at: tempURL, to: url)
            }
        } catch let error as StoreCipherError {
            try? fileManager.removeItem(at: tempURL)
            throw error
        } catch {
            try? fileManager.removeItem(at: tempURL)
            throw StoreCipherError.writeFailed(url, error)
        }
    }

    private func existingPermissions(at url: URL) -> NSNumber {
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           let permissions = attributes[.posixPermissions] as? NSNumber {
            return permissions
        }
        // Owner read/write only for files created by the cipher.
        return NSNumber(value: 0o600)
    }

    private func writePlaintextBackup(of data: Data, for url: URL) throws {
        let backupURL = url.appendingPathExtension("plaintext-backup")
        guard !FileManager.default.fileExists(atPath: backupURL.path) else {
            return
        }
        try data.write(to: backupURL, options: .atomic)
        try? FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o600)],
            ofItemAtPath: backupURL.path
        )
    }

    /// Accepts JSON arrays and objects only; store files are encoded arrays.
    private static func isPlausibleStoreJSON(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(
            with: data,
            options: [.fragmentsAllowed]
        ) else {
            return false
        }
        return object is [Any] || object is [String: Any]
    }
}

/// Summary of a `StoreCipher.migrateStore(at:)` run.
struct StoreMigrationReport {
    struct Failure {
        let url: URL
        let error: Error
    }

    var encryptedFiles: [URL] = []
    var alreadyEncryptedFiles: [URL] = []
    var missingFiles: [URL] = []
    var skippedFiles: [URL] = []
    var failures: [Failure] = []

    var encryptedCount: Int { encryptedFiles.count }
    var hasFailures: Bool { !failures.isEmpty }
}

// MARK: - Retention interval

/// How long unpinned clipboard history is kept before automatic cleanup.
enum RetentionInterval: String, CaseIterable, Codable, Identifiable {
    case daily
    case weekly
    case monthly
    case yearly
    case never

    var id: String { rawValue }

    /// Menu/title label shown in Settings.
    var displayName: String {
        switch self {
        case .daily: return L10n.tr("1 Day")
        case .weekly: return L10n.tr("1 Week")
        case .monthly: return L10n.tr("1 Month")
        case .yearly: return L10n.tr("1 Year")
        case .never: return L10n.tr("Never")
        }
    }

    /// Natural-language duration used in explanatory text.
    var durationDescription: String {
        switch self {
        case .daily: return L10n.tr("one day")
        case .weekly: return L10n.tr("one week")
        case .monthly: return L10n.tr("one month")
        case .yearly: return L10n.tr("one year")
        case .never: return L10n.tr("forever")
        }
    }

    /// `false` only for `.never`, which disables automatic cleanup.
    var removesItems: Bool { self != .never }

    /// Date before which unpinned items are considered expired.
    ///
    /// Returns `nil` for `.never`.
    func cutoffDate(from now: Date = Date(), calendar: Calendar = .current) -> Date? {
        switch self {
        case .daily:
            return calendar.date(byAdding: .day, value: -1, to: now)
        case .weekly:
            return calendar.date(byAdding: .day, value: -7, to: now)
        case .monthly:
            return calendar.date(byAdding: .month, value: -1, to: now)
        case .yearly:
            return calendar.date(byAdding: .year, value: -1, to: now)
        case .never:
            return nil
        }
    }
}

// MARK: - Retention result and notification

/// Result of one retention cleanup pass.
struct RetentionCleanupResult {
    let interval: RetentionInterval
    let cutoff: Date?
    let removedItemIDs: [UUID]
    let ranAt: Date

    var removedCount: Int { removedItemIDs.count }
}

extension Notification.Name {
    /// Posted on the main thread after a retention cleanup pass that had a cutoff.
    static let retentionDidCleanUp = Notification.Name("Cippenheimer.retentionDidCleanUp")
}

// MARK: - RetentionManager

/// Applies the user-selected retention policy to unpinned clipboard items.
///
/// Pinned items and pinboards are never touched. Cleanup runs once when `start()`
/// is called and then once per hour on the main run loop. The selected interval is
/// persisted immediately under `Cippenheimer.retentionInterval` and defaults to
/// `.never` so existing history is never deleted without the user opting in.
final class RetentionManager: NSObject {
    static let defaultsKey = "Cippenheimer.retentionInterval"
    static let cleanupInterval: TimeInterval = 60 * 60
    static let cleanupTolerance: TimeInterval = 5 * 60
    static let notificationResultKey = "result"

    let store: ClipboardStore
    private let calendar: Calendar

    /// Called after each cleanup pass with a cutoff (including passes that removed
    /// nothing). Not called when the interval is `.never`.
    var onCleanup: ((RetentionCleanupResult) -> Void)?

    /// Most recent cleanup result, useful for settings UI.
    private(set) var lastResult: RetentionCleanupResult?

    private var timer: Timer?
    private weak var intervalPopup: NSPopUpButton?
    private weak var statusLabel: NSTextField?
    private weak var cleanUpButton: NSButton?

    /// Persisted retention selection. Missing or invalid values fall back to `.never`.
    var interval: RetentionInterval {
        get {
            guard let raw = UserDefaults.standard.string(forKey: Self.defaultsKey) else {
                return .never
            }
            return RetentionInterval(rawValue: raw) ?? .never
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.defaultsKey)
        }
    }

    init(store: ClipboardStore, calendar: Calendar = .current) {
        self.store = store
        self.calendar = calendar
        super.init()
    }

    deinit {
        timer?.invalidate()
        timer = nil
    }

    // MARK: Lifecycle

    /// Starts the hourly cleanup timer and runs one cleanup pass immediately.
    ///
    /// Safe to call from any thread; work is forwarded to the main thread.
    func start() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.start()
            }
            return
        }
        guard timer == nil else { return }

        let timer = Timer(timeInterval: Self.cleanupInterval, repeats: true) { [weak self] _ in
            _ = self?.applyNow()
        }
        timer.tolerance = Self.cleanupTolerance
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        applyNow()
    }

    /// Stops the cleanup timer.
    func stop() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.stop()
            }
            return
        }
        timer?.invalidate()
        timer = nil
    }

    // MARK: Cleanup

    /// Removes unpinned items older than the selected cutoff.
    ///
    /// Uses the public `ClipboardStore.deleteItem(id:)` API so the store persists the
    /// change and notifies its delegate exactly like a manual deletion. Items that are
    /// pinned or belong to a pinboard are skipped.
    ///
    /// This method must mutate the store on the main thread. Calls from other threads
    /// are forwarded asynchronously and return `0`.
    ///
    /// - Returns: The number of removed items.
    @discardableResult
    func applyNow(now: Date = Date()) -> Int {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                _ = self?.applyNow(now: now)
            }
            return 0
        }

        let interval = self.interval
        guard let cutoff = interval.cutoffDate(from: now, calendar: calendar) else {
            lastResult = RetentionCleanupResult(
                interval: interval,
                cutoff: nil,
                removedItemIDs: [],
                ranAt: now
            )
            refreshStatusLabel()
            return 0
        }

        let expiredIDs = store.items.compactMap { item -> UUID? in
            guard !item.isPinned,
                  item.pinboardIDs.isEmpty,
                  item.createdAt < cutoff else {
                return nil
            }
            return item.id
        }

        store.deleteItems(ids: Set(expiredIDs))

        let result = RetentionCleanupResult(
            interval: interval,
            cutoff: cutoff,
            removedItemIDs: expiredIDs,
            ranAt: now
        )
        lastResult = result
        refreshStatusLabel()
        onCleanup?(result)
        NotificationCenter.default.post(
            name: .retentionDidCleanUp,
            object: self,
            userInfo: [Self.notificationResultKey: result]
        )
        return expiredIDs.count
    }

    // MARK: Settings UI

    /// Builds a self-contained retention section for the existing Settings window.
    ///
    /// The returned view uses Auto Layout and has no fixed preferred width, so the
    /// settings window can shrink freely. Embedders usually pin its width to the
    /// surrounding stack; the wrapping labels follow that width automatically.
    func makeSettingsView() -> NSView {
        let container = NSView()
        container.setAccessibilityIdentifier("Cippenheimer.retentionSettings")

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)

        let title = NSTextField(labelWithString: L10n.tr("History Retention"))
        title.font = .systemFont(ofSize: 11, weight: .bold)
        title.textColor = .secondaryLabelColor
        stack.addArrangedSubview(title)

        let label = NSTextField(labelWithString: L10n.tr("Keep items for"))
        label.font = .systemFont(ofSize: 12)

        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.translatesAutoresizingMaskIntoConstraints = false
        for interval in RetentionInterval.allCases {
            popup.addItem(withTitle: interval.displayName)
            popup.lastItem?.representedObject = interval.rawValue
        }
        if let index = popup.itemArray.firstIndex(where: {
            ($0.representedObject as? String) == interval.rawValue
        }) {
            popup.selectItem(at: index)
        }
        popup.target = self
        popup.action = #selector(retentionIntervalChanged(_:))
        popup.setAccessibilityLabel(L10n.tr("Clipboard history retention period"))
        popup.setAccessibilityHelp(
            L10n.tr("Choose how long unpinned clipboard items are kept before automatic cleanup.")
        )
        popup.widthAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true

        let row = NSStackView(views: [label, popup])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        stack.addArrangedSubview(row)

        let note = NSTextField(wrappingLabelWithString: L10n.tr(
            "Unpinned items older than the selected period are removed automatically once an hour. Pinned items and pinboards are never removed."
        ))
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.maximumNumberOfLines = 4
        stack.addArrangedSubview(note)
        note.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let button = NSButton(
            title: L10n.tr("Clean Up Now"),
            target: self,
            action: #selector(cleanUpNow(_:))
        )
        button.bezelStyle = .rounded
        button.setAccessibilityLabel(L10n.tr("Clean up clipboard history now"))
        button.setAccessibilityHelp(
            L10n.tr("Removes unpinned items older than the selected retention period.")
        )
        stack.addArrangedSubview(button)

        let status = NSTextField(wrappingLabelWithString: statusText())
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.maximumNumberOfLines = 3
        stack.addArrangedSubview(status)
        status.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        intervalPopup = popup
        cleanUpButton = button
        statusLabel = status
        button.isEnabled = interval.removesItems

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        return container
    }

    private func statusText() -> String {
        let interval = self.interval
        if interval == .never {
            return L10n.tr("Automatic cleanup is off. Pinned items and pinboards are never removed.")
        }
        if let lastResult, lastResult.interval == interval {
            let key = lastResult.removedCount == 1
                ? "Last cleanup removed %d item. Pinned items and pinboards are never removed."
                : "Last cleanup removed %d items. Pinned items and pinboards are never removed."
            return L10n.format(key, lastResult.removedCount)
        }
        return L10n.format(
            "Unpinned items older than %@ are removed automatically. Pinned items and pinboards are never removed.",
            interval.durationDescription
        )
    }

    private func refreshStatusLabel() {
        let interval = self.interval
        statusLabel?.stringValue = statusText()
        cleanUpButton?.isEnabled = interval.removesItems
        if let intervalPopup,
           let index = intervalPopup.itemArray.firstIndex(where: {
               ($0.representedObject as? String) == interval.rawValue
           }) {
            intervalPopup.selectItem(at: index)
        }
    }

    // MARK: Actions

    @objc private func retentionIntervalChanged(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String,
              let selected = RetentionInterval(rawValue: raw) else {
            return
        }
        interval = selected
        refreshStatusLabel()
    }

    @objc private func cleanUpNow(_ sender: NSButton) {
        _ = applyNow()
        refreshStatusLabel()
    }
}
