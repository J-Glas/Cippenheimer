import AppKit
import CryptoKit
import Foundation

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
    var isPaused = false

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

    private let metadataResolver = URLMetadataResolver()

    private var timer: Timer?
    private var lastChangeCount: Int
    private var ownChangeCounts: Set<Int> = []
    private let maxOwnChangeCounts = 32

    private let itemsFileName = "items.json"
    private let pinboardsFileName = "pinboards.json"

    init(storageDirectory: URL = ClipboardStore.defaultDirectory) {
        self.storageDirectory = storageDirectory
        self.historyLimit = Self.loadHistoryLimit()
        self.lastChangeCount = NSPasteboard.general.changeCount
        try? AppPaths.ensureDirectory(storageDirectory)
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
        let normalized = max(0, limit)
        historyLimit = normalized
        if persist {
            UserDefaults.standard.set(normalized, forKey: Self.historyLimitDefaultsKey)
        }
        trimHistory()
        save()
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
        lastChangeCount = NSPasteboard.general.changeCount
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
    }

    @discardableResult
    func pollNow() -> ClipboardItem? {
        guard !isPaused else { return nil }

        let pasteboard = NSPasteboard.general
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
        let pasteboard = NSPasteboard.general
        lastChangeCount = pasteboard.changeCount

        // Never capture content explicitly marked as concealed, transient or sensitive.
        guard !Self.isConcealed(pasteboard) else { return nil }

        let source = SourceApplication.current()
        if ignoreSensitiveContent,
           Self.isPasswordManagerSource(bundleID: source.bundleID, appName: source.name) {
            return nil
        }

        guard let captured = Self.readContents(from: pasteboard, source: source) else {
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
            save()
            notify()
            resolveMetadata(forItemID: existing.id)
            return existing
        }

        items.insert(captured, at: 0)
        trimHistory()
        save()
        notify()
        resolveMetadata(forItemID: captured.id)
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
        pinboards.append(pinboard)
        save()
        notify()
        return pinboard
    }

    func renamePinboard(id: UUID, to name: String) {
        guard let index = pinboards.firstIndex(where: { $0.id == id }) else { return }
        pinboards[index].name = name
        save()
        notify()
    }

    func setPinboardColor(id: UUID, colorHex: String) {
        guard let index = pinboards.firstIndex(where: { $0.id == id }) else { return }
        pinboards[index].colorHex = HexColor.normalized(colorHex) ?? pinboards[index].colorHex
        save()
        notify()
    }

    func deletePinboard(id: UUID) {
        guard pinboards.contains(where: { $0.id == id }) else { return }
        pinboards.removeAll { $0.id == id }
        for index in items.indices {
            items[index].pinboardIDs.remove(id)
            items[index].isPinned = !items[index].pinboardIDs.isEmpty
        }
        trimHistory()
        save()
        notify()
    }

    func setPinned(_ pinned: Bool, itemID: UUID, pinboardID: UUID) {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        if pinned {
            items[index].pinboardIDs.insert(pinboardID)
        } else {
            items[index].pinboardIDs.remove(pinboardID)
        }
        items[index].isPinned = !items[index].pinboardIDs.isEmpty
        trimHistory()
        save()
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
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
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
        save()
        notify()
        return updated
    }

    func deleteItem(id: UUID) {
        guard items.contains(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        save()
        notify()
    }

    func clearHistory(keepPinned: Bool) {
        if keepPinned {
            items.removeAll { !$0.isPinned }
        } else {
            items.removeAll()
        }
        save()
        notify()
    }

    // MARK: - Metadata

    private func resolveMetadata(forItemID id: UUID) {
        guard let item = item(withID: id),
              item.kind == .url,
              let rawURL = item.urlString,
              let url = URL(string: rawURL) else {
            return
        }

        metadataResolver.loadMetadata(for: url) { [weak self] metadata in
            guard let self, let index = self.items.firstIndex(where: { $0.id == id }) else {
                return
            }

            var changed = false
            if let title = metadata.title,
               !title.isEmpty,
               self.items[index].urlTitle != title {
                self.items[index].urlTitle = title
                changed = true
            }
            if let favicon = metadata.favicon,
               !favicon.isEmpty,
               self.items[index].faviconData != favicon {
                self.items[index].faviconData = favicon
                changed = true
            }

            guard changed else { return }
            self.save()
            self.notify()
        }
    }

    // MARK: - Persistence

    func save() {
        do {
            try AppPaths.ensureDirectory(storageDirectory)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let itemsData = try encoder.encode(items)
            let boardsData = try encoder.encode(pinboards)
            try StoreCipher.shared.writeEncryptedFile(
                data: itemsData,
                to: storageDirectory.appendingPathComponent(itemsFileName)
            )
            try StoreCipher.shared.writeEncryptedFile(
                data: boardsData,
                to: storageDirectory.appendingPathComponent(pinboardsFileName)
            )
        } catch {
            NSLog("Cippenheimer: failed to persist clipboard store: \(error)")
        }
    }

    func reload() {
        try? AppPaths.ensureDirectory(storageDirectory)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        items = decode([ClipboardItem].self, from: itemsFileName, decoder: decoder) ?? []
        pinboards = decode([Pinboard].self, from: pinboardsFileName, decoder: decoder) ?? []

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
        if ignoreSensitiveContent {
            let countBeforePurge = items.count
            items.removeAll {
                Self.isPasswordManagerSource(
                    bundleID: $0.sourceBundleID,
                    appName: $0.sourceAppName
                )
            }
            if items.count != countBeforePurge {
                save()
            }
        }

        notify()
    }

    /// Removes all persisted items that originated from a known password manager.
    /// Returns the number of removed entries.
    @discardableResult
    func purgeSensitiveHistory() -> Int {
        let countBeforePurge = items.count
        items.removeAll {
            Self.isPasswordManagerSource(
                bundleID: $0.sourceBundleID,
                appName: $0.sourceAppName
            )
        }
        let removed = countBeforePurge - items.count
        if removed > 0 {
            save()
            notify()
        }
        return removed
    }

    private func decode<T: Decodable>(
        _ type: T.Type,
        from fileName: String,
        decoder: JSONDecoder
    ) -> T? {
        let url = storageDirectory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            // Transparently accepts both encrypted envelopes and legacy plaintext.
            let data = try StoreCipher.shared.readFile(at: url)
            return try decoder.decode(T.self, from: data)
        } catch {
            NSLog("Cippenheimer: failed to load \(fileName): \(error)")
            return nil
        }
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

    private static func isConcealed(_ pasteboard: NSPasteboard) -> Bool {
        let types = pasteboard.types ?? []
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
        )
        let plainText = normalizedText(pasteboard.string(forType: .string))
            ?? rtfData.flatMap(plainText(fromRTF:))
        let html = normalizedText(
            pasteboard.string(forType: .html)
                ?? (types.contains(.html) ? pasteboard.data(forType: .html).flatMap {
                    String(data: $0, encoding: .utf8)
                } : nil)
        )

        var filePaths = readFilePaths(from: pasteboard, types: types)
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
           let data = nonEmptyData(pasteboard.data(forType: .png)) {
            return data
        }
        if types.contains(.tiff),
           let tiff = nonEmptyData(pasteboard.data(forType: .tiff)),
           let representation = NSBitmapImageRep(data: tiff),
           let png = representation.representation(using: .png, properties: [:]) {
            return png
        }
        return nil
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
        return normalizedText(attributed.string)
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
        let byteSize = (text?.utf8.count ?? 0)
            + (rtf?.count ?? 0)
            + (html?.utf8.count ?? 0)
            + (image?.count ?? 0)
            + (url?.absoluteString.utf8.count ?? 0)
            + (color?.utf8.count ?? 0)
            + filePaths.reduce(0) { $0 + $1.utf8.count }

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
        var data = Data(components.joined(separator: "\u{1E}").utf8)
        // Length-prefix binary payloads so different payload combinations cannot alias.
        for payload in [rtf, image] {
            guard let payload else { continue }
            var length = UInt64(payload.count).bigEndian
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(payload)
        }
        let digest = SHA256.hash(data: data)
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
