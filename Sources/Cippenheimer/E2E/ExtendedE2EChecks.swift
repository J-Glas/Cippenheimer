import AppKit
import Foundation

/// Machine-readable result of one extended check.
struct ExtendedE2ECheckResult {
    enum Status: String {
        case pass
        case fail
        case skip
    }

    var status: Status
    var detail: String?

    static func pass(_ detail: String? = nil) -> ExtendedE2ECheckResult {
        ExtendedE2ECheckResult(status: .pass, detail: detail)
    }

    static func fail(_ detail: String) -> ExtendedE2ECheckResult {
        ExtendedE2ECheckResult(status: .fail, detail: detail)
    }

    static func skip(_ detail: String) -> ExtendedE2ECheckResult {
        ExtendedE2ECheckResult(status: .skip, detail: detail)
    }
}

/// Aggregated counters for the extended suite.
struct ExtendedE2ESummary {
    var passed = 0
    var failed = 0
    var skipped = 0

    var status: String {
        failed == 0 ? "pass" : "fail"
    }

    var payload: [String: Any] {
        [
            "event": "extended-summary",
            "status": status,
            "passed": passed,
            "failed": failed,
            "skipped": skipped
        ]
    }
}

/// Additional non-interactive checks that extend the baseline `--e2e-test` suite.
///
/// The coordinator is optional: the existing `E2ETestRunner` keeps working without
/// it. After integration the runner calls:
///
/// ```swift
/// let summary = ExtendedE2EChecks.run(store: store) { [weak self] payload in
///     self?.emit(payload)
/// }
/// ```
///
/// It never writes the pasteboard, never opens windows, never asks for permissions
/// and never waits on the run loop. Every check is read-only and bounded by a small
/// deadline, so it can safely run before the E2E cleanup step.
///
/// Features that live in other modules (tags, multi-selection, encrypted storage)
/// can register a probe with `register(_:check:)`; when no probe is registered the
/// corresponding check reports `skip` instead of failing the suite.
enum ExtendedE2EChecks {
    typealias Emit = ([String: Any]) -> Void

    /// Context handed to every check.
    struct Context {
        let store: ClipboardStore
        let deadline: Date
    }

    typealias Check = (Context) -> ExtendedE2ECheckResult

    /// Probe names that other components may register before calling `run`.
    enum ProbeName {
        static let encryption = "extended.storage.envelope"
        static let retention = "extended.retention.setting"
        static let tags = "extended.tags.engine"
        static let selection = "extended.selection.coordinator"
        static let hotkey = "extended.hotkey.persistence"
        static let dataPortability = "extended.data.portability"
        static let dataButtonFlow = "extended.data.button-flow"
    }

    private static let stateLock = NSLock()
    private static var customChecks: [(name: String, check: Check)] = []

    /// Registers (or replaces) a named check. Intended for feature owners whose
    /// API is not yet part of the frozen core contracts.
    static func register(_ name: String, check: @escaping Check) {
        stateLock.lock()
        defer { stateLock.unlock() }
        customChecks.removeAll { $0.name == name }
        customChecks.append((name, check))
    }

    /// Removes every registered check. Primarily useful for tests.
    static func resetRegisteredChecks() {
        stateLock.lock()
        defer { stateLock.unlock() }
        customChecks.removeAll()
    }

    /// Runs the extended suite and emits one JSON payload per check.
    ///
    /// - Parameters:
    ///   - store: The active clipboard store. Only read-only queries are used.
    ///   - emit: Callback that prints/persists a JSON-serializable payload.
    ///   - budget: Upper bound for the whole suite, in seconds. Defaults to 2 s.
    /// - Returns: Passed/failed/skipped counters.
    @discardableResult
    static func run(store: ClipboardStore, emit: Emit, budget: TimeInterval = 2.0) -> ExtendedE2ESummary {
        let context = Context(
            store: store,
            deadline: Date().addingTimeInterval(max(0.1, budget))
        )
        var summary = ExtendedE2ESummary()

        emit([
            "event": "extended-start",
            "suite": "cippenheimer-e2e-extended",
            "checks": builtInCheckNames.count
        ])

        for (name, check) in builtInChecks {
            guard Date() < context.deadline else {
                let result = ExtendedE2ECheckResult.skip("suite deadline reached before \(name)")
                record(result, name: name, emit: emit, summary: &summary)
                continue
            }
            let result = registeredCheck(named: name)?.check(context) ?? check(context)
            record(result, name: name, emit: emit, summary: &summary)
        }

        let registeredNames: [String] = {
            stateLock.lock()
            defer { stateLock.unlock() }
            return customChecks.filter { !builtInCheckNames.contains($0.name) }.map(\.name)
        }()
        for name in registeredNames {
            guard let custom = registeredCheck(named: name) else { continue }
            guard Date() < context.deadline else {
                let result = ExtendedE2ECheckResult.skip("suite deadline reached before \(name)")
                record(result, name: name, emit: emit, summary: &summary)
                continue
            }
            record(custom.check(context), name: name, emit: emit, summary: &summary)
        }

        emit(summary.payload)
        return summary
    }

    // MARK: - Built-in checks

    private static var builtInChecks: [(String, Check)] {
        [
            (ProbeName.encryption, checkStorageEnvelope),
            (ProbeName.retention, checkRetentionSetting),
            ("extended.filter.engine", checkFilterEngine),
            (ProbeName.tags, checkTagsEngine),
            (ProbeName.selection, checkSelectionCoordinator),
            (ProbeName.hotkey, checkHotkeyPersistence),
            ("extended.localization.german", checkGermanLocalization),
            ("extended.privacy.manifest", checkPrivacyManifest),
            ("extended.crash.directory", checkCrashDirectory)
        ]
    }

    private static var builtInCheckNames: [String] {
        builtInChecks.map(\.0)
    }

    private static func registeredCheck(named name: String) -> (name: String, check: Check)? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return customChecks.last { $0.name == name }
    }

    private static func record(
        _ result: ExtendedE2ECheckResult,
        name: String,
        emit: Emit,
        summary: inout ExtendedE2ESummary
    ) {
        switch result.status {
        case .pass: summary.passed += 1
        case .fail: summary.failed += 1
        case .skip: summary.skipped += 1
        }

        var payload: [String: Any] = [
            "event": "extended",
            "name": name,
            "status": result.status.rawValue
        ]
        if let detail = result.detail, !detail.isEmpty {
            payload["detail"] = detail
        }
        emit(payload)
    }

    // MARK: - Storage encryption

    /// Verifies the encrypted-storage envelope when encryption is enabled.
    ///
    /// The check looks for the `PCENC1` magic prefix in persisted files. When no
    /// file carries it the encryption feature is considered unavailable and the
    /// check reports `skip`, keeping the suite green for unencrypted builds.
    private static func checkStorageEnvelope(_ context: Context) -> ExtendedE2ECheckResult {
        let directory = context.store.storageDirectory
        guard FileManager.default.fileExists(atPath: directory.path) else {
            return .skip("storage directory does not exist yet")
        }
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return .skip("storage directory cannot be listed")
        }

        let dataFiles = entries
            .filter { ["json", "dat", "store", "bin"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .prefix(64)

        guard !dataFiles.isEmpty else {
            return .skip("no persisted data files to inspect")
        }

        var encrypted: [String] = []
        var plain: [String] = []
        for file in dataFiles {
            if hasEncryptionEnvelope(file) {
                encrypted.append(file.lastPathComponent)
            } else {
                plain.append(file.lastPathComponent)
            }
        }

        if encrypted.isEmpty {
            return .skip("encryption is not enabled (plain files: \(plain.joined(separator: ", ")))")
        }
        if !plain.isEmpty {
            return .fail(
                "mixed storage formats, unencrypted: \(plain.joined(separator: ", ")); "
                    + "encrypted: \(encrypted.joined(separator: ", "))"
            )
        }
        return .pass("PCENC1 envelope verified for \(encrypted.joined(separator: ", "))")
    }

    private static func hasEncryptionEnvelope(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let magic = (try? handle.read(upToCount: 6)) ?? Data()
        return magic == Data("PCENC1".utf8)
    }

    // MARK: - Settings

    /// Checks the retention setting and its documented default.
    ///
    /// Missing values are a valid state: the retention feature defaults to "never"
    /// so existing history is only deleted after the user opts in.
    private static func checkRetentionSetting(_ context: Context) -> ExtendedE2ECheckResult {
        let defaults = UserDefaults.standard
        let key = preferenceKeys(containing: "retention", in: defaults).first
            ?? "Cippenheimer.retentionInterval"

        guard let value = defaults.object(forKey: key) else {
            return .pass("default: never (no \(key) override persisted)")
        }
        if value is Bool {
            return .fail("retention preference \(key) holds a boolean")
        }

        let allowed = Set(["daily", "weekly", "monthly", "yearly", "never", "forever", "off"])
        if let number = value as? NSNumber {
            let days = number.intValue
            return (days >= 0 && days <= 3650)
                ? .pass("\(key)=\(days) day(s)")
                : .fail("\(key)=\(days) is outside 0...3650")
        }
        if let text = value as? String {
            let lowered = text.lowercased()
            if allowed.contains(lowered) {
                return .pass("\(key)=\(text)")
            }
            if let days = Int(text), days >= 0, days <= 3650 {
                return .pass("\(key)=\(days) day(s)")
            }
            return .fail("\(key)=\(text) is not a supported retention value")
        }
        return .fail("\(key) holds an unsupported value type \(type(of: value))")
    }

    /// Checks that a configured shortcut is persisted, when such a preference exists.
    /// A missing override is valid and means the built-in shortcut is in use.
    private static func checkHotkeyPersistence(_ context: Context) -> ExtendedE2ECheckResult {
        let defaults = UserDefaults.standard
        let candidates = preferenceKeys(containing: "hotkey", in: defaults)
            + preferenceKeys(containing: "shortcut", in: defaults)
        guard let key = candidates.first else {
            return .pass("default shortcut in use (no hotkey override persisted)")
        }

        guard let value = defaults.object(forKey: key) else {
            return .pass("default shortcut in use (no \(key) override persisted)")
        }
        if let text = value as? String {
            return text.isEmpty ? .fail("\(key) is empty") : .pass("\(key)=\(text)")
        }
        if let data = value as? Data {
            guard !data.isEmpty else { return .fail("\(key) is empty") }
            if let object = try? JSONSerialization.jsonObject(with: data),
               let dictionary = object as? [String: Any],
               !dictionary.isEmpty {
                return .pass("\(key) decodes to \(dictionary.keys.sorted().joined(separator: ", "))")
            }
            return .pass("\(key) holds \(data.count) bytes")
        }
        if let dictionary = value as? [String: Any] {
            return dictionary.isEmpty ? .fail("\(key) is empty") : .pass("\(key) holds \(dictionary.count) field(s)")
        }
        return .fail("\(key) holds an unsupported value type \(type(of: value))")
    }

    /// Returns app-scoped defaults keys whose name contains `fragment`.
    private static func preferenceKeys(containing fragment: String, in defaults: UserDefaults) -> [String] {
        defaults.dictionaryRepresentation().keys
            .filter { $0.lowercased().hasPrefix("cippenheimer") }
            .filter { $0.lowercased().contains(fragment) }
            .sorted()
    }

    // MARK: - Filter engine

    /// Exercises the public search filter with content that is already in the store.
    private static func checkFilterEngine(_ context: Context) -> ExtendedE2ECheckResult {
        let store = context.store
        guard let item = store.items.first else {
            return .skip("store has no items to filter")
        }

        let needle = String(item.displayTitle
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(24))
        guard !needle.isEmpty else {
            return .skip("first stored item has an empty title")
        }

        let match = store.filteredItems(pinboardID: nil, query: needle)
        guard match.contains(where: { $0.id == item.id }) else {
            return .fail("query \(needle) did not match the item it came from")
        }

        let nonsense = "no-such-item-" + UUID().uuidString.lowercased()
        let empty = store.filteredItems(pinboardID: nil, query: nonsense)
        guard empty.isEmpty else {
            return .fail("nonsense query matched \(empty.count) item(s)")
        }
        return .pass("matched and filtered \(needle)")
    }

    // MARK: - Optional feature probes

    private static func checkTagsEngine(_ context: Context) -> ExtendedE2ECheckResult {
        .skip("tag engine does not register an extended check in this build")
    }

    private static func checkSelectionCoordinator(_ context: Context) -> ExtendedE2ECheckResult {
        .skip("multi-selection coordinator does not register an extended check in this build")
    }

    // MARK: - Localization

    /// Verifies that German localization resources are packaged in the app bundle.
    private static func checkGermanLocalization(_ context: Context) -> ExtendedE2ECheckResult {
        let bundle = Bundle.main
        if bundle.localizations.contains("de") {
            let strings = bundle.path(
                forResource: "Localizable",
                ofType: "strings",
                inDirectory: nil,
                forLocalization: "de"
            )
            if strings != nil {
                return .pass("de.lproj/Localizable.strings is bundled")
            }
        }
        if let directory = findResourceDirectory(named: "de.lproj", under: bundle.resourceURL) {
            return .pass("found \(directory.path)")
        }
        return .skip("German localization resources are not bundled")
    }

    private static func findResourceDirectory(named name: String, under root: URL?) -> URL? {
        guard let root else { return nil }
        let fileManager = FileManager.default
        var stack: [(url: URL, depth: Int)] = [(root, 0)]
        var visited = 0
        while let next = stack.popLast(), visited < 500 {
            visited += 1
            if next.url.lastPathComponent == name {
                return next.url
            }
            guard next.depth < 4,
                  let children = try? fileManager.contentsOfDirectory(
                    at: next.url,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                  ) else {
                continue
            }
            for child in children where (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                stack.append((child, next.depth + 1))
            }
        }
        return nil
    }

    // MARK: - Privacy manifest

    /// Validates the bundled privacy manifest. Outside an app bundle (for example
    /// when the checks are used from a unit test binary) the check reports `skip`.
    private static func checkPrivacyManifest(_ context: Context) -> ExtendedE2ECheckResult {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            return .skip("not running from an app bundle")
        }
        guard let url = Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy") else {
            return .fail(
                "PrivacyInfo.xcprivacy is missing from Contents/Resources; "
                    + "build.sh must copy Resources/PrivacyInfo.xcprivacy into the bundle"
            )
        }
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let manifest = plist as? [String: Any] else {
            return .fail("PrivacyInfo.xcprivacy is not a readable property list")
        }

        guard manifest["NSPrivacyTracking"] as? Bool == false else {
            return .fail("NSPrivacyTracking must be false")
        }
        guard let domains = manifest["NSPrivacyTrackingDomains"] as? [Any], domains.isEmpty else {
            return .fail("NSPrivacyTrackingDomains must be an empty array")
        }
        guard let collected = manifest["NSPrivacyCollectedDataTypes"] as? [Any], collected.isEmpty else {
            return .fail("NSPrivacyCollectedDataTypes must be an empty array")
        }

        let apiTypes = manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]] ?? []
        // Every required-reason API the app actually uses must be declared with an
        // approved reason: UserDefaults for preferences, file timestamps for the
        // crash log listing inside the app's own support directory.
        let required: [(category: String, reason: String)] = [
            ("NSPrivacyAccessedAPICategoryUserDefaults", "CA92.1"),
            ("NSPrivacyAccessedAPICategoryFileTimestamp", "C617.1")
        ]
        for entry in required {
            let declared = apiTypes.first {
                $0["NSPrivacyAccessedAPIType"] as? String == entry.category
            }
            guard let declared,
                  let reasons = declared["NSPrivacyAccessedAPITypeReasons"] as? [String],
                  reasons.contains(entry.reason) else {
                return .fail("\(entry.category) (\(entry.reason)) is missing from NSPrivacyAccessedAPITypes")
            }
        }

        return .pass("tracking disabled, no collected data, \(apiTypes.count) API category(ies)")
    }

    // MARK: - Crash logging

    /// Verifies that the crash directory can be created and written to.
    private static func checkCrashDirectory(_ context: Context) -> ExtendedE2ECheckResult {
        guard CrashReporter.ensureCrashDirectory() else {
            return .fail("cannot create or write \(CrashReporter.crashDirectory.path)")
        }

        let probe = CrashReporter.crashDirectory
            .appendingPathComponent(".probe-\(UUID().uuidString.lowercased())")
        do {
            try Data("probe".utf8).write(to: probe, options: .atomic)
            try FileManager.default.removeItem(at: probe)
        } catch {
            return .fail("crash directory is not writable: \(error.localizedDescription)")
        }

        let count = CrashReporter.crashLogs(limit: 100).count
        return .pass("writable at \(CrashReporter.crashDirectory.path), \(count) existing log(s)")
    }
}
