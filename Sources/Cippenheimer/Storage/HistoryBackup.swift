import CommonCrypto
import CryptoKit
import Foundation

/// Lossless snapshot of everything Cippenheimer stores.
///
/// Unlike the readable exports, a backup keeps binary payloads (images, RTF,
/// favicons), pinboards, tags with their assignments and saved smart filters,
/// so it can be restored on any Mac without data loss.
struct HistoryBackupPayload: Codable {
    static let currentVersion = 1

    var formatVersion: Int
    var app: String
    var createdAt: Date
    var items: [ClipboardItem]
    var pinboards: [Pinboard]
    var tags: [Tag]
    /// Item UUID string mapped to tag UUID strings.
    var tagAssignments: [String: [String]]
    var smartFilters: [SmartFilter]

    init(
        formatVersion: Int = HistoryBackupPayload.currentVersion,
        app: String = "Cippenheimer",
        createdAt: Date = Date(),
        items: [ClipboardItem],
        pinboards: [Pinboard],
        tags: [Tag] = [],
        tagAssignments: [String: [String]] = [:],
        smartFilters: [SmartFilter] = []
    ) {
        self.formatVersion = formatVersion
        self.app = app
        self.createdAt = createdAt
        self.items = items
        self.pinboards = pinboards
        self.tags = tags
        self.tagAssignments = tagAssignments
        self.smartFilters = smartFilters
    }
}

/// Failure modes of the backup file format.
enum HistoryBackupError: LocalizedError, Equatable {
    case notABackup
    case unsupportedVersion(Int)
    case passwordRequired
    case wrongPassword
    case keyDerivationFailed

    var errorDescription: String? {
        switch self {
        case .notABackup:
            return "This file is not a Cippenheimer backup."
        case .unsupportedVersion(let version):
            return "This backup uses format version \(version), which this app cannot read. Update Cippenheimer and try again."
        case .passwordRequired:
            return "This backup is encrypted. Enter its password to restore it."
        case .wrongPassword:
            return "Wrong password or damaged backup file."
        case .keyDerivationFailed:
            return "The encryption key could not be derived from the password."
        }
    }
}

/// Reads and writes `.cipbackup` files.
///
/// File layout:
///
///     plain:     "CIPBKP1\n" | JSON payload
///     encrypted: "CIPBKP1E"  | salt (16 bytes) | AES-GCM combined box
///
/// Encryption follows the same AES-256-GCM approach as the at-rest store, but
/// the key is derived from a user password with PBKDF2-HMAC-SHA256 (600,000
/// rounds for new backups; legacy 210,000-round files remain readable) so the
/// file is portable across Macs without access to this machine's Keychain.
enum HistoryBackupCodec {
    static let plainMagic = Data("CIPBKP1\n".utf8)
    /// Legacy encrypted format: magic + salt + GCM box (KDF rounds probed).
    static let encryptedMagic = Data("CIPBKP1E".utf8)
    /// Current encrypted format: magic + rounds (4-byte BE) + salt + GCM box.
    static let parameterizedMagic = Data("CIPBKP2E".utf8)
    static let saltLength = 16
    static let keyLength = 32
    /// OWASP Password Storage guidance for PBKDF2-HMAC-SHA256 is 600,000
    /// iterations. New backups embed the round count in the header
    /// (`parameterizedMagic`); legacy `encryptedMagic` files are still readable.
    static let pbkdf2Rounds: UInt32 = 600_000
    static let legacyPBKDF2Rounds: UInt32 = 210_000

    /// Serializes the payload. A non-empty password encrypts the JSON body.
    ///
    /// Dates are stored as the shortest round-trippable decimal string of
    /// `timeIntervalSinceReferenceDate` — Date's native storage. Converting
    /// through the 1970 epoch adds a constant offset whose floating-point
    /// rounding is not reversible for every value, so the reference date is
    /// used to keep the backup truly lossless.
    static func encode(
        _ payload: HistoryBackupPayload,
        password: String?,
        rounds: UInt32 = pbkdf2Rounds
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(String(date.timeIntervalSinceReferenceDate))
        }
        encoder.outputFormatting = password == nil || password?.isEmpty == true
            ? [.prettyPrinted, .sortedKeys]
            : [.sortedKeys]
        let json = try encoder.encode(payload)

        guard let password, !password.isEmpty else {
            return plainMagic + json
        }
        let salt = Data((0..<saltLength).map { _ in UInt8.random(in: UInt8.min...UInt8.max) })
        let key = try deriveKey(password: password, salt: salt, rounds: rounds)
        let sealed = try AES.GCM.seal(json, using: key)
        guard let combined = sealed.combined else {
            throw HistoryBackupError.keyDerivationFailed
        }
        var roundsBE = rounds.bigEndian
        let roundsData = withUnsafeBytes(of: &roundsBE) { Data($0) }
        return parameterizedMagic + roundsData + salt + combined
    }

    /// Whether the file carries an encrypted body.
    static func isEncrypted(_ data: Data) -> Bool {
        data.starts(with: encryptedMagic) || data.starts(with: parameterizedMagic)
    }

    /// Parses a backup file, decrypting it when a password is supplied.
    static func decode(_ data: Data, password: String?) throws -> HistoryBackupPayload {
        if data.starts(with: parameterizedMagic) {
            guard let password, !password.isEmpty else {
                throw HistoryBackupError.passwordRequired
            }
            let body = data.dropFirst(parameterizedMagic.count)
            guard body.count > 4 + saltLength else { throw HistoryBackupError.notABackup }
            let rounds = body.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            // Sanity-bound the advertised work factor before deriving a key.
            guard rounds > 0, rounds <= 10_000_000 else { throw HistoryBackupError.notABackup }
            let rest = body.dropFirst(4)
            let salt = Data(rest.prefix(saltLength))
            let combined = Data(rest.dropFirst(saltLength))
            let key = try deriveKey(password: password, salt: salt, rounds: rounds)
            let json: Data
            do {
                json = try AES.GCM.open(AES.GCM.SealedBox(combined: combined), using: key)
            } catch {
                throw HistoryBackupError.wrongPassword
            }
            return try decodePayload(json)
        }

        if data.starts(with: encryptedMagic) {
            guard let password, !password.isEmpty else {
                throw HistoryBackupError.passwordRequired
            }
            let body = data.dropFirst(encryptedMagic.count)
            guard body.count > saltLength else { throw HistoryBackupError.notABackup }
            let salt = Data(body.prefix(saltLength))
            let combined = Data(body.dropFirst(saltLength))
            let key = try deriveKey(password: password, salt: salt, rounds: pbkdf2Rounds)
            let json: Data
            do {
                json = try AES.GCM.open(AES.GCM.SealedBox(combined: combined), using: key)
            } catch {
                // Older backups used fewer PBKDF2 iterations. Try that key before
                // failing closed; GCM rejects both wrong passwords and tampering.
                let legacyKey = try deriveKey(password: password, salt: salt, rounds: legacyPBKDF2Rounds)
                do {
                    json = try AES.GCM.open(AES.GCM.SealedBox(combined: combined), using: legacyKey)
                } catch {
                    throw HistoryBackupError.wrongPassword
                }
            }
            return try decodePayload(json)
        }

        guard data.starts(with: plainMagic) else {
            throw HistoryBackupError.notABackup
        }
        return try decodePayload(Data(data.dropFirst(plainMagic.count)))
    }

    private static func decodePayload(_ json: Data) throws -> HistoryBackupPayload {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            guard let seconds = Double(string) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid backup timestamp")
            }
            return Date(timeIntervalSinceReferenceDate: seconds)
        }
        let payload: HistoryBackupPayload
        do {
            payload = try decoder.decode(HistoryBackupPayload.self, from: json)
        } catch {
            throw HistoryBackupError.notABackup
        }
        guard payload.formatVersion == HistoryBackupPayload.currentVersion else {
            throw HistoryBackupError.unsupportedVersion(payload.formatVersion)
        }
        return payload
    }

    private static func deriveKey(password: String, salt: Data, rounds: UInt32) throws -> SymmetricKey {
        var derived = Data(count: keyLength)
        let passwordBytes = Array(password.utf8)
        let status = derived.withUnsafeMutableBytes { derivedBuffer in
            salt.withUnsafeBytes { saltBuffer in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    password,
                    passwordBytes.count,
                    saltBuffer.bindMemory(to: UInt8.self).baseAddress,
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    rounds,
                    derivedBuffer.bindMemory(to: UInt8.self).baseAddress,
                    keyLength
                )
            }
        }
        guard status == kCCSuccess else {
            throw HistoryBackupError.keyDerivationFailed
        }
        return SymmetricKey(data: derived)
    }
}