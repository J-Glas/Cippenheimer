import AppKit
import Foundation
import Testing
@testable import Cippenheimer

@MainActor
@Suite("Tags and smart filters", .serialized)
struct TagsAndFilterTests {
    private func seededStore() throws -> (store: ClipboardStore, directory: URL, items: [ClipboardItem]) {
        let directory = try makeTemporaryDirectory()
        let items = [
            ClipboardItem(kind: .text, text: "Quarterly report", sourceBundleID: "com.apple.Notes", sourceAppName: "Notes", contentHash: "tag-h1"),
            ClipboardItem(kind: .url, urlString: "https://example.com/docs", urlTitle: "Docs", sourceBundleID: "com.apple.Safari", sourceAppName: "Safari", contentHash: "tag-h2"),
            ClipboardItem(kind: .color, colorHex: "#12AB34", sourceBundleID: "com.apple.dt.Xcode", sourceAppName: "Xcode", contentHash: "tag-h3")
        ]
        let store = try makeStore(directory: directory, items: items)
        return (store, directory, items)
    }

    @Test func unreadableMetadataIsPreservedUntilReloadSucceeds() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        configureTestCipher()
        let tags = TagStore(storageDirectory: directory)
        let filters = SmartFilterStore(storageDirectory: directory)
        let tag = try #require(tags.createTag(name: "Keep"))
        let filter = try #require(filters.save(name: "Keep", query: ClipboardQuery()))
        let damaged = Data("invalid archive".utf8)
        let tagsURL = directory.appendingPathComponent(TagStore.fileName)
        let filtersURL = directory.appendingPathComponent(SmartFilterStore.fileName)
        let originalTags = try Data(contentsOf: tagsURL)
        let originalFilters = try Data(contentsOf: filtersURL)
        for url in [tagsURL, filtersURL] { try damaged.write(to: url) }

        tags.reload()
        filters.reload()
        #expect(tags.tag(withID: tag.id) != nil)
        #expect(filters.filter(withID: filter.id) != nil)
        #expect(!tags.deleteTag(id: tag.id))
        #expect(!filters.delete(id: filter.id))
        tags.persist()
        filters.persist()
        for url in [tagsURL, filtersURL] { #expect(try Data(contentsOf: url) == damaged) }

        try originalTags.write(to: tagsURL)
        try originalFilters.write(to: filtersURL)
        tags.reload()
        filters.reload()
        #expect(tags.deleteTag(id: tag.id))
        #expect(filters.delete(id: filter.id))
    }

    @Test func tagLifecycleAndFiltering() throws {
        let (store, directory, items) = try seededStore()
        defer { removeTemporaryDirectory(directory) }

        let tagStore = TagStore(storageDirectory: directory)
        let tag = try #require(tagStore.createTag(name: "Important", colorHex: "#FF6B6B"))
        tagStore.assign(tag.id, to: items[0].id)
        #expect(tagStore.tags(for: items[0].id).map(\.id) == [tag.id])

        var query = ClipboardQuery()
        query.tagIDs = [tag.id]
        let filtered = ClipboardFilterEngine.filter(items: store.items, query: query, tags: tagStore)
        #expect(filtered.map(\.id) == [items[0].id])

        let reloaded = TagStore(storageDirectory: directory)
        #expect(reloaded.tags.contains { $0.id == tag.id })
        #expect(reloaded.tags(for: items[0].id).contains { $0.id == tag.id })
        let tagData = try Data(contentsOf: directory.appendingPathComponent("tags.json"))
        #expect(StoreCipher.shared.isEncrypted(tagData))
        #expect(reloaded.deleteTag(id: tag.id))
    }

    @Test func smartFiltersPersist() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        configureTestCipher()

        var query = ClipboardQuery()
        query.searchText = "report"
        query.types = [.text]
        let store = SmartFilterStore(storageDirectory: directory)
        let filter = try #require(store.save(name: "Reports", query: query))
        #expect(store.filters.count == 1)

        let reloaded = SmartFilterStore(storageDirectory: directory)
        #expect(reloaded.filters.first?.id == filter.id)
        #expect(reloaded.filters.first?.query.types == [.text])
        let filterData = try Data(contentsOf: directory.appendingPathComponent("smart-filters.json"))
        #expect(StoreCipher.shared.isEncrypted(filterData))
        #expect(reloaded.delete(id: filter.id))
    }

    @Test func filterEngineAppliesTypesSourcesAndDates() throws {
        let now = Date()
        let old = now.addingTimeInterval(-20 * 86_400)
        let items = [
            ClipboardItem(kind: .text, text: "recent text", sourceBundleID: "app.a", sourceAppName: "App A", contentHash: "f1", createdAt: now),
            ClipboardItem(kind: .url, urlString: "https://example.com", sourceBundleID: "app.b", sourceAppName: "App B", contentHash: "f2", createdAt: now),
            ClipboardItem(kind: .text, text: "old text", sourceBundleID: "app.a", sourceAppName: "App A", contentHash: "f3", createdAt: old)
        ]

        var query = ClipboardQuery()
        query.types = [.link]
        #expect(ClipboardFilterEngine.filter(items: items, query: query, tags: nil).map(\.contentHash) == ["f2"])

        query = ClipboardQuery()
        query.sourceBundleIDs = ["app.a"]
        #expect(Set(ClipboardFilterEngine.filter(items: items, query: query, tags: nil).map(\.contentHash)) == ["f1", "f3"])

        query = ClipboardQuery()
        query.datePreset = .last7Days
        #expect(Set(ClipboardFilterEngine.filter(items: items, query: query, tags: nil).map(\.contentHash)) == ["f1", "f2"])

        query = ClipboardQuery()
        query.searchText = "recent"
        #expect(ClipboardFilterEngine.filter(items: items, query: query, tags: nil).map(\.contentHash) == ["f1"])
    }
}

@MainActor
@Suite("Encryption migration", .serialized)
struct EncryptionMigrationTests {
    @Test func legacyPlaintextFilesAreMigrated() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        configureTestCipher()

        let item = ClipboardItem(
            kind: .text,
            text: "legacy item",
            sourceAppName: "Tests",
            contentHash: "legacy-hash"
        )
        let board = Pinboard(name: "Legacy Board", colorHex: "#112233")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([item]).write(
            to: directory.appendingPathComponent("items.json"),
            options: .atomic
        )
        try encoder.encode([board]).write(
            to: directory.appendingPathComponent("pinboards.json"),
            options: .atomic
        )

        let report = StoreCipher.shared.migrateStore(at: directory)
        #expect(report.encryptedCount == 2)
        #expect(report.hasFailures == false)
        #expect(StoreCipher.shared.isEncryptedFile(
            at: directory.appendingPathComponent("items.json")
        ))
        #expect(StoreCipher.shared.isEncryptedFile(
            at: directory.appendingPathComponent("pinboards.json")
        ))

        let store = ClipboardStore(storageDirectory: directory)
        #expect(store.items.map(\.contentHash) == ["legacy-hash"])
        #expect(store.pinboards.map(\.id) == [board.id])
    }
}

@Suite("Retention", .serialized)
struct RetentionTests {
    @Test func invalidPersistedIntervalFallsBackToNever() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: RetentionManager.defaultsKey)
        defer {
            if let previous {
                defaults.set(previous, forKey: RetentionManager.defaultsKey)
            } else {
                defaults.removeObject(forKey: RetentionManager.defaultsKey)
            }
        }

        defaults.set("unsupported-interval", forKey: RetentionManager.defaultsKey)
        let manager = RetentionManager(store: store)
        #expect(manager.interval == .never)
    }

    @Test func intervalCutoffsAndCleanup() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let oldDate = Date().addingTimeInterval(-2 * 86_400)
        let recentDate = Date()
        let old = ClipboardItem(kind: .text, text: "old", contentHash: "ret-old", createdAt: oldDate)
        let recent = ClipboardItem(kind: .text, text: "recent", contentHash: "ret-new", createdAt: recentDate)
        let pinned = ClipboardItem(kind: .text, text: "pinned", contentHash: "ret-pinned", createdAt: oldDate)
        let store = try makeStore(directory: directory, items: [old, recent, pinned])
        let board = store.addPinboard(name: "Keep")
        store.setPinned(true, itemID: pinned.id, pinboardID: board.id)

        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: RetentionManager.defaultsKey)
        defer {
            if let previous {
                defaults.set(previous, forKey: RetentionManager.defaultsKey)
            } else {
                defaults.removeObject(forKey: RetentionManager.defaultsKey)
            }
        }

        let manager = RetentionManager(store: store)
        manager.interval = .daily
        #expect(manager.interval == .daily)
        #expect(RetentionInterval.daily.cutoffDate() != nil)
        #expect(RetentionInterval.never.cutoffDate() == nil)

        let removed = onMain { manager.applyNow() }
        #expect(removed >= 1)
        #expect(!store.items.contains { $0.contentHash == "ret-old" })
        #expect(store.items.contains { $0.contentHash == "ret-new" })
        #expect(store.items.contains { $0.contentHash == "ret-pinned" })
    }
}

@MainActor
@Suite("Selection and hotkeys", .serialized)
struct SelectionAndHotkeyTests {
    @Test func multiSelectionSemantics() {
        let coordinator = MultiSelectionCoordinator()
        let a = UUID()
        let b = UUID()
        let c = UUID()

        coordinator.handleClick(itemID: a, visibleIDs: [a, b, c], modifiers: [])
        #expect(coordinator.selectedIDs == [a])

        coordinator.handleClick(itemID: b, visibleIDs: [a, b, c], modifiers: .command)
        #expect(coordinator.selectedIDs == [a, b])

        coordinator.handleClick(itemID: c, visibleIDs: [a, b, c], modifiers: .shift)
        #expect(coordinator.selectedIDs == [b, c])

        coordinator.selectAll(visibleIDs: [a, b, c])
        #expect(coordinator.selectedCount == 3)

        coordinator.prune(to: [a])
        #expect(coordinator.selectedIDs == [a])

        coordinator.clear()
        #expect(coordinator.isEmpty)
    }

    @Test func hotkeyConfigurationPersists() {
        let defaults = UserDefaults.standard
        let previous = defaults.data(forKey: HotkeyConfiguration.defaultsKey)
        defer {
            if let previous {
                defaults.set(previous, forKey: HotkeyConfiguration.defaultsKey)
            } else {
                defaults.removeObject(forKey: HotkeyConfiguration.defaultsKey)
            }
        }

        let custom = HotkeyConfiguration(keyCode: 9, carbonModifiers: 256, keyName: "V")
        #expect(custom.isValid)
        custom.save()
        let loaded = HotkeyConfiguration.load()
        #expect(loaded == custom)
        #expect(!loaded.displayString.isEmpty)
    }

    @Test func invalidPersistedHotkeyDataFallsBackToDefault() throws {
        let suiteName = "CippenheimerTests.Hotkey.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(Data("not a hotkey".utf8), forKey: HotkeyConfiguration.defaultsKey)
        #expect(HotkeyConfiguration.load(from: defaults) == .default)
    }

    @Test func invalidPersistedHotkeyConfigurationFallsBackToDefault() throws {
        let suiteName = "CippenheimerTests.Hotkey.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let invalid = HotkeyConfiguration(keyCode: 0, carbonModifiers: 0, keyName: "")
        invalid.save(to: defaults)
        #expect(HotkeyConfiguration.load(from: defaults) == .default)
    }

    @Test func dragItemsAreConstructed() {
        let item = ClipboardItem(
            kind: .text,
            text: "draggable",
            sourceAppName: "Tests",
            contentHash: "drag-hash"
        )
        let draggingItems = ClipboardDragHelper.makeDraggingItems(
            items: [item],
            origin: .zero
        )
        #expect(!draggingItems.isEmpty)
        #expect(ClipboardPasteboardWriter.pasteboardItems(for: item).first?.string(forType: .string) == "draggable")
    }

    @Test func encryptionHeaderDetection() {
        let header = Data("PCENC1".utf8) + Data([1, 2, 3, 4])
        #expect(StoreCipher.shared.isEncrypted(header))
        #expect(!StoreCipher.shared.isEncrypted(Data("[]".utf8)))
    }
}

@MainActor
@Suite("Thumbnails", .serialized)
struct ThumbnailTests {
    @Test func legacyPreviewCleanupOnlyRemovesPreviewFiles() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let preview = directory.appendingPathComponent("legacy.png")
        let retained = directory.appendingPathComponent("metadata")
        try Data([1]).write(to: preview)
        try Data([2]).write(to: retained)
        ThumbnailCache.removeLegacyPreviews(at: directory)
        #expect(!FileManager.default.fileExists(atPath: preview.path))
        #expect(try Data(contentsOf: retained) == Data([2]))
    }

    @Test func colorThumbnailIsGenerated() async throws {
        let cache = ThumbnailCache()
        let item = ClipboardItem(
            kind: .color,
            colorHex: "#12AB34",
            sourceAppName: "Tests",
            contentHash: "thumb-color"
        )
        let image = await withCheckedContinuation { continuation in
            cache.thumbnail(for: item, size: NSSize(width: 38, height: 38)) { image in
                continuation.resume(returning: image)
            }
        }
        #expect(image != nil)
    }
}
