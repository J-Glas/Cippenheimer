import AppKit
import Foundation

// Content filters, tags and saved smart filters for the clipboard drawer.
//
// Integration points for the drawer owner:
//
// 1. Create one `TagStore` and one `SmartFilterStore` per storage directory and
//    keep those instances alive for the lifetime of the drawer. Passing two
//    different stores that point at the same file only duplicates reads; writes
//    would overwrite each other, so share the instances.
//
//        let tagStore = TagStore(storageDirectory: store.storageDirectory)
//        let smartFilterStore = SmartFilterStore(storageDirectory: store.storageDirectory)
//        let filterBar = ClipboardFilterBarView(tagStore: tagStore,
//                                               smartFilterStore: smartFilterStore)
//
// 2. Embed `ClipboardFilterBarView` directly below the drawer's top row. The view
//    exposes an intrinsic height of 28 points and stretches horizontally.
//
// 3. In `DrawerController.refresh`, replace the call to
//    `store.filteredItems(pinboardID:query:)` with:
//
//        filterBar.setPinboardID(selectedPinboardID)
//        let items = ClipboardFilterEngine.filter(items: store.items,
//                                                 query: filterBar.query,
//                                                 tags: tagStore)
//
//    `ClipboardFilterEngine` already applies the pinboard, search text, content
//    type, source application, date range and tag filters and returns a stable
//    `createdAt` descending order.
//
// 4. Subscribe to `filterBar.onQueryChanged` and call `refresh()` again. The
//    filter bar does not mutate the store. The drawer's existing search field
//    remains the owner of `searchText`, so keep it in sync before filtering:
//
//        var query = filterBar.query
//        query.searchText = contentView.searchText
//        filterBar.query = query
//
//    Assigning `query` updates the controls but deliberately does not call
//    `onQueryChanged`, which prevents feedback loops.
//
// 5. For tagging a single item, present `TagEditorView(tagStore:itemID:)` in a
//    popover or a sheet and call the drawer's refresh hook from
//    `onTagsChanged`. For a compact read-only display use `TagChipView`.
//
// 6. Smart filters are saved and listed by `SmartFilterBarView`, which is
//    already embedded in `ClipboardFilterBarView` when a `SmartFilterStore` is
//    supplied. `onSmartFilterSaved`, `onSmartFilterApplied` and
//    `onSmartFilterDeleted` are available for additional UI state.
//
// 7. Call `filterBar.configure(items:tags:)` whenever the store contents or the
//    tag list change so the source-application and tag menus stay accurate.
//    This is also a good moment to drop assignments for deleted items:
//
//        tagStore.pruneAssignments(using: store)
//
//    `pruneAssignments` only writes when stale assignments exist.
//
// All tag and smart-filter writes are atomic JSON files inside the clipboard
// store directory. Filter bar state itself is intentionally transient.

// MARK: - Content type filter

/// The coarse content categories offered by the filter bar.
enum ContentTypeFilter: String, CaseIterable, Codable, Hashable {
    case all
    case text
    case image
    case link
    case file
    case color

    /// Label shown in menus and the filter bar.
    var displayName: String {
        switch self {
        case .all: return L10n.tr("All Types")
        case .text: return L10n.tr("Text")
        case .image: return L10n.tr("Image")
        case .link: return L10n.tr("Link")
        case .file: return L10n.tr("File")
        case .color: return L10n.tr("Color")
        }
    }

    /// Clipboard kinds covered by this filter. Empty means every kind.
    var kinds: Set<ClipboardItemKind> {
        switch self {
        case .all:
            return Set(ClipboardItemKind.allCases)
        case .text:
            // Rich text and HTML are textual content for filtering purposes.
            return [.text, .richText, .html]
        case .image:
            return [.image]
        case .link:
            return [.url]
        case .file:
            return [.file]
        case .color:
            return [.color]
        }
    }

    /// Returns true when an item of `kind` belongs to this category.
    func matches(_ kind: ClipboardItemKind) -> Bool {
        switch self {
        case .all:
            return true
        default:
            return kinds.contains(kind)
        }
    }
}

// MARK: - Date range

/// Preset date ranges offered by the filter bar.
enum DateRangePreset: String, CaseIterable, Codable, Hashable {
    case any
    case today
    case last7Days
    case last30Days
    case custom

    var displayName: String {
        switch self {
        case .any: return L10n.tr("Any Time")
        case .today: return L10n.tr("Today")
        case .last7Days: return L10n.tr("Last 7 Days")
        case .last30Days: return L10n.tr("Last 30 Days")
        case .custom: return L10n.tr("Custom Range")
        }
    }

    /// The range for presets, computed against the supplied reference date.
    /// `custom` returns `nil` because custom bounds live in `ClipboardQuery`.
    func dateInterval(now: Date = Date(), calendar: Calendar = .current) -> DateInterval? {
        let startOfToday = calendar.startOfDay(for: now)
        let end = Self.endOfDay(now, calendar: calendar)

        switch self {
        case .any:
            return nil
        case .today:
            return DateInterval(start: startOfToday, end: end)
        case .last7Days:
            let start = calendar.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday
            return DateInterval(start: start, end: end)
        case .last30Days:
            let start = calendar.date(byAdding: .day, value: -29, to: startOfToday) ?? startOfToday
            return DateInterval(start: start, end: end)
        case .custom:
            return nil
        }
    }

    /// Exclusive upper bound expressed as the final second of the given day.
    static func endOfDay(_ date: Date, calendar: Calendar = .current) -> Date {
        let start = calendar.startOfDay(for: date)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: start) ?? start
        return nextDay.addingTimeInterval(-1)
    }
}

// MARK: - Query

/// A complete, serializable description of the visible clipboard subset.
///
/// Empty sets mean "no restriction". `tagIDs` matches items that carry *any* of
/// the selected tags. `pinboardID` restricts the query to one pinboard.
struct ClipboardQuery: Codable, Equatable, Hashable {
    var searchText: String
    var types: Set<ContentTypeFilter>
    var sourceBundleIDs: Set<String>
    var datePreset: DateRangePreset
    var customStartDate: Date?
    var customEndDate: Date?
    var tagIDs: Set<UUID>
    var pinboardID: UUID?

    init(
        searchText: String = "",
        types: Set<ContentTypeFilter> = [],
        sourceBundleIDs: Set<String> = [],
        datePreset: DateRangePreset = .any,
        customStartDate: Date? = nil,
        customEndDate: Date? = nil,
        tagIDs: Set<UUID> = [],
        pinboardID: UUID? = nil
    ) {
        self.searchText = searchText
        self.types = types
        self.sourceBundleIDs = sourceBundleIDs
        self.datePreset = datePreset
        self.customStartDate = customStartDate
        self.customEndDate = customEndDate
        self.tagIDs = tagIDs
        self.pinboardID = pinboardID
    }

    /// True when no filter would remove anything.
    var isEmpty: Bool {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && types.isEmpty
            && sourceBundleIDs.isEmpty
            && datePreset == .any
            && tagIDs.isEmpty
            && pinboardID == nil
    }

    /// Number of active controls, used by the filter bar for its Clear button.
    var activeFilterCount: Int {
        var count = 0
        if !types.isEmpty { count += 1 }
        if !sourceBundleIDs.isEmpty { count += 1 }
        if datePreset != .any { count += 1 }
        if !tagIDs.isEmpty { count += 1 }
        return count
    }

    /// A copy with the content filters removed while preserving search text and
    /// the selected pinboard.
    func clearingFilters() -> ClipboardQuery {
        var copy = self
        copy.types = []
        copy.sourceBundleIDs = []
        copy.datePreset = .any
        copy.customStartDate = nil
        copy.customEndDate = nil
        copy.tagIDs = []
        return copy
    }

    /// Resolves the effective date interval, including custom bounds.
    func dateInterval(
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> DateInterval? {
        switch datePreset {
        case .custom:
            let start = customStartDate.map { calendar.startOfDay(for: $0) }
            let end = customEndDate.map { DateRangePreset.endOfDay($0, calendar: calendar) }
            switch (start, end) {
            case let (start?, end?):
                if start <= end {
                    return DateInterval(start: start, end: end)
                }
                return DateInterval(start: end, end: start)
            case let (start?, nil):
                return DateInterval(start: start, end: .distantFuture)
            case let (nil, end?):
                return DateInterval(start: .distantPast, end: end)
            case (nil, nil):
                return nil
            }
        default:
            return datePreset.dateInterval(now: now, calendar: calendar)
        }
    }
}

// MARK: - Filter engine

/// A source application grouped from the current clipboard items.
struct SourceAppFacet: Identifiable, Hashable {
    /// Bundle identifier, or an empty string for items without one.
    let bundleID: String
    let name: String
    let count: Int

    var id: String { bundleID }
}

/// Applies a `ClipboardQuery` to clipboard items without mutating any store.
struct ClipboardFilterEngine {
    init() {}

    /// Instance form for callers that prefer injecting the engine.
    func filter(
        items: [ClipboardItem],
        query: ClipboardQuery,
        tags: TagStore? = nil
    ) -> [ClipboardItem] {
        Self.filter(items: items, query: query, tags: tags)
    }

    /// Filters and returns items in a stable `createdAt` descending order.
    ///
    /// When `query.tagIDs` is non-empty and `tags` is `nil`, the tag constraint
    /// cannot be satisfied and no items are returned. Pass the same `TagStore`
    /// that owns the assignments.
    static func filter(
        items: [ClipboardItem],
        query: ClipboardQuery,
        tags: TagStore? = nil
    ) -> [ClipboardItem] {
        let tokens = searchTokens(for: query.searchText)
        let interval = query.dateInterval()
        let typeFilters = query.types.filter { $0 != .all }

        var matched: [(offset: Int, item: ClipboardItem)] = []
        matched.reserveCapacity(items.count)

        for (offset, item) in items.enumerated() {
            if let pinboardID = query.pinboardID,
               !item.pinboardIDs.contains(pinboardID) {
                continue
            }

            if !query.types.isEmpty,
               !query.types.contains(.all),
               typeFilters.allSatisfy({ !$0.matches(item.kind) }) {
                continue
            }

            if !query.sourceBundleIDs.isEmpty,
               !query.sourceBundleIDs.contains(sourceKey(for: item)) {
                continue
            }

            if let interval,
               !(item.createdAt >= interval.start && item.createdAt <= interval.end) {
                continue
            }

            if !query.tagIDs.isEmpty {
                guard let tags else { continue }
                let assigned = tags.tagIDs(for: item.id)
                if assigned.isDisjoint(with: query.tagIDs) {
                    continue
                }
            }

            if !tokens.isEmpty {
                let haystack = searchableText(for: item)
                if !tokens.allSatisfy({ haystack.contains($0) }) {
                    continue
                }
            }

            matched.append((offset, item))
        }

        return matched.sorted { lhs, rhs in
            if lhs.item.createdAt != rhs.item.createdAt {
                return lhs.item.createdAt > rhs.item.createdAt
            }
            return lhs.offset < rhs.offset
        }.map(\.item)
    }

    /// Counts items per content category. The `.all` entry includes every item.
    static func typeCounts(for items: [ClipboardItem]) -> [ContentTypeFilter: Int] {
        var counts: [ContentTypeFilter: Int] = [.all: items.count]
        for filter in ContentTypeFilter.allCases where filter != .all {
            counts[filter] = items.reduce(into: 0) { result, item in
                if filter.matches(item.kind) {
                    result += 1
                }
            }
        }
        return counts
    }

    /// Groups the supplied items by source application, most frequent first.
    static func availableSourceApps(for items: [ClipboardItem]) -> [SourceAppFacet] {
        var groups: [String: (name: String, count: Int)] = [:]
        for item in items {
            let key = sourceKey(for: item)
            if let existing = groups[key] {
                groups[key] = (existing.name, existing.count + 1)
            } else {
                groups[key] = (item.sourceAppName, 1)
            }
        }

        return groups.map { key, value in
            SourceAppFacet(
                bundleID: key,
                name: value.name,
                count: value.count
            )
        }.sorted { lhs, rhs in
            if lhs.count != rhs.count {
                return lhs.count > rhs.count
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// The stable key used for the source-application filter.
    static func sourceKey(for item: ClipboardItem) -> String {
        item.sourceBundleID ?? ""
    }

    // MARK: Search

    private static func searchTokens(for text: String) -> [String] {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
    }

    private static func searchableText(for item: ClipboardItem) -> String {
        var parts: [String] = [
            item.displayTitle,
            item.previewText,
            item.kind.displayName,
            item.kind.rawValue,
            item.sourceAppName
        ]
        if let text = item.text { parts.append(text) }
        if let html = item.html { parts.append(html) }
        if let urlString = item.urlString { parts.append(urlString) }
        if let urlTitle = item.urlTitle { parts.append(urlTitle) }
        if let colorHex = item.colorHex { parts.append(colorHex) }
        if !item.filePaths.isEmpty {
            parts.append(item.filePaths.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n").lowercased()
    }
}

// MARK: - Tag model

/// A user-created label that can be attached to clipboard items.
struct Tag: Identifiable, Codable, Equatable, Hashable {
    static let defaultColorHex = "#6C7BFF"

    let id: UUID
    var name: String
    var colorHex: String
    let createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        colorHex: String = Tag.defaultColorHex,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.createdAt = createdAt
    }
}

// MARK: - Tag store

/// Persists tags and their item assignments in `tags.json`.
///
/// The file is a versioned envelope:
///
///     { "version": 1, "tags": [...], "assignments": { "<item-uuid>": ["<tag-uuid>"] } }
///
/// All public methods are safe to call from the main thread. Mutations take a
/// recursive lock, write atomically and then notify `onChange` on the main queue.
final class TagStore {
    static let fileName = "tags.json"
    static let currentVersion = 1
    static let maximumNameLength = 40

    /// Called on the main thread after tags or assignments change.
    var onChange: (() -> Void)?

    let storageDirectory: URL

    private var _tags: [Tag] = []
    private var assignments: [UUID: Set<UUID>] = [:]
    private var writesAllowed = false
    private let lock = NSRecursiveLock()

    private var fileURL: URL {
        storageDirectory.appendingPathComponent(Self.fileName)
    }

    /// Written after the first encrypted persist; a plaintext file afterwards is
    /// a downgrade/tamper and is rejected (fail closed).
    private var encryptedMarkerURL: URL {
        storageDirectory.appendingPathComponent(".\(Self.fileName).encrypted")
    }

    // MARK: Lifecycle

    init(storageDirectory: URL = ClipboardStore.defaultDirectory) {
        self.storageDirectory = storageDirectory
        try? AppPaths.ensureDirectory(storageDirectory)
        lock.lock()
        loadLocked()
        lock.unlock()
    }

    convenience init(store: ClipboardStore) {
        self.init(storageDirectory: store.storageDirectory)
    }

    // MARK: Reads

    /// All tags in creation order.
    var tags: [Tag] {
        locked { _tags }
    }

    func tag(withID id: UUID) -> Tag? {
        locked { _tags.first { $0.id == id } }
    }

    func canCreateTag(named name: String) -> Bool {
        let normalized = normalizeName(name)
        guard !normalized.isEmpty else { return false }
        return locked {
            !_tags.contains { $0.name.caseInsensitiveCompare(normalized) == .orderedSame }
        }
    }

    /// Tag identifiers currently assigned to the item.
    func tagIDs(for itemID: UUID) -> Set<UUID> {
        locked { assignments[itemID] ?? [] }
    }

    /// Assigned tags in tag creation order.
    func tags(for itemID: UUID) -> [Tag] {
        locked {
            let ids = assignments[itemID] ?? []
            return _tags.filter { ids.contains($0.id) }
        }
    }

    /// Item identifiers carrying the tag.
    func itemIDs(for tagID: UUID) -> Set<UUID> {
        locked {
            Set(assignments.compactMap { itemID, tagIDs in
                tagIDs.contains(tagID) ? itemID : nil
            })
        }
    }

    func itemCount(for tagID: UUID) -> Int {
        locked {
            assignments.reduce(into: 0) { result, entry in
                if entry.value.contains(tagID) {
                    result += 1
                }
            }
        }
    }

    // MARK: Mutations

    /// Creates a tag. Returns `nil` for empty or duplicate (case-insensitive)
    /// names. `colorHex` is normalized when possible.
    @discardableResult
    func createTag(name: String, colorHex: String = Tag.defaultColorHex) -> Tag? {
        let normalized = normalizeName(name)
        guard !normalized.isEmpty else { return nil }

        lock.lock()
        guard writesAllowed else {
            lock.unlock()
            return nil
        }
        guard !_tags.contains(where: {
            $0.name.caseInsensitiveCompare(normalized) == .orderedSame
        }) else {
            lock.unlock()
            return nil
        }

        let tag = Tag(
            name: normalized,
            colorHex: HexColor.normalized(colorHex) ?? Tag.defaultColorHex
        )
        _tags.append(tag)
        persistLocked()
        lock.unlock()
        notifyChange()
        return tag
    }

    /// Renames a tag. Returns false for unknown tags, empty names or a name
    /// already used by another tag.
    @discardableResult
    func renameTag(id: UUID, to name: String) -> Bool {
        let normalized = normalizeName(name)
        guard !normalized.isEmpty else { return false }

        lock.lock()
        guard writesAllowed else {
            lock.unlock()
            return false
        }
        guard let index = _tags.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return false
        }
        guard !_tags.contains(where: {
            $0.id != id && $0.name.caseInsensitiveCompare(normalized) == .orderedSame
        }) else {
            lock.unlock()
            return false
        }

        let existing = _tags[index]
        _tags[index] = Tag(
            id: existing.id,
            name: normalized,
            colorHex: existing.colorHex,
            createdAt: existing.createdAt
        )
        persistLocked()
        lock.unlock()
        notifyChange()
        return true
    }

    /// Updates the accent color of a tag.
    @discardableResult
    func setTagColor(id: UUID, colorHex: String) -> Bool {
        guard let normalized = HexColor.normalized(colorHex) else { return false }

        lock.lock()
        guard writesAllowed else {
            lock.unlock()
            return false
        }
        guard let index = _tags.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return false
        }
        let existing = _tags[index]
        guard existing.colorHex != normalized else {
            lock.unlock()
            return true
        }
        _tags[index] = Tag(
            id: existing.id,
            name: existing.name,
            colorHex: normalized,
            createdAt: existing.createdAt
        )
        persistLocked()
        lock.unlock()
        notifyChange()
        return true
    }

    /// Deletes a tag and all of its assignments.
    @discardableResult
    func deleteTag(id: UUID) -> Bool {
        lock.lock()
        guard writesAllowed else {
            lock.unlock()
            return false
        }
        guard let index = _tags.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return false
        }
        _tags.remove(at: index)
        assignments = assignments.compactMapValues { tagIDs in
            let remaining = tagIDs.subtracting([id])
            return remaining.isEmpty ? nil : remaining
        }
        persistLocked()
        lock.unlock()
        notifyChange()
        return true
    }

    /// Assigns or unassigns a tag. Returns true when the assignment changed.
    @discardableResult
    func setTag(_ tagID: UUID, assigned: Bool, to itemID: UUID) -> Bool {
        lock.lock()
        guard writesAllowed else {
            lock.unlock()
            return false
        }
        guard _tags.contains(where: { $0.id == tagID }) else {
            lock.unlock()
            return false
        }

        var tagIDs = assignments[itemID] ?? []
        let changed: Bool
        if assigned {
            changed = tagIDs.insert(tagID).inserted
        } else {
            changed = tagIDs.remove(tagID) != nil
        }

        if changed {
            if tagIDs.isEmpty {
                assignments.removeValue(forKey: itemID)
            } else {
                assignments[itemID] = tagIDs
            }
            persistLocked()
        }
        lock.unlock()
        if changed {
            notifyChange()
        }
        return changed
    }

    func assign(_ tagID: UUID, to itemID: UUID) {
        _ = setTag(tagID, assigned: true, to: itemID)
    }

    func unassign(_ tagID: UUID, from itemID: UUID) {
        _ = setTag(tagID, assigned: false, to: itemID)
    }

    /// Toggles a tag and returns the new assigned state.
    @discardableResult
    func toggleTag(_ tagID: UUID, for itemID: UUID) -> Bool {
        lock.lock()
        guard writesAllowed else {
            lock.unlock()
            return false
        }
        guard _tags.contains(where: { $0.id == tagID }) else {
            lock.unlock()
            return false
        }

        var tagIDs = assignments[itemID] ?? []
        let nowAssigned: Bool
        if tagIDs.contains(tagID) {
            tagIDs.remove(tagID)
            nowAssigned = false
        } else {
            tagIDs.insert(tagID)
            nowAssigned = true
        }

        if tagIDs.isEmpty {
            assignments.removeValue(forKey: itemID)
        } else {
            assignments[itemID] = tagIDs
        }
        persistLocked()
        lock.unlock()
        notifyChange()
        return nowAssigned
    }

    /// Drops assignments for clipboard items that no longer exist.
    /// Returns the number of item records that were removed.
    @discardableResult
    func pruneAssignments(validItemIDs: Set<UUID>) -> Int {
        lock.lock()
        guard writesAllowed else {
            lock.unlock()
            return 0
        }
        let stale = assignments.keys.filter { !validItemIDs.contains($0) }
        guard !stale.isEmpty else {
            lock.unlock()
            return 0
        }
        for itemID in stale {
            assignments.removeValue(forKey: itemID)
        }
        persistLocked()
        lock.unlock()
        notifyChange()
        return stale.count
    }

    /// Convenience overload for a live `ClipboardStore`.
    @discardableResult
    func pruneAssignments(using store: ClipboardStore) -> Int {
        pruneAssignments(validItemIDs: Set(store.items.map(\.id)))
    }

    // MARK: Persistence

    /// Re-reads `tags.json` and notifies observers.
    func reload() {
        lock.lock()
        loadLocked()
        lock.unlock()
        notifyChange()
    }

    /// Forces a synchronous write of the current state.
    func persist() {
        lock.lock()
        persistLocked()
        lock.unlock()
    }

    // MARK: Private

    private struct TagFile: Codable {
        var version: Int
        var tags: [Tag]
        var assignments: [String: [UUID]]
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func normalizeName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(Self.maximumNameLength))
    }

    private func loadLocked() {
        writesAllowed = false
        do {
            if let raw = try? Data(contentsOf: fileURL),
               !StoreCipher.shared.isEncrypted(raw),
               FileManager.default.fileExists(atPath: encryptedMarkerURL.path) {
                NSLog("Cippenheimer: plaintext tags rejected after migration")
                return
            }
            let data = try StoreCipher.shared.readFile(at: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let file = try decoder.decode(TagFile.self, from: data)
            guard file.version == Self.currentVersion else {
                NSLog("Cippenheimer: unsupported metadata format version")
                return
            }
            writesAllowed = true

            _tags = file.tags
            var decoded: [UUID: Set<UUID>] = [:]
            for (key, value) in file.assignments {
                guard let itemID = UUID(uuidString: key) else { continue }
                decoded[itemID] = Set(value)
            }
            assignments = decoded
            normalizeLocked()
        } catch StoreCipherError.missingFile {
            _tags = []
            assignments = [:]
            writesAllowed = true
        } catch {
            NSLog("Cippenheimer: failed to load tags")
        }
    }

    private func normalizeLocked() {
        var seenIDs = Set<UUID>()
        var seenNames = Set<String>()
        _tags = _tags.filter { tag in
            let nameKey = tag.name.lowercased()
            guard seenIDs.insert(tag.id).inserted else { return false }
            guard seenNames.insert(nameKey).inserted else { return false }
            return true
        }

        let validTagIDs = Set(_tags.map(\.id))
        assignments = assignments.compactMapValues { tagIDs in
            let valid = tagIDs.intersection(validTagIDs)
            return valid.isEmpty ? nil : valid
        }
    }

    private func persistLocked() {
        guard writesAllowed else { return }
        do {
            try AppPaths.ensureDirectory(storageDirectory)
            var encodedAssignments: [String: [UUID]] = [:]
            for (itemID, tagIDs) in assignments {
                encodedAssignments[itemID.uuidString] = tagIDs.sorted {
                    $0.uuidString < $1.uuidString
                }
            }

            let file = TagFile(
                version: Self.currentVersion,
                tags: _tags,
                assignments: encodedAssignments
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            let data = try encoder.encode(file)
            try StoreCipher.shared.writeEncryptedFile(data: data, to: fileURL)
            try? Data("1".utf8).write(to: encryptedMarkerURL, options: .atomic)
        } catch {
            NSLog("Cippenheimer: failed to persist tags")
        }
    }

    private func notifyChange() {
        guard let onChange else { return }
        if Thread.isMainThread {
            onChange()
        } else {
            DispatchQueue.main.async {
                onChange()
            }
        }
    }
}

// MARK: - Smart filter model

/// A named, reusable clipboard query.
struct SmartFilter: Identifiable, Codable, Equatable, Hashable {
    let id: UUID
    var name: String
    var query: ClipboardQuery
    let createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        query: ClipboardQuery,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.query = query
        self.createdAt = createdAt
    }
}

// MARK: - Smart filter store

/// Persists named queries in `smart-filters.json`.
///
/// The format is a versioned envelope:
///
///     { "version": 1, "filters": [...] }
///
/// Names are unique (case-insensitive); a duplicate save receives a numeric
/// suffix such as "Work 2".
final class SmartFilterStore {
    static let fileName = "smart-filters.json"
    static let currentVersion = 1
    static let maximumNameLength = 60

    /// Called on the main thread after saved filters change.
    var onChange: (() -> Void)?

    let storageDirectory: URL

    private var _filters: [SmartFilter] = []
    private var writesAllowed = false
    private let lock = NSRecursiveLock()

    private var fileURL: URL {
        storageDirectory.appendingPathComponent(Self.fileName)
    }

    /// Written after the first encrypted persist; a plaintext file afterwards is
    /// a downgrade/tamper and is rejected (fail closed).
    private var encryptedMarkerURL: URL {
        storageDirectory.appendingPathComponent(".\(Self.fileName).encrypted")
    }

    // MARK: Lifecycle

    init(storageDirectory: URL = ClipboardStore.defaultDirectory) {
        self.storageDirectory = storageDirectory
        try? AppPaths.ensureDirectory(storageDirectory)
        lock.lock()
        loadLocked()
        lock.unlock()
    }

    convenience init(store: ClipboardStore) {
        self.init(storageDirectory: store.storageDirectory)
    }

    // MARK: Reads

    /// Saved filters in creation order.
    var filters: [SmartFilter] {
        lock.lock()
        defer { lock.unlock() }
        return _filters
    }

    func filter(withID id: UUID) -> SmartFilter? {
        lock.lock()
        defer { lock.unlock() }
        return _filters.first { $0.id == id }
    }

    // MARK: Mutations

    /// Saves a query under a unique name. Returns `nil` for an empty name.
    @discardableResult
    func save(name: String, query: ClipboardQuery) -> SmartFilter? {
        let normalized = normalizeName(name)
        guard !normalized.isEmpty else { return nil }

        lock.lock()
        guard writesAllowed else {
            lock.unlock()
            return nil
        }
        let uniqueName = uniqueNameLocked(normalized)
        let filter = SmartFilter(name: uniqueName, query: query)
        _filters.append(filter)
        persistLocked()
        lock.unlock()
        notifyChange()
        return filter
    }

    /// Renames a saved filter. Returns false for unknown identifiers, empty
    /// names or names used by another filter.
    @discardableResult
    func rename(id: UUID, to name: String) -> Bool {
        let normalized = normalizeName(name)
        guard !normalized.isEmpty else { return false }

        lock.lock()
        guard writesAllowed else {
            lock.unlock()
            return false
        }
        guard let index = _filters.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return false
        }
        guard !_filters.contains(where: {
            $0.id != id && $0.name.caseInsensitiveCompare(normalized) == .orderedSame
        }) else {
            lock.unlock()
            return false
        }

        let existing = _filters[index]
        _filters[index] = SmartFilter(
            id: existing.id,
            name: normalized,
            query: existing.query,
            createdAt: existing.createdAt
        )
        persistLocked()
        lock.unlock()
        notifyChange()
        return true
    }

    /// Replaces the stored query without changing the name.
    @discardableResult
    func updateQuery(id: UUID, query: ClipboardQuery) -> Bool {
        lock.lock()
        guard writesAllowed else {
            lock.unlock()
            return false
        }
        guard let index = _filters.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return false
        }
        let existing = _filters[index]
        guard existing.query != query else {
            lock.unlock()
            return true
        }
        _filters[index] = SmartFilter(
            id: existing.id,
            name: existing.name,
            query: query,
            createdAt: existing.createdAt
        )
        persistLocked()
        lock.unlock()
        notifyChange()
        return true
    }

    @discardableResult
    func delete(id: UUID) -> Bool {
        lock.lock()
        guard writesAllowed else {
            lock.unlock()
            return false
        }
        guard let index = _filters.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return false
        }
        _filters.remove(at: index)
        persistLocked()
        lock.unlock()
        notifyChange()
        return true
    }

    // MARK: Persistence

    func reload() {
        lock.lock()
        loadLocked()
        lock.unlock()
        notifyChange()
    }

    func persist() {
        lock.lock()
        persistLocked()
        lock.unlock()
    }

    // MARK: Private

    private struct FilterFile: Codable {
        var version: Int
        var filters: [SmartFilter]
    }

    private func normalizeName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(Self.maximumNameLength))
    }

    private func uniqueNameLocked(_ base: String) -> String {
        guard _filters.contains(where: {
            $0.name.caseInsensitiveCompare(base) == .orderedSame
        }) else {
            return base
        }

        var counter = 2
        while true {
            let candidate = "\(base) \(counter)"
            let exists = _filters.contains {
                $0.name.caseInsensitiveCompare(candidate) == .orderedSame
            }
            if !exists {
                return candidate
            }
            counter += 1
        }
    }

    private func loadLocked() {
        writesAllowed = false
        do {
            if let raw = try? Data(contentsOf: fileURL),
               !StoreCipher.shared.isEncrypted(raw),
               FileManager.default.fileExists(atPath: encryptedMarkerURL.path) {
                NSLog("Cippenheimer: plaintext smart filters rejected after migration")
                return
            }
            let data = try StoreCipher.shared.readFile(at: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let file = try decoder.decode(FilterFile.self, from: data)
            guard file.version == Self.currentVersion else {
                NSLog("Cippenheimer: unsupported metadata format version")
                return
            }
            writesAllowed = true
            _filters = file.filters
        } catch StoreCipherError.missingFile {
            _filters = []
            writesAllowed = true
        } catch {
            NSLog("Cippenheimer: failed to load smart filters")
        }
    }

    private func persistLocked() {
        guard writesAllowed else { return }
        do {
            try AppPaths.ensureDirectory(storageDirectory)
            let file = FilterFile(version: Self.currentVersion, filters: _filters)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            let data = try encoder.encode(file)
            try StoreCipher.shared.writeEncryptedFile(data: data, to: fileURL)
            try? Data("1".utf8).write(to: encryptedMarkerURL, options: .atomic)
        } catch {
            NSLog("Cippenheimer: failed to persist smart filters")
        }
    }

    private func notifyChange() {
        guard let onChange else { return }
        if Thread.isMainThread {
            onChange()
        } else {
            DispatchQueue.main.async {
                onChange()
            }
        }
    }
}

// MARK: - Tag chip

/// A compact colored capsule showing one tag.
final class TagChipView: NSStackView {
    var onRemove: ((Tag) -> Void)?

    private let dotView = NSView()
    private let label = NSTextField(labelWithString: "")
    private let removeButton = NSButton()
    private let removable: Bool
    private var currentTag: Tag

    init(tag: Tag, removable: Bool = true) {
        self.currentTag = tag
        self.removable = removable
        super.init(frame: .zero)

        orientation = .horizontal
        alignment = .centerY
        spacing = 5
        edgeInsets = NSEdgeInsets(
            top: 2,
            left: 7,
            bottom: 2,
            right: removable ? 3 : 7
        )
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true

        dotView.wantsLayer = true
        dotView.translatesAutoresizingMaskIntoConstraints = false
        dotView.widthAnchor.constraint(equalToConstant: 6).isActive = true
        dotView.heightAnchor.constraint(equalToConstant: 6).isActive = true
        dotView.layer?.cornerRadius = 3

        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        addArrangedSubview(dotView)
        addArrangedSubview(label)

        if removable {
            removeButton.image = DrawerTheme.symbol("xmark", size: 8, weight: .semibold)
            removeButton.isBordered = false
            removeButton.bezelStyle = .inline
            removeButton.imageScaling = .scaleProportionallyDown
            removeButton.contentTintColor = .secondaryLabelColor
            removeButton.target = self
            removeButton.action = #selector(removePressed)
            removeButton.toolTip = L10n.tr("Remove tag")
            removeButton.setAccessibilityLabel(L10n.tr("Remove tag"))
            removeButton.translatesAutoresizingMaskIntoConstraints = false
            removeButton.widthAnchor.constraint(equalToConstant: 14).isActive = true
            removeButton.heightAnchor.constraint(equalToConstant: 14).isActive = true
            addArrangedSubview(removeButton)
        }

        setAccessibilityRole(.group)
        configure(with: tag)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with tag: Tag) {
        self.currentTag = tag
        let color = HexColor.nsColor(tag.colorHex)
        label.stringValue = tag.name
        dotView.layer?.backgroundColor = color.cgColor
        layer?.backgroundColor = color.withAlphaComponent(0.18).cgColor
        setAccessibilityLabel(L10n.format("Tag: %@", tag.name))
        setAccessibilityHelp(
            L10n.tr("A tag assigned to this clipboard item.")
                + (removable ? " Use the remove button to unassign it." : "")
        )
    }

    @objc private func removePressed() {
        onRemove?(currentTag)
    }
}

// MARK: - Tag editor

/// A small view that creates tags and assigns them to one clipboard item.
///
/// Present it inside an `NSPopover` or a sheet. Give it an explicit width when
/// embedding it (280 points works well) so the tag chips and the new-tag row
/// have room. The view observes no store notifications by itself; call
/// `reload()` if tags change elsewhere.
final class TagEditorView: NSView {
    var onTagsChanged: (() -> Void)?

    var itemID: UUID {
        didSet { reload() }
    }

    let tagStore: TagStore

    private let rootStack = NSStackView()
    private let titleLabel = NSTextField(labelWithString: L10n.tr("Tags"))
    private let chipsStack = NSStackView()
    private let assignButton = NSButton()
    private let manageButton = NSButton()
    private let newTagField = NSTextField()
    private let colorWell = NSColorWell()
    private let addButton = NSButton()
    private let statusLabel = NSTextField(labelWithString: "")

    init(tagStore: TagStore, itemID: UUID) {
        self.tagStore = tagStore
        self.itemID = itemID
        super.init(frame: .zero)
        setup()
        reload()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func reload() {
        for view in chipsStack.arrangedSubviews {
            chipsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let assigned = tagStore.tags(for: itemID)
        if assigned.isEmpty {
            let empty = NSTextField(labelWithString: L10n.tr("No tags assigned"))
            empty.font = .systemFont(ofSize: 11)
            empty.textColor = .secondaryLabelColor
            chipsStack.addArrangedSubview(empty)
        } else {
            for tag in assigned {
                let chip = TagChipView(tag: tag, removable: true)
                chip.onRemove = { [weak self] removed in
                    guard let self else { return }
                    self.tagStore.unassign(removed.id, from: self.itemID)
                    self.statusLabel.stringValue = ""
                    self.statusLabel.isHidden = true
                    self.reload()
                    self.onTagsChanged?()
                }
                chipsStack.addArrangedSubview(chip)
            }
        }

        let unassignedCount = tagStore.tags.count - assigned.count
        assignButton.isEnabled = unassignedCount > 0
        assignButton.title = unassignedCount > 0 ? L10n.tr("Assign Tag…") : L10n.tr("All Tags Assigned")
        statusLabel.isHidden = statusLabel.stringValue.isEmpty
    }

    // MARK: Setup

    private func setup() {
        wantsLayer = true

        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 7
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rootStack)

        titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.setAccessibilityRole(.staticText)

        chipsStack.orientation = .horizontal
        chipsStack.alignment = .centerY
        chipsStack.spacing = 5

        assignButton.bezelStyle = .rounded
        assignButton.controlSize = .small
        assignButton.font = .systemFont(ofSize: 11)
        assignButton.target = self
        assignButton.action = #selector(assignPressed)
        assignButton.toolTip = L10n.tr("Assign one of the existing tags")
        assignButton.setAccessibilityLabel(L10n.tr("Assign existing tag"))
        assignButton.setAccessibilityHelp(L10n.tr("Shows the tags that are not assigned to this item yet."))

        manageButton.title = L10n.tr(L10nKey.manageTags)
        manageButton.bezelStyle = .rounded
        manageButton.controlSize = .small
        manageButton.font = .systemFont(ofSize: 11)
        manageButton.target = self
        manageButton.action = #selector(manageTagsPressed)
        manageButton.toolTip = L10n.tr(L10nKey.manageTagsSubtitle)
        manageButton.setAccessibilityLabel(L10n.tr(L10nKey.manageTags))

        newTagField.placeholderString = L10n.tr("New tag name")
        newTagField.font = .systemFont(ofSize: 11)
        newTagField.controlSize = .small
        newTagField.target = self
        newTagField.action = #selector(addTagPressed)
        newTagField.setAccessibilityLabel(L10n.tr("New tag name"))
        newTagField.setAccessibilityHelp(L10n.tr("Type a name and press Return or Add to create and assign a tag."))
        newTagField.translatesAutoresizingMaskIntoConstraints = false
        newTagField.widthAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true

        colorWell.color = HexColor.nsColor(Tag.defaultColorHex)
        colorWell.controlSize = .small
        colorWell.translatesAutoresizingMaskIntoConstraints = false
        colorWell.widthAnchor.constraint(equalToConstant: 34).isActive = true
        colorWell.heightAnchor.constraint(equalToConstant: 22).isActive = true
        colorWell.setAccessibilityLabel(L10n.tr("New tag color"))
        colorWell.setAccessibilityHelp(L10n.tr("Choose the color used by the new tag."))

        addButton.title = L10n.tr("Add")
        addButton.bezelStyle = .rounded
        addButton.controlSize = .small
        addButton.font = .systemFont(ofSize: 11)
        addButton.target = self
        addButton.action = #selector(addTagPressed)
        addButton.toolTip = L10n.tr("Create and assign a tag")
        addButton.setAccessibilityLabel(L10n.tr("Create and assign tag"))

        statusLabel.font = .systemFont(ofSize: 10)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 2
        statusLabel.isHidden = true

        let inputRow = NSStackView(views: [newTagField, colorWell, addButton])
        inputRow.orientation = .horizontal
        inputRow.alignment = .centerY
        inputRow.spacing = 6

        rootStack.addArrangedSubview(titleLabel)
        rootStack.addArrangedSubview(chipsStack)
        rootStack.addArrangedSubview(assignButton)
        rootStack.addArrangedSubview(manageButton)
        rootStack.addArrangedSubview(inputRow)
        rootStack.addArrangedSubview(statusLabel)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rootStack.topAnchor.constraint(equalTo: topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    // MARK: Actions

    @objc private func manageTagsPressed() {
        TagManagerWindowController.present(tagStore: tagStore)
    }

    @objc private func assignPressed() {
        let assigned = tagStore.tagIDs(for: itemID)
        let candidates = tagStore.tags.filter { !assigned.contains($0.id) }
        guard !candidates.isEmpty else {
            NSSound.beep()
            return
        }

        let menu = NSMenu()
        menu.autoenablesItems = false
        for tag in candidates {
            let item = NSMenuItem(
                title: tag.name,
                action: #selector(assignMenuAction(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = tag.id.uuidString
            item.image = DrawerTheme.dotImage(
                color: HexColor.nsColor(tag.colorHex),
                diameter: 9
            )
            menu.addItem(item)
        }
        _ = menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: assignButton.bounds.height + 2),
            in: assignButton
        )
    }

    @objc private func assignMenuAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let tagID = UUID(uuidString: raw) else {
            return
        }
        tagStore.assign(tagID, to: itemID)
        statusLabel.stringValue = ""
        statusLabel.isHidden = true
        reload()
        onTagsChanged?()
    }

    @objc private func addTagPressed() {
        let name = newTagField.stringValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            statusLabel.stringValue = L10n.tr("Enter a tag name first.")
            statusLabel.textColor = .systemRed
            statusLabel.isHidden = false
            NSSound.beep()
            return
        }

        // Reuse an existing tag when the name already exists.
        let existing = tagStore.tags.first {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }

        let tag: Tag?
        if let existing {
            tag = existing
        } else {
            tag = tagStore.createTag(
                name: name,
                colorHex: hexString(from: colorWell.color)
            )
        }

        guard let tag else {
            statusLabel.stringValue = L10n.tr("That tag could not be created.")
            statusLabel.textColor = .systemRed
            statusLabel.isHidden = false
            NSSound.beep()
            return
        }

        tagStore.assign(tag.id, to: itemID)
        newTagField.stringValue = ""
        statusLabel.stringValue = ""
        statusLabel.isHidden = true
        reload()
        onTagsChanged?()
        newTagField.window?.makeFirstResponder(newTagField)
    }

    private func hexString(from color: NSColor) -> String {
        guard let rgb = color.usingColorSpace(.sRGB) else {
            return Tag.defaultColorHex
        }
        let red = Int((rgb.redComponent * 255).rounded())
        let green = Int((rgb.greenComponent * 255).rounded())
        let blue = Int((rgb.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", red, green, blue)
    }
}

// MARK: - Smart filter popover

/// A small popover that asks for a name before saving the current query.
final class SmartFilterPopoverController: NSObject, NSPopoverDelegate {
    var onSave: ((String) -> Void)?
    var onCancel: (() -> Void)?

    private let popover = NSPopover()
    private let nameField = NSTextField()
    private var didCommit = false

    override init() {
        super.init()
        buildContent()
    }

    /// Presents the popover anchored to `view`.
    func present(
        relativeTo view: NSView,
        preferredEdge: NSRectEdge = .maxY,
        suggestedName: String = ""
    ) {
        guard view.window != nil else { return }
        didCommit = false
        nameField.stringValue = suggestedName

        if popover.isShown {
            didCommit = true
            popover.performClose(nil)
            didCommit = false
        }
        popover.show(
            relativeTo: view.bounds,
            of: view,
            preferredEdge: preferredEdge
        )
        nameField.window?.makeFirstResponder(nameField)
        nameField.selectText(nil)
    }

    func dismiss() {
        popover.performClose(nil)
    }

    private func buildContent() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 288, height: 112))

        let title = NSTextField(labelWithString: L10n.tr("Save Smart Filter"))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.frame = NSRect(x: 14, y: 80, width: 260, height: 18)
        title.setAccessibilityRole(.staticText)
        container.addSubview(title)

        nameField.frame = NSRect(x: 14, y: 50, width: 260, height: 24)
        nameField.placeholderString = L10n.tr("Filter name")
        nameField.font = .systemFont(ofSize: 12)
        nameField.target = self
        nameField.action = #selector(savePressed)
        nameField.setAccessibilityLabel(L10n.tr("Smart filter name"))
        nameField.setAccessibilityHelp(L10n.tr("Enter a name for the current filter combination."))
        container.addSubview(nameField)

        let cancel = NSButton(
            title: L10n.tr("Cancel"),
            target: self,
            action: #selector(cancelPressed)
        )
        cancel.bezelStyle = .rounded
        cancel.frame = NSRect(x: 14, y: 12, width: 84, height: 26)
        cancel.setAccessibilityLabel(L10n.tr("Cancel saving smart filter"))
        container.addSubview(cancel)

        let save = NSButton(
            title: L10n.tr("Save"),
            target: self,
            action: #selector(savePressed)
        )
        save.bezelStyle = .rounded
        save.keyEquivalent = "\r"
        save.frame = NSRect(x: 190, y: 12, width: 84, height: 26)
        save.setAccessibilityLabel(L10n.tr("Save smart filter"))
        container.addSubview(save)

        let controller = NSViewController()
        controller.view = container
        popover.contentViewController = controller
        popover.contentSize = container.frame.size
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
    }

    @objc private func savePressed() {
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            NSSound.beep()
            return
        }
        didCommit = true
        onSave?(name)
        popover.performClose(nil)
    }

    @objc private func cancelPressed() {
        popover.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        if !didCommit {
            onCancel?()
        }
        didCommit = false
    }
}

// MARK: - Smart filter bar

/// A compact popup plus save button for saved smart filters.
final class SmartFilterBarView: NSView {
    var onApplyFilter: ((SmartFilter) -> Void)?
    /// The closure receives the save button so callers can anchor a popover.
    var onSaveRequested: ((NSView) -> Void)?
    var onDeleteFilter: ((SmartFilter) -> Void)?

    let store: SmartFilterStore

    private let rootStack = NSStackView()
    private let popup = NSPopUpButton()
    private let saveButton = NSButton()

    init(store: SmartFilterStore) {
        self.store = store
        super.init(frame: .zero)
        setup()
        reload()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var saveAnchorView: NSView { saveButton }

    func reload() {
        let filters = store.filters

        popup.removeAllItems()
        popup.addItem(withTitle: L10n.tr("Smart Filters"))
        popup.item(at: 0)?.representedObject = nil

        if filters.isEmpty {
            popup.addItem(withTitle: L10n.tr("No Saved Filters"))
            popup.item(at: 1)?.isEnabled = false
        } else {
            for filter in filters {
                popup.addItem(withTitle: filter.name)
                popup.lastItem?.representedObject = filter.id.uuidString
                popup.lastItem?.toolTip = tooltip(for: filter.query)
            }

            popup.menu?.addItem(.separator())
            let deleteItem = NSMenuItem(
                title: L10n.tr("Delete Saved Filter"),
                action: nil,
                keyEquivalent: ""
            )
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            for filter in filters {
                let item = NSMenuItem(
                    title: filter.name,
                    action: #selector(deleteFilterAction(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = filter.id.uuidString
                submenu.addItem(item)
            }
            deleteItem.submenu = submenu
            popup.menu?.addItem(deleteItem)
        }

        popup.selectItem(at: 0)
        saveButton.isEnabled = true
    }

    private func setup() {
        rootStack.orientation = .horizontal
        rootStack.alignment = .centerY
        rootStack.spacing = 4
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rootStack)

        popup.controlSize = .small
        popup.font = .systemFont(ofSize: 11)
        popup.target = self
        popup.action = #selector(popupChanged)
        popup.toolTip = L10n.tr("Apply a saved smart filter")
        popup.setAccessibilityLabel(L10n.tr("Saved smart filters"))
        popup.setAccessibilityHelp(L10n.tr("Loads a saved combination of search, type, source, date and tag filters."))
        popup.translatesAutoresizingMaskIntoConstraints = false
        popup.widthAnchor.constraint(equalToConstant: 140).isActive = true
        popup.heightAnchor.constraint(equalToConstant: 24).isActive = true

        saveButton.image = DrawerTheme.symbol("bookmark", size: 12, weight: .regular)
        saveButton.isBordered = false
        saveButton.bezelStyle = .inline
        saveButton.imageScaling = .scaleProportionallyDown
        saveButton.contentTintColor = .secondaryLabelColor
        saveButton.target = self
        saveButton.action = #selector(savePressed)
        saveButton.toolTip = L10n.tr("Save current filters as a smart filter")
        saveButton.setAccessibilityLabel(L10n.tr("Save smart filter"))
        saveButton.setAccessibilityHelp(L10n.tr("Stores the current filter combination under a name."))
        saveButton.translatesAutoresizingMaskIntoConstraints = false
        saveButton.widthAnchor.constraint(equalToConstant: 22).isActive = true
        saveButton.heightAnchor.constraint(equalToConstant: 22).isActive = true

        rootStack.addArrangedSubview(popup)
        rootStack.addArrangedSubview(saveButton)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            rootStack.topAnchor.constraint(equalTo: topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @objc private func popupChanged() {
        guard let raw = popup.selectedItem?.representedObject as? String,
              let id = UUID(uuidString: raw),
              let filter = store.filter(withID: id) else {
            popup.selectItem(at: 0)
            return
        }
        onApplyFilter?(filter)
    }

    @objc private func savePressed() {
        onSaveRequested?(saveButton)
    }

    @objc private func deleteFilterAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let id = UUID(uuidString: raw),
              let filter = store.filter(withID: id) else {
            return
        }
        store.delete(id: id)
        reload()
        onDeleteFilter?(filter)
    }

    private func tooltip(for query: ClipboardQuery) -> String {
        var parts: [String] = []
        let typeNames = query.types.filter { $0 != .all }.map(\.displayName).sorted()
        if !typeNames.isEmpty {
            parts.append(typeNames.joined(separator: ", "))
        }
        if !query.sourceBundleIDs.isEmpty {
            parts.append("\(query.sourceBundleIDs.count) source app(s)")
        }
        if query.datePreset != .any {
            parts.append(query.datePreset.displayName)
        }
        if !query.tagIDs.isEmpty {
            parts.append("\(query.tagIDs.count) tag(s)")
        }
        if !query.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("\u{201C}\(query.searchText)\u{201D}")
        }
        return parts.isEmpty ? L10n.tr("No content filters") : parts.joined(separator: " · ")
    }
}

// MARK: - Custom date popover

/// A compact popover with From/To date pickers for a custom range.
final class CustomDateRangePopoverController: NSObject, NSPopoverDelegate {
    var onApply: ((Date, Date) -> Void)?
    var onCancel: (() -> Void)?

    private let popover = NSPopover()
    private let startPicker = NSDatePicker()
    private let endPicker = NSDatePicker()
    private var didCommit = false

    override init() {
        super.init()
        buildContent()
    }

    func present(
        relativeTo view: NSView,
        preferredEdge: NSRectEdge = .maxY,
        start: Date?,
        end: Date?
    ) {
        guard view.window != nil else { return }
        didCommit = false

        let calendar = Calendar.current
        let defaultStart = calendar.date(byAdding: .day, value: -30, to: Date()) ?? Date()
        startPicker.dateValue = start ?? defaultStart
        endPicker.dateValue = end ?? Date()

        if popover.isShown {
            didCommit = true
            popover.performClose(nil)
            didCommit = false
        }
        popover.show(
            relativeTo: view.bounds,
            of: view,
            preferredEdge: preferredEdge
        )
        startPicker.window?.makeFirstResponder(startPicker)
    }

    func dismiss() {
        popover.performClose(nil)
    }

    private func buildContent() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 304, height: 150))

        let title = NSTextField(labelWithString: L10n.tr("Custom Date Range"))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.frame = NSRect(x: 14, y: 120, width: 260, height: 18)
        title.setAccessibilityRole(.staticText)
        container.addSubview(title)

        let fromLabel = NSTextField(labelWithString: L10n.tr("From"))
        fromLabel.font = .systemFont(ofSize: 11)
        fromLabel.textColor = .secondaryLabelColor
        fromLabel.frame = NSRect(x: 14, y: 92, width: 40, height: 18)
        container.addSubview(fromLabel)

        startPicker.frame = NSRect(x: 58, y: 88, width: 232, height: 24)
        configure(picker: startPicker, label: L10n.tr("Start date"))
        container.addSubview(startPicker)

        let toLabel = NSTextField(labelWithString: "To")
        toLabel.font = .systemFont(ofSize: 11)
        toLabel.textColor = .secondaryLabelColor
        toLabel.frame = NSRect(x: 14, y: 60, width: 40, height: 18)
        container.addSubview(toLabel)

        endPicker.frame = NSRect(x: 58, y: 56, width: 232, height: 24)
        configure(picker: endPicker, label: L10n.tr("End date"))
        container.addSubview(endPicker)

        let cancel = NSButton(
            title: L10n.tr("Cancel"),
            target: self,
            action: #selector(cancelPressed)
        )
        cancel.bezelStyle = .rounded
        cancel.frame = NSRect(x: 14, y: 12, width: 84, height: 26)
        cancel.setAccessibilityLabel(L10n.tr("Cancel custom date range"))
        container.addSubview(cancel)

        let apply = NSButton(
            title: L10n.tr("Apply"),
            target: self,
            action: #selector(applyPressed)
        )
        apply.bezelStyle = .rounded
        apply.keyEquivalent = "\r"
        apply.frame = NSRect(x: 206, y: 12, width: 84, height: 26)
        apply.setAccessibilityLabel(L10n.tr("Apply custom date range"))
        container.addSubview(apply)

        let controller = NSViewController()
        controller.view = container
        popover.contentViewController = controller
        popover.contentSize = container.frame.size
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
    }

    private func configure(picker: NSDatePicker, label: String) {
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = [.yearMonthDay]
        picker.controlSize = .small
        picker.font = .systemFont(ofSize: 11)
        picker.setAccessibilityLabel(label)
    }

    @objc private func applyPressed() {
        var start = startPicker.dateValue
        var end = endPicker.dateValue
        if start > end {
            swap(&start, &end)
        }
        didCommit = true
        onApply?(start, end)
        popover.performClose(nil)
    }

    @objc private func cancelPressed() {
        popover.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        if !didCommit {
            onCancel?()
        }
        didCommit = false
    }
}

// MARK: - Clipboard filter bar

/// A self-contained filter row for the clipboard drawer.
///
/// Controls, left to right: content type, source application, date range, tags,
/// saved smart filters, and a clear-filters button. The view is intentionally
/// compact (28 point intrinsic height) so it can sit directly below the drawer's
/// search row.
final class ClipboardFilterBarView: NSView {
    /// Fires whenever a user changes the query. Programmatic `query` assignment
    /// does not fire it.
    var onQueryChanged: ((ClipboardQuery) -> Void)?
    var onSmartFilterApplied: ((SmartFilter) -> Void)?
    var onSmartFilterSaved: ((SmartFilter) -> Void)?
    var onSmartFilterDeleted: ((SmartFilter) -> Void)?
    /// Called when the user chooses "Manage Tags…" in the tag menu.
    var onRequestTagManager: (() -> Void)?

    let tagStore: TagStore?
    let smartFilterStore: SmartFilterStore?

    private let stack = NSStackView()
    private let typePopup = NSPopUpButton()
    private let sourcePopup = NSPopUpButton()
    private let datePopup = NSPopUpButton()
    private let tagsButton = NSButton()
    private let clearButton = NSButton()

    private var smartFilterBar: SmartFilterBarView?
    private var tagMenu: NSMenu?

    private var sourceFacets: [SourceAppFacet] = []
    private var availableTags: [Tag] = []

    private var _query = ClipboardQuery()
    private var lastEmittedQuery = ClipboardQuery()
    private var isSyncing = false

    private lazy var saveFilterPopover = SmartFilterPopoverController()
    private lazy var datePopover = CustomDateRangePopoverController()

    // MARK: Lifecycle

    init(tagStore: TagStore? = nil, smartFilterStore: SmartFilterStore? = nil) {
        self.tagStore = tagStore
        self.smartFilterStore = smartFilterStore
        super.init(frame: .zero)

        if let smartFilterStore {
            smartFilterBar = SmartFilterBarView(store: smartFilterStore)
        }
        availableTags = tagStore?.tags ?? []
        setup()
        syncControls()
    }

    /// Creates stores bound to a clipboard store's storage directory.
    convenience init(store: ClipboardStore) {
        self.init(
            tagStore: TagStore(storageDirectory: store.storageDirectory),
            smartFilterStore: SmartFilterStore(storageDirectory: store.storageDirectory)
        )
    }

    convenience init(storageDirectory: URL) {
        self.init(
            tagStore: TagStore(storageDirectory: storageDirectory),
            smartFilterStore: SmartFilterStore(storageDirectory: storageDirectory)
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: Public API

    /// Current query. Assigning a new value updates the controls without calling
    /// `onQueryChanged`.
    var query: ClipboardQuery {
        get { _query }
        set {
            guard _query != newValue else { return }
            var previousControls = _query
            previousControls.searchText = newValue.searchText
            _query = newValue
            lastEmittedQuery = newValue
            if previousControls != newValue { syncControls() }
        }
    }

    /// Refreshes only the pinboard constraint. The drawer already handles tab
    /// changes, so this deliberately does not emit `onQueryChanged`.
    func setPinboardID(_ pinboardID: UUID?) {
        guard _query.pinboardID != pinboardID else { return }
        _query.pinboardID = pinboardID
        lastEmittedQuery.pinboardID = pinboardID
    }

    /// Supplies the item and tag facets used by the source-application and tag
    /// menus. Call again after captures, deletions or tag edits.
    func configure(items: [ClipboardItem], tags: [Tag]? = nil) {
        sourceFacets = ClipboardFilterEngine.availableSourceApps(for: items)
        if let tags {
            availableTags = tags
        } else if let tagStore {
            availableTags = tagStore.tags
        } else {
            availableTags = []
        }
        smartFilterBar?.reload()
        syncControls()
    }

    /// Resets the content filters. Search text and the active pinboard are kept;
    /// set `includingSearchText` to clear the search term as well.
    func clearFilters(includingSearchText: Bool = false) {
        _query.types = []
        _query.sourceBundleIDs = []
        _query.datePreset = .any
        _query.customStartDate = nil
        _query.customEndDate = nil
        _query.tagIDs = []
        if includingSearchText {
            _query.searchText = ""
        }
        syncControls()
        emitQueryIfChanged()
    }

    /// Reloads the saved smart-filter list from disk.
    func reloadSmartFilters() {
        smartFilterBar?.reload()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 28)
    }

    // MARK: Setup

    private func setup() {
        wantsLayer = true

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fill
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        addSubview(stack)

        configureContentTypePopup()
        configureSourcePopup()
        configureDatePopup()
        configureTagsButton()
        configureClearButton()

        stack.addArrangedSubview(typePopup)
        stack.addArrangedSubview(sourcePopup)
        stack.addArrangedSubview(datePopup)
        stack.addArrangedSubview(tagsButton)

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(spacer)

        if let smartFilterBar {
            smartFilterBar.onApplyFilter = { [weak self] filter in
                self?.applySmartFilter(filter)
            }
            smartFilterBar.onSaveRequested = { [weak self] anchor in
                self?.presentSaveFilterPopover(anchor: anchor)
            }
            smartFilterBar.onDeleteFilter = { [weak self] filter in
                self?.onSmartFilterDeleted?(filter)
            }
            stack.addArrangedSubview(smartFilterBar)
        }

        stack.addArrangedSubview(clearButton)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
        ])

        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.tr("Clipboard filters"))
        setAccessibilityHelp(L10n.tr("Filter clipboard history by type, source application, date and tags."))
    }

    private func configureContentTypePopup() {
        typePopup.controlSize = .small
        typePopup.font = .systemFont(ofSize: 11)
        typePopup.target = self
        typePopup.action = #selector(typeChanged)
        typePopup.toolTip = L10n.tr("Filter by content type")
        typePopup.setAccessibilityLabel(L10n.tr("Content type filter"))
        typePopup.setAccessibilityHelp(L10n.tr("Shows only one kind of clipboard item."))
        typePopup.translatesAutoresizingMaskIntoConstraints = false
        typePopup.widthAnchor.constraint(equalToConstant: 108).isActive = true
        typePopup.heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    private func configureSourcePopup() {
        sourcePopup.controlSize = .small
        sourcePopup.font = .systemFont(ofSize: 11)
        sourcePopup.target = self
        sourcePopup.action = #selector(sourceChanged)
        sourcePopup.toolTip = L10n.tr("Filter by source application")
        sourcePopup.setAccessibilityLabel(L10n.tr("Source application filter"))
        sourcePopup.setAccessibilityHelp(L10n.tr("Shows only items copied from the chosen application."))
        sourcePopup.translatesAutoresizingMaskIntoConstraints = false
        sourcePopup.widthAnchor.constraint(equalToConstant: 128).isActive = true
        sourcePopup.heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    private func configureDatePopup() {
        datePopup.controlSize = .small
        datePopup.font = .systemFont(ofSize: 11)
        datePopup.target = self
        datePopup.action = #selector(dateChanged)
        datePopup.toolTip = L10n.tr("Filter by capture date")
        datePopup.setAccessibilityLabel(L10n.tr("Date range filter"))
        datePopup.setAccessibilityHelp(L10n.tr("Shows items captured during the selected period."))
        datePopup.translatesAutoresizingMaskIntoConstraints = false
        datePopup.widthAnchor.constraint(equalToConstant: 104).isActive = true
        datePopup.heightAnchor.constraint(equalToConstant: 24).isActive = true

        for preset in DateRangePreset.allCases {
            datePopup.addItem(withTitle: preset.displayName)
            datePopup.lastItem?.representedObject = preset.rawValue
        }
    }

    private func configureTagsButton() {
        tagsButton.title = L10n.tr("Tags")
        tagsButton.image = DrawerTheme.symbol("tag", size: 11, weight: .regular)
        tagsButton.imagePosition = .imageLeading
        tagsButton.bezelStyle = .rounded
        tagsButton.controlSize = .small
        tagsButton.font = .systemFont(ofSize: 11)
        tagsButton.target = self
        tagsButton.action = #selector(tagsPressed)
        tagsButton.toolTip = L10n.tr("Filter by tag")
        tagsButton.setAccessibilityLabel(L10n.tr("Tag filter"))
        tagsButton.setAccessibilityHelp(L10n.tr("Choose one or more tags; items carrying any selected tag are shown."))
        tagsButton.translatesAutoresizingMaskIntoConstraints = false
        tagsButton.widthAnchor.constraint(equalToConstant: 78).isActive = true
        tagsButton.heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    private func configureClearButton() {
        clearButton.image = DrawerTheme.symbol("xmark.circle", size: 12, weight: .regular)
        clearButton.isBordered = false
        clearButton.bezelStyle = .inline
        clearButton.imageScaling = .scaleProportionallyDown
        clearButton.contentTintColor = .secondaryLabelColor
        clearButton.target = self
        clearButton.action = #selector(clearPressed)
        clearButton.toolTip = L10n.tr("Clear filters")
        clearButton.setAccessibilityLabel(L10n.tr("Clear filters"))
        clearButton.setAccessibilityHelp(L10n.tr("Resets type, source application, date and tag filters."))
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.widthAnchor.constraint(equalToConstant: 24).isActive = true
        clearButton.heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    // MARK: Synchronization

    private func syncControls() {
        isSyncing = true
        defer { isSyncing = false }

        rebuildTypeMenu()
        rebuildSourceMenu()
        selectDatePopup()
        rebuildTagMenu()
        updateTagsButton()
        clearButton.isEnabled = !_query.types.isEmpty
            || !_query.sourceBundleIDs.isEmpty
            || _query.datePreset != .any
            || !_query.tagIDs.isEmpty
    }

    private func rebuildTypeMenu() {
        typePopup.removeAllItems()
        for filter in ContentTypeFilter.allCases {
            typePopup.addItem(withTitle: filter.displayName)
            typePopup.lastItem?.representedObject = filter.rawValue
        }

        let specific = _query.types.filter { $0 != .all }
        if specific.count > 1 {
            typePopup.addItem(withTitle: L10n.tr("Multiple Types"))
            typePopup.lastItem?.representedObject = nil
            typePopup.lastItem?.isEnabled = false
            typePopup.selectItem(at: typePopup.numberOfItems - 1)
        } else if let filter = specific.first {
            if let item = typePopup.itemArray.first(where: {
                ($0.representedObject as? String) == filter.rawValue
            }) {
                typePopup.select(item)
            } else {
                typePopup.selectItem(at: 0)
            }
        } else {
            typePopup.selectItem(at: 0)
        }
    }

    private func rebuildSourceMenu() {
        sourcePopup.removeAllItems()
        sourcePopup.addItem(withTitle: L10n.tr("All Apps"))
        sourcePopup.item(at: 0)?.representedObject = nil

        let facets = sourceFacets
        for facet in facets {
            let title = facet.bundleID.isEmpty
                ? L10n.format("Unknown App (%d)", facet.count)
                : "\(facet.name) (\(facet.count))"
            sourcePopup.addItem(withTitle: title)
            sourcePopup.lastItem?.representedObject = facet.bundleID
        }

        // Preserve selections for bundle identifiers that are not in the
        // currently visible item list.
        let knownKeys = Set(facets.map(\.bundleID))
        for key in _query.sourceBundleIDs where !knownKeys.contains(key) {
            sourcePopup.addItem(withTitle: key.isEmpty ? L10n.tr("Unknown App") : key)
            sourcePopup.lastItem?.representedObject = key
        }

        let selected = _query.sourceBundleIDs
        if selected.isEmpty {
            sourcePopup.selectItem(at: 0)
        } else if selected.count == 1,
                  let key = selected.first,
                  let item = sourcePopup.itemArray.first(where: {
                      ($0.representedObject as? String) == key
                  }) {
            sourcePopup.select(item)
        } else {
            sourcePopup.addItem(withTitle: L10n.format("Multiple Apps (%d)", selected.count))
            sourcePopup.lastItem?.representedObject = nil
            sourcePopup.lastItem?.isEnabled = false
            sourcePopup.selectItem(at: sourcePopup.numberOfItems - 1)
        }
    }

    private func selectDatePopup() {
        if let item = datePopup.itemArray.first(where: {
            ($0.representedObject as? String) == _query.datePreset.rawValue
        }) {
            datePopup.select(item)
        } else {
            datePopup.selectItem(at: 0)
        }
    }

    private func rebuildTagMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false

        if availableTags.isEmpty {
            let empty = NSMenuItem(
                title: L10n.tr("No Tags Yet"),
                action: nil,
                keyEquivalent: ""
            )
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for tag in availableTags {
                let item = NSMenuItem(
                    title: tag.name,
                    action: #selector(toggleTagAction(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = tag.id.uuidString
                item.state = _query.tagIDs.contains(tag.id) ? .on : .off
                item.image = DrawerTheme.dotImage(
                    color: HexColor.nsColor(tag.colorHex),
                    diameter: 9
                )
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        let manage = NSMenuItem(
            title: L10n.tr("Manage Tags…"),
            action: #selector(manageTagsAction),
            keyEquivalent: ""
        )
        manage.target = self
        manage.isEnabled = onRequestTagManager != nil
        menu.addItem(manage)

        tagMenu = menu
    }

    private func updateTagsButton() {
        let count = _query.tagIDs.count
        tagsButton.title = count == 0 ? L10n.tr("Tags") : L10n.format("Tags (%d)", count)
        tagsButton.imagePosition = .imageLeading
    }

    // MARK: Actions

    @objc private func typeChanged() {
        guard let raw = typePopup.selectedItem?.representedObject as? String,
              let filter = ContentTypeFilter(rawValue: raw) else {
            return
        }
        if filter == .all {
            _query.types = []
        } else {
            _query.types = [filter]
        }
        syncControls()
        emitQueryIfChanged()
    }

    @objc private func sourceChanged() {
        if let key = sourcePopup.selectedItem?.representedObject as? String {
            _query.sourceBundleIDs = [key]
        } else {
            _query.sourceBundleIDs = []
        }
        syncControls()
        emitQueryIfChanged()
    }

    @objc private func dateChanged() {
        guard let raw = datePopup.selectedItem?.representedObject as? String,
              let preset = DateRangePreset(rawValue: raw) else {
            return
        }

        if preset == .custom {
            presentDatePopover()
            return
        }

        _query.datePreset = preset
        _query.customStartDate = nil
        _query.customEndDate = nil
        syncControls()
        emitQueryIfChanged()
    }

    @objc private func tagsPressed() {
        rebuildTagMenu()
        guard let tagMenu else { return }
        _ = tagMenu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: tagsButton.bounds.height + 2),
            in: tagsButton
        )
    }

    @objc private func toggleTagAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let tagID = UUID(uuidString: raw) else {
            return
        }
        if _query.tagIDs.contains(tagID) {
            _query.tagIDs.remove(tagID)
        } else {
            _query.tagIDs.insert(tagID)
        }
        syncControls()
        emitQueryIfChanged()
    }

    @objc private func manageTagsAction() {
        onRequestTagManager?()
    }

    @objc private func clearPressed() {
        clearFilters()
    }

    // MARK: Date popover

    private func presentDatePopover() {
        let calendar = Calendar.current
        let defaultStart = calendar.date(byAdding: .day, value: -30, to: Date()) ?? Date()
        let start = _query.customStartDate ?? defaultStart
        let end = _query.customEndDate ?? Date()

        // Restore the popup to the previous preset while the popover is open.
        selectDatePopup()

        datePopover.onApply = { [weak self] start, end in
            guard let self else { return }
            self._query.datePreset = .custom
            self._query.customStartDate = start
            self._query.customEndDate = end
            self.syncControls()
            self.emitQueryIfChanged()
        }
        datePopover.onCancel = { [weak self] in
            self?.syncControls()
        }
        datePopover.present(
            relativeTo: datePopup,
            preferredEdge: .maxY,
            start: start,
            end: end
        )
    }

    // MARK: Smart filters

    private func applySmartFilter(_ filter: SmartFilter) {
        _query = filter.query
        lastEmittedQuery = filter.query
        syncControls()
        onQueryChanged?(filter.query)
        onSmartFilterApplied?(filter)
    }

    private func presentSaveFilterPopover(anchor: NSView) {
        guard smartFilterStore != nil else { return }

        saveFilterPopover.onSave = { [weak self] name in
            guard let self,
                  let filter = self.smartFilterStore?.save(
                      name: name,
                      query: self._query
                  ) else {
                return
            }
            self.smartFilterBar?.reload()
            self.onSmartFilterSaved?(filter)
        }
        saveFilterPopover.present(
            relativeTo: anchor,
            preferredEdge: .maxY,
            suggestedName: defaultSmartFilterName()
        )
    }

    private func defaultSmartFilterName() -> String {
        let search = _query.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !search.isEmpty {
            return String(search.prefix(60))
        }

        let typeNames = _query.types.filter { $0 != .all }.map(\.displayName).sorted()
        if let first = typeNames.first {
            return "\(first) Items"
        }

        if let tagStore,
           let firstTagID = _query.tagIDs.first,
           let tag = tagStore.tag(withID: firstTagID) {
            return tag.name
        }

        return L10n.tr("Smart Filter")
    }

    private func emitQueryIfChanged() {
        guard !isSyncing else { return }
        guard _query != lastEmittedQuery else { return }
        lastEmittedQuery = _query
        onQueryChanged?(_query)
    }
}
