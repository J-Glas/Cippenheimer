import AppKit
import CryptoKit
import Foundation
import ImageIO

/// Receives change notifications from the clipboard store.
protocol ClipboardStoreDelegate: AnyObject {
    func clipboardStoreDidChange(_ store: ClipboardStore)
}

/// Polls the system pasteboard, deduplicates content and persists history and pinboards.
final class ClipboardStore {
    static let pollInterval: TimeInterval = 0.25

    /// Default number of unpinned history items kept when no preference exists.
    static let defaultHistoryLimit = 500
    /// Sentinel value for an unlimited history.
    static let unlimitedHistoryLimit = 0
    /// Highest finite value exposed by the settings slider.
    static let maximumFiniteHistoryLimit = 999
    private static let historyLimitDefaultsKey = "Cippenheimer.historyLimit"

    static var defaultDirectory: URL {
        AppPaths.applicationSupport
    }

    weak var delegate: ClipboardStoreDelegate?

    let storageDirectory: URL
    private(set) var items: [ClipboardItem] = []
    private(set) var pinboards: [Pinboard] = []
    private(set) var historyLimit: Int
    var isPaused = false {
        didSet {
            if oldValue != isPaused { lastChangeCount = pasteboard.changeCount }
        }
    }

    private let pasteboard: NSPasteboard
    private let writer: HistoryWriter
    private var loadFailed = false
    var persistenceIssue: String? {
        loadFailed ? "History could not be opened. Check storage access and reload." : writer.persistenceIssue
    }

    private static let exclusionsKey = "Cippenheimer.excludedBundleIDs"
    var excludedBundleIDs: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.exclusionsKey) ?? []) }
        set {
            let ids = newValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            UserDefaults.standard.set(Array(Set(ids.filter { !$0.isEmpty })).sorted(), forKey: Self.exclusionsKey)
        }
    }

    private static let ignoreSensitiveContentKey = "Cippenheimer.ignoreSensitiveContent"

    /// When enabled, clipboard entries copied from password managers are never
    /// captured, and any already persisted entries from those apps are purged.
    var ignoreSensitiveContent: Bool {
        get {
            let defaults = UserDefaults.standard
            guard defaults.object(forKey: Self.ignoreSensitiveContentKey) != nil else {
                return true
            }
            return defaults.bool(forKey: Self.ignoreSensitiveContentKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.ignoreSensitiveContentKey)
            if newValue {
                purgeSensitiveHistory()
            }
        }
    }

    private var timer: Timer?
    private var lastChangeCount: Int
    private var ownChangeCounts: Set<Int> = []
    private let maxOwnChangeCounts = 32

    init(storageDirectory: URL = ClipboardStore.defaultDirectory, pasteboard: NSPasteboard = .general) {
        self.storageDirectory = storageDirectory
        self.pasteboard = pasteboard
        self.writer = HistoryWriter(directory: storageDirectory)
        self.historyLimit = Self.loadHistoryLimit()
        self.lastChangeCount = pasteboard.changeCount
        reload()
    }

    deinit {
        stop()
    }

    // MARK: - History limit

    /// Number of unpinned items to keep. `0` means unlimited.
    ///
    /// Pinned items are always kept because they are an explicit user choice.
    func setHistoryLimit(_ limit: Int, persist: Bool = true) {
        guard !loadFailed else { return }
        let normalized = max(0, limit)
        historyLimit = normalized
        if persist {
            UserDefaults.standard.set(normalized, forKey: Self.historyLimitDefaultsKey)
        }
        trimHistory()
        persistMutation()
        notify()
    }

    private static func loadHistoryLimit() -> Int {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: historyLimitDefaultsKey) != nil else {
            return defaultHistoryLimit
        }
        return max(0, defaults.integer(forKey: historyLimitDefaultsKey))
    }

    // MARK: - Polling

    func start() {
        guard timer == nil else { return }
        lastChangeCount = pasteboard.changeCount
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            _ = self?.pollNow()
        }
        timer.tolerance = Self.pollInterval / 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        writer.flush()
    }

    @discardableResult
    func pollNow() -> ClipboardItem? {
        guard !isPaused else { return nil }

        let changeCount = pasteboard.changeCount
        guard changeCount != lastChangeCount else { return nil }
        lastChangeCount = changeCount

        // Ignore changes written by the app itself (for example during direct paste).
        if ownChangeCounts.remove(changeCount) != nil {
            return nil
        }
        return capturePasteboard()
    }

    @discardableResult
    func capturePasteboard() -> ClipboardItem? {
        lastChangeCount = pasteboard.changeCount

        // Never capture content explicitly marked as concealed, transient or sensitive.
        guard !isPaused, !loadFailed, !Self.isConcealed(pasteboard) else { return nil }

        let frontmost = SourceApplication.current()
        let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")
        let declaredID = pasteboard.string(forType: sourceType)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let exclusions = excludedBundleIDs
        let protectPasswordManagers = ignoreSensitiveContent
        let candidateIDs = [frontmost.bundleID, declaredID].compactMap { $0?.lowercased() }
        guard candidateIDs.allSatisfy({ !exclusions.contains($0) }) else { return nil }
        if protectPasswordManagers,
           Self.isPasswordManagerSource(bundleID: frontmost.bundleID, appName: frontmost.name)
            || Self.isPasswordManagerSource(bundleID: declaredID, appName: nil) {
            return nil
        }
        let source: SourceApplication
        if let declaredID, !declaredID.isEmpty, declaredID != frontmost.bundleID {
            let name = NSRunningApplication.runningApplications(withBundleIdentifier: declaredID).first?.localizedName
            source = SourceApplication.make(bundleID: declaredID, name: name ?? declaredID)
        } else {
            source = frontmost
        }
        guard let captured = Self.readContents(from: pasteboard, source: source),
              pasteboard.changeCount == lastChangeCount else {
            return nil
        }

        if let index = items.firstIndex(where: { $0.contentHash == captured.contentHash }) {
            var existing = items.remove(at: index)
            existing.createdAt = Date()
            existing.sourceBundleID = captured.sourceBundleID
            existing.sourceAppName = captured.sourceAppName
            existing.sourceColorHex = captured.sourceColorHex
            // Keep a resolved page title or favicon, but accept a title supplied by the
            // source application when the stored item only has the bare host.
            if let incomingTitle = captured.urlTitle,
               !incomingTitle.isEmpty,
               existing.urlTitle == nil || existing.urlTitle == existing.fallbackURLTitle {
                existing.urlTitle = incomingTitle
            }
            items.insert(existing, at: 0)
            persistMutation()
            notify()
            return existing
        }

        items.insert(captured, at: 0)
        trimHistory()
        persistMutation()
        notify()
        return captured
    }

    /// Registers a pasteboard change count that was produced by this app.
    func noteOwnWrite(changeCount: Int) {
        ownChangeCounts.insert(changeCount)
        lastChangeCount = changeCount
        if ownChangeCounts.count > maxOwnChangeCounts {
            let overflow = ownChangeCounts.count - maxOwnChangeCounts
            for value in ownChangeCounts.sorted().prefix(overflow) {
                ownChangeCounts.remove(value)
            }
        }
    }

    // MARK: - Pinboards

    @discardableResult
    func addPinboard(name: String, colorHex: String = "#6C7BFF") -> Pinboard {
        let pinboard = Pinboard(name: name, colorHex: HexColor.normalized(colorHex) ?? "#6C7BFF")
        guard !loadFailed else { return pinboard }
        pinboards.append(pinboard)
        persistMutation()
        notify()
        return pinboard
    }

    func renamePinboard(id: UUID, to name: String) {
        guard !loadFailed, let index = pinboards.firstIndex(where: { $0.id == id }) else { return }
        pinboards[index].name = name
        persistMutation()
        notify()
    }

    func setPinboardColor(id: UUID, colorHex: String) {
        guard !loadFailed, let index = pinboards.firstIndex(where: { $0.id == id }) else { return }
        pinboards[index].colorHex = HexColor.normalized(colorHex) ?? pinboards[index].colorHex
        persistMutation()
        notify()
    }

    func deletePinboard(id: UUID) {
        guard !loadFailed, pinboards.contains(where: { $0.id == id }) else { return }
        pinboards.removeAll { $0.id == id }
        for index in items.indices {
            items[index].pinboardIDs.remove(id)
            items[index].isPinned = !items[index].pinboardIDs.isEmpty
        }
        trimHistory()
        persistMutation()
        notify()
    }

    func setPinned(_ pinned: Bool, itemID: UUID, pinboardID: UUID) {
        setPinned(pinned, itemIDs: [itemID], pinboardID: pinboardID)
    }

    func setPinned(_ pinned: Bool, itemIDs: Set<UUID>, pinboardID: UUID) {
        guard !loadFailed, !itemIDs.isEmpty, pinboards.contains(where: { $0.id == pinboardID }) else { return }
        for index in items.indices where itemIDs.contains(items[index].id) {
            if pinned {
                items[index].pinboardIDs.insert(pinboardID)
            } else {
                items[index].pinboardIDs.remove(pinboardID)
            }
            items[index].isPinned = !items[index].pinboardIDs.isEmpty
        }
        trimHistory()
        persistMutation()
        notify()
    }

    func isPinned(itemID: UUID, pinboardID: UUID) -> Bool {
        item(withID: itemID)?.pinboardIDs.contains(pinboardID) ?? false
    }

    // MARK: - Queries

    func items(in pinboardID: UUID?) -> [ClipboardItem] {
        guard let pinboardID else { return items }
        return items.filter { $0.pinboardIDs.contains(pinboardID) }
    }

    func filteredItems(pinboardID: UUID?, query: String) -> [ClipboardItem] {
        let base = items(in: pinboardID)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }

        let needle = trimmed.lowercased()
        return base.filter { item in
            item.displayTitle.lowercased().contains(needle)
                || item.previewText.lowercased().contains(needle)
                || item.sourceAppName.lowercased().contains(needle)
                || item.kind.displayName.lowercased().contains(needle)
                || item.kind.rawValue.lowercased().contains(needle)
                || item.filePaths.joined(separator: " ").lowercased().contains(needle)
                || (item.urlString?.lowercased().contains(needle) ?? false)
                || (item.colorHex?.lowercased().contains(needle) ?? false)
        }
    }

    func item(withID id: UUID) -> ClipboardItem? {
        items.first { $0.id == id }
    }

    /// Replaces an item's text with edited plain text.
    ///
    /// The item is converted to plain text, hashed again, moved to the front and
    /// persisted. Duplicate content is merged so the history stays deduplicated.
    @discardableResult
    func updateItemText(id: UUID, text: String) -> ClipboardItem? {
        guard !loadFailed, let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        var updated = items[index]
        updated.kind = .text
        updated.text = text
        updated.rtfData = nil
        updated.html = nil
        updated.urlString = nil
        updated.urlTitle = nil
        updated.faviconData = nil
        updated.imagePNGData = nil
        updated.filePaths = []
        updated.colorHex = nil
        updated.byteSize = text.utf8.count
        updated.createdAt = Date()
        updated.contentHash = Self.hashValue(
            kind: .text,
            text: text,
            image: nil,
            files: [],
            url: nil,
            color: nil,
            html: nil
        )

        let duplicateIndices = items.indices
            .filter { $0 != index && items[$0].contentHash == updated.contentHash }
            .sorted(by: >)
        var mergedPinboards = updated.pinboardIDs
        for duplicateIndex in duplicateIndices {
            mergedPinboards.formUnion(items[duplicateIndex].pinboardIDs)
            items.remove(at: duplicateIndex)
        }
        updated.pinboardIDs = mergedPinboards
        updated.isPinned = !mergedPinboards.isEmpty

        if let currentIndex = items.firstIndex(where: { $0.id == id }) {
            items.remove(at: currentIndex)
        }
        items.insert(updated, at: 0)
        trimHistory()
        persistMutation()
        notify()
        return updated
    }

    func deleteItem(id: UUID) {
        deleteItems(ids: [id])
    }

    func deleteItems(ids: Set<UUID>) {
        guard !loadFailed, !ids.isEmpty else { return }
        let count = items.count
        items.removeAll { ids.contains($0.id) }
        guard items.count != count else { return }
        persistMutation()
        notify()
    }

    /// Merges restored backup data into the live history without ever deleting
    /// or overwriting existing entries (the CopyQ import model).
    ///
    /// Items are deduplicated by content hash; duplicates keep their local
    /// identity and gain any new pinboard memberships. Pinboards are matched by
    /// name (case-insensitive) or created. The returned maps let the caller
    /// re-attach tag assignments to the local identifiers.
    @discardableResult
    func mergeImportedItems(
        _ imported: [ClipboardItem],
        pinboards importedBoards: [Pinboard]
    ) -> ClipboardImportReport {
        var report = ClipboardImportReport()
        guard !loadFailed else { return report }

        for board in importedBoards {
            if let existing = pinboards.first(where: {
                $0.name.caseInsensitiveCompare(board.name) == .orderedSame
            }) {
                report.pinboardIDMap[board.id] = existing.id
            } else {
                let created = Pinboard(name: board.name, colorHex: board.colorHex)
                pinboards.append(created)
                report.pinboardIDMap[board.id] = created.id
                report.addedPinboards += 1
            }
        }

        var hashToLocalID: [String: UUID] = [:]
        for item in items {
            hashToLocalID[item.contentHash] = item.id
        }
        var knownIDs = Set(items.map(\.id))
        var newcomers: [ClipboardItem] = []

        for importedItem in imported {
            // A backup is untrusted input: honour the same password-manager
            // exclusion that capture applies, so restoring cannot smuggle secrets
            // past the "Ignore passwords and sensitive content" policy.
            if ignoreSensitiveContent,
               Self.isPasswordManagerSource(
                   bundleID: importedItem.sourceBundleID,
                   appName: importedItem.sourceAppName
               ) {
                report.skippedSensitive += 1
                continue
            }
            let mappedBoards = Set(importedItem.pinboardIDs.compactMap { report.pinboardIDMap[$0] })
            // Sanitize untrusted file paths first, then recompute the hash from the
            // payloads so the stored hash matches the stored content.
            var item = importedItem
            item.filePaths = Array(Self.sanitizedFilePaths(item.filePaths).prefix(Self.maximumFileCount))
            if Self.unsafeImagePayload(
                item.faviconData,
                byteLimit: Self.maximumFaviconBytes,
                pixelLimit: Self.maximumFaviconPixels
            ) {
                item.faviconData = nil
            }
            // Capture-era UTF-8 boundary truncation could be at most two bytes
            // over the nominal cap because U+FFFD replaced a partial sequence.
            // Preserve that narrow legacy shape; genuinely oversized payloads are
            // still skipped below. New captures use the corrected byte budget.
            // Bound every imported payload so a within-size-limit backup cannot
            // still carry oversized items or compressed image bombs. Distinct
            // sub-expressions keep the Swift 6.1 type-checker happy.
            let importRTFBytes = item.rtfData?.count ?? 0
            let importTextBytes = item.text?.utf8.count ?? 0
            let importHTMLBytes = item.html?.utf8.count ?? 0
            let textOversized = importTextBytes > Self.maximumTextBytes
                && !Self.isCaptureCompatibleOverflow(item.text, byteLimit: Self.maximumTextBytes)
            let htmlOversized = importHTMLBytes > Self.maximumHTMLBytes
                && !Self.isCaptureCompatibleOverflow(item.html, byteLimit: Self.maximumHTMLBytes)
            let oversized = importRTFBytes > Self.maximumRTFBytes
                || textOversized
                || htmlOversized
                || Self.unsafeImagePayload(
                    item.imagePNGData,
                    byteLimit: Self.maximumImageBytes,
                    pixelLimit: Self.maximumImagePixels
                )
            if oversized {
                report.skippedOversized += 1
                continue
            }
            // A far-future timestamp must not evict the user's local history.
            if item.createdAt > Date() { item.createdAt = Date() }
            // Distinct sub-expressions: a chained optional/?? sum exceeds the
            // Swift 6.1 type-checker budget on CI.
            let textBytes = item.text?.utf8.count ?? 0
            let rtfBytes = item.rtfData?.count ?? 0
            let htmlBytes = item.html?.utf8.count ?? 0
            let imageBytes = item.imagePNGData?.count ?? 0
            let faviconBytes = item.faviconData?.count ?? 0
            item.byteSize = textBytes + rtfBytes + htmlBytes + imageBytes + faviconBytes
            let contentHash = Self.recomputedContentHash(for: item)

            if let localID = hashToLocalID[contentHash] {
                report.itemIDMap[importedItem.id] = localID
                if let index = items.firstIndex(where: { $0.id == localID }) {
                    let union = items[index].pinboardIDs.union(mappedBoards)
                    if union != items[index].pinboardIDs {
                        items[index].pinboardIDs = union
                        items[index].isPinned = !union.isEmpty
                    }
                }
                report.skippedDuplicates += 1
                continue
            }

            item.contentHash = contentHash
            // A colliding identifier with different content must not break the
            // Identifiable contract; give the newcomer a fresh identity.
            if knownIDs.contains(item.id) {
                item = Self.copyWithNewID(item)
            }
            item.pinboardIDs = mappedBoards
            item.isPinned = !mappedBoards.isEmpty
            newcomers.append(item)
            knownIDs.insert(item.id)
            hashToLocalID[contentHash] = item.id
            report.itemIDMap[importedItem.id] = item.id
            report.addedItems += 1
        }

        if !newcomers.isEmpty || !report.pinboardIDMap.isEmpty {
            items.append(contentsOf: newcomers)
            // Stable newest-first order, matching `reload()`.
            items = items.enumerated()
                .sorted { lhs, rhs in
                    if lhs.element.createdAt != rhs.element.createdAt {
                        return lhs.element.createdAt > rhs.element.createdAt
                    }
                    return lhs.offset < rhs.offset
                }
                .map(\.element)
            trimHistory()
            persistMutation()
            notify()
        }
        return report
    }

    /// Keeps imported file paths absolute, control-character free and bounded.
    ///
    /// The app never reads file contents, but a crafted backup could otherwise
    /// hand arbitrary strings to the UI or a drag target.
    static func sanitizedFilePaths(_ paths: [String]) -> [String] {
        paths.filter { path in
            path.hasPrefix("/")
                && !path.contains("\0")
                && path.utf8.count <= 4096
        }
    }

    private static func copyWithNewID(_ item: ClipboardItem) -> ClipboardItem {
        ClipboardItem(
            id: UUID(),
            kind: item.kind,
            text: item.text,
            rtfData: item.rtfData,
            html: item.html,
            urlString: item.urlString,
            urlTitle: item.urlTitle,
            faviconData: item.faviconData,
            imagePNGData: item.imagePNGData,
            filePaths: item.filePaths,
            colorHex: item.colorHex,
            sourceBundleID: item.sourceBundleID,
            sourceAppName: item.sourceAppName,
            sourceColorHex: item.sourceColorHex,
            contentHash: item.contentHash,
            createdAt: item.createdAt,
            isPinned: item.isPinned,
            pinboardIDs: item.pinboardIDs,
            byteSize: item.byteSize
        )
    }

    func clearHistory(keepPinned: Bool) {
        guard !loadFailed else { return }
        if keepPinned {
            items.removeAll { !$0.isPinned }
        } else {
            items.removeAll()
        }
        persistMutation()
        notify()
    }

    // MARK: - Persistence

    func save() {
        guard !loadFailed else { return }
        writer.submit(.init(items: items, boards: pinboards), wait: true)
    }

    private func persistMutation() {
        guard !loadFailed else { return }
        writer.submit(.init(items: items, boards: pinboards), wait: timer == nil)
    }

    func reload() {
        let needsMigration: Bool
        do {
            let (snapshot, migrate) = try writer.load()
            items = snapshot.items
            pinboards = snapshot.boards
            needsMigration = migrate
            loadFailed = false
        } catch {
            loadFailed = true
            NSLog("Cippenheimer: history is unavailable. Existing files are protected.")
            notify()
            return
        }
        normalizePinboardState()
        // Preserve the persisted order for items with identical timestamps.
        items = items.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.createdAt != rhs.element.createdAt {
                    return lhs.element.createdAt > rhs.element.createdAt
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
        trimHistory()

        // Scrub legacy entries that were captured from password managers before
        // the privacy filter was enabled. The cleaned history is written back
        // immediately so the secret does not linger on disk.
        let countBeforePurge = items.count
        if ignoreSensitiveContent {
            items.removeAll {
                Self.isPasswordManagerSource(bundleID: $0.sourceBundleID, appName: $0.sourceAppName)
            }
        }
        if needsMigration || countBeforePurge != items.count { save() }

        notify()
    }

    /// Removes all persisted items that originated from a known password manager.
    /// Returns the number of removed entries.
    @discardableResult
    func purgeSensitiveHistory() -> Int {
        guard !loadFailed else { return 0 }
        let countBeforePurge = items.count
        items.removeAll {
            Self.isPasswordManagerSource(
                bundleID: $0.sourceBundleID,
                appName: $0.sourceAppName
            )
        }
        let removed = countBeforePurge - items.count
        if removed > 0 {
            persistMutation()
            notify()
        }
        return removed
    }

    // MARK: - Helpers

    /// Keeps at most `historyLimit` unpinned entries while never trimming pinned ones.
    /// A limit of zero means unlimited history.
    private func trimHistory() {
        guard historyLimit > 0 else { return }
        var unpinnedCount = 0
        var kept: [ClipboardItem] = []
        kept.reserveCapacity(min(items.count, historyLimit))

        for item in items {
            if item.isPinned {
                kept.append(item)
                continue
            }
            unpinnedCount += 1
            if unpinnedCount <= historyLimit {
                kept.append(item)
            }
        }
        items = kept
    }

    private func normalizePinboardState() {
        let validPinboardIDs = Set(pinboards.map(\.id))
        for index in items.indices {
            let memberships = items[index].pinboardIDs.intersection(validPinboardIDs)
            items[index].pinboardIDs = memberships
            items[index].isPinned = !memberships.isEmpty
        }
    }

    private func notify() {
        if Thread.isMainThread {
            delegate?.clipboardStoreDidChange(self)
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.delegate?.clipboardStoreDidChange(self)
            }
        }
    }

    // MARK: - Pasteboard reading

    /// Pasteboard type fragments used by password managers and privacy-aware apps
    /// to mark content that must not be persisted in clipboard history.
    private static let sensitiveTypeFragments = [
        "concealed", "transient", "sensitive", "password", "secret",
        "autogenerated", "auto-generated"
    ]

    /// Bundle identifiers and application names of common password managers.
    private static let passwordManagerMarkers = [
        "1password", "onepassword", "bitwarden", "lastpass", "dashlane",
        "keepass", "keychain", "enpass", "keeper", "protonpass", "proton pass",
        "nordpass", "roboform", "strongbox", "password manager", "passwords"
    ]

    /// Capture limits (CWE-400): any local app can write the pasteboard, so
    /// representations are bounded before parsing or decoding. This protects the
    /// main thread and the encrypted store from oversized or hostile payloads.
    private static let maximumTextBytes = 2 * 1024 * 1024
    private static let maximumRTFBytes = 2 * 1024 * 1024
    private static let maximumHTMLBytes = 2 * 1024 * 1024
    private static let maximumImageBytes = 32 * 1024 * 1024
    private static let maximumImagePixels = 40_000_000
    private static let maximumFaviconBytes = 1024 * 1024
    private static let maximumFaviconPixels = 4_000_000
    private static let maximumFileCount = 500

    private static func isConcealed(_ pasteboard: NSPasteboard) -> Bool {
        let types = (pasteboard.types ?? []) + (pasteboard.pasteboardItems ?? []).flatMap { $0.types }
        return types.contains { type in
            let name = type.rawValue.lowercased()
            return sensitiveTypeFragments.contains { name.contains($0) }
        }
    }

    /// Returns true when the source application is a known password manager.
    static func isPasswordManagerSource(bundleID: String?, appName: String?) -> Bool {
        let bundle = (bundleID ?? "").lowercased()
        let name = (appName ?? "").lowercased()
        return passwordManagerMarkers.contains { marker in
            bundle.contains(marker) || name.contains(marker)
        }
    }

    private static func readContents(
        from pasteboard: NSPasteboard,
        source: SourceApplication
    ) -> ClipboardItem? {
        let types = Set(pasteboard.types ?? [])

        let rtfData = nonEmptyData(
            types.contains(.rtf) ? pasteboard.data(forType: .rtf) : nil
        ).flatMap { $0.count <= maximumRTFBytes ? $0 : nil }
        let plainText = normalizedText(
            limitedText(pasteboard.string(forType: .string), byteLimit: maximumTextBytes)
        ) ?? rtfData.flatMap(plainText(fromRTF:))
        let htmlData = types.contains(.html) ? pasteboard.data(forType: .html) : nil
        let htmlString = pasteboard.string(forType: .html) ?? htmlData.flatMap { data in
            data.count <= maximumHTMLBytes ? String(data: data, encoding: .utf8) : nil
        }
        let html = normalizedText(limitedText(htmlString, byteLimit: maximumHTMLBytes))

        var filePaths = Array(readFilePaths(from: pasteboard, types: types).prefix(maximumFileCount))
        var webURL = readWebURL(from: pasteboard, types: types)

        // Some sources publish a file URL through `.URL` instead of `.fileURL`.
        if filePaths.isEmpty,
           let urlString = pasteboard.string(forType: .URL),
           let fileURL = URL(string: urlString),
           fileURL.isFileURL {
            filePaths = [fileURL.path]
        }

        // Plain text that is a complete http(s) URL is treated as a link.
        if webURL == nil, let plainText {
            webURL = detectURL(in: plainText)
        }

        let imagePNG = readImagePNG(from: pasteboard, types: types)
        let colorHex = detectColor(in: plainText)
        let urlTitle = resolvedURLTitle(for: webURL, pasteboard: pasteboard)

        // Priority: file > image > URL > color > rich text > HTML > text.
        if !filePaths.isEmpty {
            return makeItem(
                kind: .file,
                text: plainText,
                rtf: rtfData,
                html: html,
                image: nil,
                filePaths: filePaths,
                url: nil,
                urlTitle: nil,
                color: nil,
                source: source
            )
        }
        if let imagePNG {
            return makeItem(
                kind: .image,
                text: plainText,
                rtf: rtfData,
                html: html,
                image: imagePNG,
                filePaths: [],
                url: nil,
                urlTitle: nil,
                color: nil,
                source: source
            )
        }
        if let webURL {
            return makeItem(
                kind: .url,
                text: plainText,
                rtf: rtfData,
                html: html,
                image: nil,
                filePaths: [],
                url: webURL,
                urlTitle: urlTitle,
                color: nil,
                source: source
            )
        }
        if let colorHex {
            return makeItem(
                kind: .color,
                text: plainText,
                rtf: nil,
                html: nil,
                image: nil,
                filePaths: [],
                url: nil,
                urlTitle: nil,
                color: colorHex,
                source: source
            )
        }
        if let rtfData {
            return makeItem(
                kind: .richText,
                text: plainText,
                rtf: rtfData,
                html: html,
                image: nil,
                filePaths: [],
                url: nil,
                urlTitle: nil,
                color: nil,
                source: source
            )
        }
        if let html {
            return makeItem(
                kind: .html,
                text: plainText,
                rtf: nil,
                html: html,
                image: nil,
                filePaths: [],
                url: nil,
                urlTitle: nil,
                color: nil,
                source: source
            )
        }
        if let plainText, !plainText.isEmpty {
            return makeItem(
                kind: .text,
                text: plainText,
                rtf: nil,
                html: nil,
                image: nil,
                filePaths: [],
                url: nil,
                urlTitle: nil,
                color: nil,
                source: source
            )
        }
        return nil
    }

    private static func readFilePaths(
        from pasteboard: NSPasteboard,
        types: Set<NSPasteboard.PasteboardType>
    ) -> [String] {
        guard types.contains(.fileURL) else { return [] }

        var urls: [URL] = []
        if let objects = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) {
            for object in objects {
                if let url = object as? URL {
                    urls.append(url)
                } else if let url = object as? NSURL {
                    urls.append(url as URL)
                }
            }
        }
        if urls.isEmpty,
           let raw = pasteboard.string(forType: .fileURL),
           let url = URL(string: raw) {
            urls.append(url)
        }

        var seen = Set<String>()
        return urls
            .filter(\.isFileURL)
            .map(\.path)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func readWebURL(
        from pasteboard: NSPasteboard,
        types: Set<NSPasteboard.PasteboardType>
    ) -> URL? {
        guard types.contains(.URL),
              let raw = normalizedText(pasteboard.string(forType: .URL)),
              raw.count <= 8192,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              !scheme.isEmpty,
              scheme != "file" else {
            return nil
        }
        // Web links must have a usable host; other absolute URLs (mailto:, ftp:) are
        // accepted because they were explicitly published through the URL type.
        if scheme == "http" || scheme == "https" {
            guard let host = url.host, !host.isEmpty else { return nil }
        }
        return url
    }

    private static func readImagePNG(
        from pasteboard: NSPasteboard,
        types: Set<NSPasteboard.PasteboardType>
    ) -> Data? {
        if types.contains(.png),
           let data = nonEmptyData(pasteboard.data(forType: .png)),
           data.count <= maximumImageBytes,
           let pixels = imagePixelCount(of: data),
           pixels <= maximumImagePixels {
            return data
        }
        if types.contains(.tiff),
           let tiff = nonEmptyData(pasteboard.data(forType: .tiff)),
           tiff.count <= maximumImageBytes * 4,
           let pixels = imagePixelCount(of: tiff),
           pixels <= maximumImagePixels,
           let representation = NSBitmapImageRep(data: tiff),
           let png = representation.representation(using: .png, properties: [:]),
           png.count <= maximumImageBytes {
            return png
        }
        return nil
    }

    /// Reads pixel dimensions without decoding the image, so a huge TIFF cannot
    /// allocate gigabytes of RGBA memory before the limit is checked.
    private static func imagePixelCount(of data: Data) -> Int? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else {
            return nil
        }
        let (product, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, product > 0 else { return nil }
        return product
    }

    /// Treats unreadable image payloads as unsafe for imported data: valid items
    /// created by capture always expose dimensions, while a crafted backup could
    /// otherwise smuggle a compressed decoding bomb into the renderer.
    private static func unsafeImagePayload(_ data: Data?, byteLimit: Int, pixelLimit: Int) -> Bool {
        guard let data else { return false }
        guard data.count <= byteLimit else { return true }
        guard let pixels = imagePixelCount(of: data) else { return true }
        return pixels > pixelLimit
    }

    /// Whether a legacy value has the narrow overflow shape produced when
    /// boundary truncation replaced a partial UTF-8 sequence with U+FFFD.
    private static func isCaptureCompatibleOverflow(_ value: String?, byteLimit: Int) -> Bool {
        guard let value else { return false }
        let byteCount = value.utf8.count
        guard byteCount > byteLimit, byteCount <= byteLimit + 2 else { return false }
        return value.hasSuffix("\u{FFFD}")
    }

    /// Truncates a string to a UTF-8 byte budget (used for hostile pasteboard text).
    private static func limitedText(_ value: String?, byteLimit: Int) -> String? {
        guard let value else { return nil }
        let data = Data(value.utf8)
        guard data.count > byteLimit else { return value }
        var end = byteLimit
        while end > 0 {
            let candidate = String(decoding: data.prefix(end), as: UTF8.self)
            if candidate.utf8.count <= byteLimit { return candidate }
            end -= 1
        }
        return ""
    }

    private static func detectURL(in text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 2048,
              !trimmed.contains(where: \.isWhitespace),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    private static func detectColor(in text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return nil }
        return HexColor.normalized(trimmed)
    }

    private static func resolvedURLTitle(for url: URL?, pasteboard: NSPasteboard) -> String? {
        guard let url else { return nil }
        let nameType = NSPasteboard.PasteboardType("public.url-name")
        if let name = normalizedText(pasteboard.string(forType: nameType)) {
            let collapsed = name
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
            if !collapsed.isEmpty {
                return String(collapsed.prefix(300))
            }
        }
        return url.host ?? url.absoluteString
    }

    private static func normalizedText(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func nonEmptyData(_ data: Data?) -> Data? {
        guard let data, !data.isEmpty else { return nil }
        return data
    }

    /// Extracts the visible string from RTF when the pasteboard also lacks a plain string.
    private static func plainText(fromRTF data: Data) -> String? {
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.rtf
        ]
        guard let attributed = try? NSAttributedString(
            data: data,
            options: options,
            documentAttributes: nil
        ) else {
            return nil
        }
        return normalizedText(limitedText(attributed.string, byteLimit: maximumTextBytes))
    }

    private static func makeItem(
        kind: ClipboardItemKind,
        text: String?,
        rtf: Data?,
        html: String?,
        image: Data?,
        filePaths: [String],
        url: URL?,
        urlTitle: String?,
        color: String?,
        source: SourceApplication
    ) -> ClipboardItem {
        let hash = hashValue(
            kind: kind,
            text: text,
            rtf: rtf,
            image: image,
            files: filePaths,
            url: url?.absoluteString,
            color: color,
            html: html
        )
        // Keep every summand in its own typed constant: a single chained optional
        // expression over seven payloads exceeds the type-checker budget on older
        // Swift toolchains (CI) even though newer ones accept it.
        let textSize: Int = text?.utf8.count ?? 0
        let rtfSize: Int = rtf?.count ?? 0
        let htmlSize: Int = html?.utf8.count ?? 0
        let imageSize: Int = image?.count ?? 0
        let urlSize: Int = url?.absoluteString.utf8.count ?? 0
        let colorSize: Int = color?.utf8.count ?? 0
        let pathSize: Int = filePaths.reduce(0) { $0 + $1.utf8.count }
        let byteSize: Int = textSize + rtfSize + htmlSize + imageSize + urlSize + colorSize + pathSize

        return ClipboardItem(
            kind: kind,
            text: text,
            rtfData: rtf,
            html: html,
            urlString: url?.absoluteString,
            urlTitle: urlTitle,
            imagePNGData: image,
            filePaths: filePaths,
            colorHex: color,
            sourceBundleID: source.bundleID,
            sourceAppName: source.name,
            sourceColorHex: source.colorHex,
            contentHash: hash,
            byteSize: byteSize
        )
    }

    /// Recomputes the content hash from an item's payloads.
    ///
    /// Used when importing untrusted backups so a crafted `contentHash` cannot
    /// collide with a local item's hash to attach pinboard memberships or skip
    /// deduplication. Production capture already stores genuine hashes.
    static func recomputedContentHash(for item: ClipboardItem) -> String {
        hashValue(
            kind: item.kind,
            text: item.text,
            rtf: item.rtfData,
            image: item.imagePNGData,
            files: item.filePaths,
            url: item.urlString,
            color: item.colorHex,
            html: item.html
        )
    }

    /// Computes a SHA-256 hash over the kind and the stored payload.
    static func hashValue(
        kind: ClipboardItemKind,
        text: String?,
        image: Data?,
        files: [String],
        url: String?,
        color: String?,
        html: String?
    ) -> String {
        hashValue(
            kind: kind,
            text: text,
            rtf: nil,
            image: image,
            files: files,
            url: url,
            color: color,
            html: html
        )
    }

    private static func hashValue(
        kind: ClipboardItemKind,
        text: String?,
        rtf: Data?,
        image: Data?,
        files: [String],
        url: String?,
        color: String?,
        html: String?
    ) -> String {
        let components: [String] = [
            "kind=\(kind.rawValue)",
            "text=\(text ?? "")",
            "html=\(html ?? "")",
            "url=\(url ?? "")",
            "color=\(color ?? "")",
            "files=\(files.joined(separator: "\u{1F}"))"
        ]
        var hasher = SHA256()
        hasher.update(data: Data(components.joined(separator: "\u{1E}").utf8))
        // Length-prefix binary payloads so different payload combinations cannot alias.
        for payload in [rtf, image] {
            guard let payload else { continue }
            var length = UInt64(payload.count).bigEndian
            withUnsafeBytes(of: &length) { hasher.update(bufferPointer: $0) }
            hasher.update(data: payload)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

private extension ClipboardItem {
    /// The bare host used as the default title before page metadata is resolved.
    var fallbackURLTitle: String? {
        guard kind == .url, let urlString, let url = URL(string: urlString) else {
            return nil
        }
        return url.host ?? url.absoluteString
    }
}

/// Outcome of merging a restored backup into the live history.
struct ClipboardImportReport {
    var addedItems = 0
    var skippedDuplicates = 0
    var skippedSensitive = 0
    var skippedOversized = 0
    var addedPinboards = 0
    /// Imported item identifier mapped to the local identifier after deduplication.
    var itemIDMap: [UUID: UUID] = [:]
    /// Imported pinboard identifier mapped to the local identifier.
    var pinboardIDMap: [UUID: UUID] = [:]
}
