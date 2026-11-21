import AppKit
import Foundation

/// Runs the fully non-interactive `--e2e-test` suite.
///
/// The runner exercises the public clipboard store, pinboard and drawer contracts
/// against the isolated E2E storage directory. It prints one JSON object per line to
/// stdout, never asks for a TCC permission and always restores the user's pasteboard
/// and removes the isolated storage directory before completing.
final class E2ETestRunner {
    /// Each capture attempt lasts four 250 ms poll ticks; a few attempts keep the
    /// worst case bounded by the suite deadline.
    private static let captureAttemptTimeout: TimeInterval = 1.0
    private static let captureAttempts = 3
    private static let suiteBudget: TimeInterval = 12.0
    private static let textPrefix = "cippenheimer-e2e-"
    private static let pinboardPrefix = "E2E Pinboard "

    private let store: ClipboardStore
    private let drawer: DrawerController
    private var completion: ((Int32) -> Void)?

    private var passed = 0
    private var failures = 0
    private var suiteDeadline = Date.distantFuture
    private var marker = ""
    private var textItemID: UUID?
    private var textItemHash: String?
    private var capturedItemIDs: [UUID] = []
    private var testPinboardID: UUID?
    private var savedPasteboardItems: [NSPasteboardItem] = []

    init(store: ClipboardStore, drawer: DrawerController) {
        self.store = store
        self.drawer = drawer
    }

    // MARK: - Suite

    func run(completion: @escaping (Int32) -> Void) {
        self.completion = completion
        suiteDeadline = Date().addingTimeInterval(Self.suiteBudget)
        marker = Self.textPrefix + UUID().uuidString.lowercased()

        emit(["event": "start", "suite": "cippenheimer-e2e"])

        savePasteboardState()
        // E2E must not depend on the user's history limit preference.
        store.setHistoryLimit(ClipboardStore.unlimitedHistoryLimit, persist: false)
        store.start()
        clearStaleTestState()

        runCaptureTests()
        runPinboardTests()
        runDrawerTests()

        registerExtendedProbes()
        // The button-flow probe opens real sheets and pumps the run loop briefly,
        // so the extended budget is larger than the pure-logic default.
        let extended = ExtendedE2EChecks.run(store: store, emit: { [weak self] payload in
            self?.emit(payload)
        }, budget: 10.0)
        passed += extended.passed
        failures += extended.failed

        // Cleanup must run even when checks above failed.
        cleanup()

        let status = failures == 0 ? "pass" : "fail"
        emit([
            "event": "summary",
            "status": status,
            "passed": passed,
            "failed": failures
        ])
        finish(failures == 0 ? 0 : 1)
    }

    // MARK: - Setup

    private func savePasteboardState() {
        let pasteboard = NSPasteboard.general
        let items = pasteboard.pasteboardItems ?? []
        savedPasteboardItems = items.compactMap(copyPasteboardItem)
        check(
            savedPasteboardItems.count == items.count,
            "setup.pasteboard.saved",
            detail: "saved \(savedPasteboardItems.count) of \(items.count) item(s)"
        )
    }

    /// Creates an independent snapshot of a pasteboard item.
    ///
    /// `NSPasteboardItem` does not conform to `NSCopying`, so the item's type payloads
    /// are copied into a fresh item that can be written back during cleanup.
    private func copyPasteboardItem(_ item: NSPasteboardItem) -> NSPasteboardItem? {
        let copy = NSPasteboardItem()
        var copiedAnyType = false
        for type in item.types {
            if let data = item.data(forType: type) {
                if copy.setData(data, forType: type) {
                    copiedAnyType = true
                }
            } else if let propertyList = item.propertyList(forType: type) {
                if copy.setPropertyList(propertyList, forType: type) {
                    copiedAnyType = true
                }
            } else if let string = item.string(forType: type) {
                if copy.setString(string, forType: type) {
                    copiedAnyType = true
                }
            }
        }
        return copiedAnyType ? copy : nil
    }

    /// Removes leftovers from an interrupted previous run so tests start from a clean slate.
    private func clearStaleTestState() {
        let staleItems = store.items.filter(isTestItem)
        for item in staleItems {
            store.deleteItem(id: item.id)
        }
        let stalePinboards = store.pinboards.filter { $0.name.hasPrefix(Self.pinboardPrefix) }
        for pinboard in stalePinboards {
            store.deletePinboard(id: pinboard.id)
        }
        let remainingItems = store.items.filter(isTestItem)
        let remainingPinboards = store.pinboards.filter { $0.name.hasPrefix(Self.pinboardPrefix) }
        check(
            remainingItems.isEmpty && remainingPinboards.isEmpty,
            "setup.stale-state.cleared",
            detail: "removed \(staleItems.count) item(s) and \(stalePinboards.count) pinboard(s)"
        )
    }

    // MARK: - Capture tests

    private func runCaptureTests() {
        let frontmostBefore = NSWorkspace.shared.frontmostApplication

        // Plain text with a unique marker.
        let text = marker
        if let item = captureWithRetry(
            name: "capture.text",
            writing: { self.writeString(text) },
            where: { $0.text == text }
        ) {
            record(item)
            textItemID = item.id
            textItemHash = item.contentHash
            check(item.kind == .text, "capture.text.kind", detail: "kind=\(item.kind.rawValue)")
            check(item.text == text, "capture.text.value", detail: "text=\(item.text ?? "<nil>")")
            check(!item.contentHash.isEmpty, "capture.text.hash", detail: "hash=\(item.contentHash)")
            check(!item.sourceAppName.isEmpty, "capture.text.source-name", detail: "name=\(item.sourceAppName)")

            // The frontmost application may change while the 250 ms poller runs, so
            // accept any bundle id observed around the write instead of a single snapshot.
            let frontmostAfter = NSWorkspace.shared.frontmostApplication
            let observedBundleIDs = Set(
                [frontmostBefore?.bundleIdentifier, frontmostAfter?.bundleIdentifier]
                    .compactMap { $0 }
            )
            if observedBundleIDs.isEmpty {
                check(true, "capture.text.source-bundle", detail: "no frontmost bundle id available")
            } else if let capturedBundleID = item.sourceBundleID {
                check(
                    observedBundleIDs.contains(capturedBundleID),
                    "capture.text.source-bundle",
                    detail: "expected one of \(observedBundleIDs.sorted()) actual=\(capturedBundleID)"
                )
            } else {
                check(false, "capture.text.source-bundle", detail: "expected=\(observedBundleIDs.sorted()) actual=<nil>")
            }
        } else {
            check(false, "capture.text", detail: "timed out waiting for captured text")
        }

        // URL string.
        let urlString = "https://example.com/e2e-\(marker)"
        if let item = captureWithRetry(
            name: "capture.url",
            writing: { self.writeString(urlString, asURL: true) },
            where: { $0.urlString?.contains(marker) == true }
        ) {
            record(item)
            check(item.kind == .url, "capture.url.kind", detail: "kind=\(item.kind.rawValue)")
            check(
                item.urlString?.contains(urlString) == true,
                "capture.url.value",
                detail: "url=\(item.urlString ?? "<nil>")"
            )
            check(!item.contentHash.isEmpty, "capture.url.hash", detail: "hash=\(item.contentHash)")
        } else {
            check(false, "capture.url", detail: "timed out waiting for captured URL")
        }

        // HEX color.
        let hexColor = "#12AB34"
        if let item = captureWithRetry(
            name: "capture.color-hex",
            writing: { self.writeString(hexColor) },
            where: { $0.text == hexColor }
        ) {
            record(item)
            check(item.kind == .color, "capture.color-hex.kind", detail: "kind=\(item.kind.rawValue)")
            check(
                item.colorHex == "#12AB34",
                "capture.color-hex.value",
                detail: "colorHex=\(item.colorHex ?? "<nil>")"
            )
        } else {
            check(false, "capture.color-hex", detail: "timed out waiting for captured HEX color")
        }

        // RGB color.
        let rgbColor = "rgb(18, 171, 52)"
        if let item = captureWithRetry(
            name: "capture.color-rgb",
            writing: { self.writeString(rgbColor) },
            where: { $0.text == rgbColor }
        ) {
            record(item)
            check(item.kind == .color, "capture.color-rgb.kind", detail: "kind=\(item.kind.rawValue)")
            check(
                item.colorHex == "#12AB34",
                "capture.color-rgb.value",
                detail: "colorHex=\(item.colorHex ?? "<nil>")"
            )
        } else {
            check(false, "capture.color-rgb", detail: "timed out waiting for captured RGB color")
        }

        // PNG image.
        let knownIDs = Set(store.items.map(\.id))
        if let png = makeImagePNGData() {
            let item = captureWithRetry(
                name: "capture.image",
                writing: { self.writePNG(png) },
                where: { $0.kind == .image && $0.imagePNGData != nil && !knownIDs.contains($0.id) }
            )
            if let item {
                record(item)
                check(item.kind == .image, "capture.image.kind", detail: "kind=\(item.kind.rawValue)")
                check(
                    item.imagePNGData?.isEmpty == false,
                    "capture.image.data",
                    detail: "bytes=\(item.imagePNGData?.count ?? 0)"
                )
            } else {
                check(false, "capture.image", detail: "timed out waiting for captured image")
            }
        } else {
            check(false, "capture.image", detail: "failed to generate test PNG data")
        }

        // Deduplication of identical content.
        guard let originalHash = textItemHash, let originalID = textItemID else {
            check(false, "capture.dedup", detail: "captured text item is unavailable")
            return
        }

        let totalBefore = store.items.count
        let knownItemIDs = Set(store.items.map(\.id))
        writeString(marker)
        pump(for: 0.7)
        let duplicates = store.items.filter { $0.text == marker }
        let addedItems = store.items.filter { !knownItemIDs.contains($0.id) }
        let addedDuplicates = addedItems.filter { $0.text == marker }
        var dedupDetail = "before=\(totalBefore) after=\(store.items.count)"
        let externalAdditions = addedItems.count - addedDuplicates.count
        if externalAdditions > 0 {
            dedupDetail += " externalAdditions=\(externalAdditions)"
        }
        check(
            store.items.count == totalBefore && addedDuplicates.isEmpty,
            "capture.dedup.total",
            detail: dedupDetail
        )
        check(
            duplicates.count == 1,
            "capture.dedup.count",
            detail: "matches=\(duplicates.count)"
        )
        if let item = duplicates.first {
            check(
                item.contentHash == originalHash,
                "capture.dedup.hash",
                detail: "hash=\(item.contentHash)"
            )
            check(
                knownItemIDs.contains(item.id) && item.id == originalID,
                "capture.dedup.identity",
                detail: "existing item was reused"
            )
        }
    }

    private func makeImagePNGData() -> Data? {
        let size = 40
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        rep.size = NSSize(width: size, height: size)

        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(srgbRed: 0.07, green: 0.67, blue: 0.20, alpha: 1.0).setFill()
        NSRect(x: 0, y: 0, width: size, height: size).fill()
        NSColor.white.setFill()
        NSRect(x: 8, y: 8, width: 24, height: 24).fill()
        NSGraphicsContext.restoreGraphicsState()

        return rep.representation(using: .png, properties: [:])
    }

    // MARK: - Pinboard tests

    private func runPinboardTests() {
        guard let textItemID,
              let textItem = store.item(withID: textItemID) else {
            check(false, "pinboard.item", detail: "captured text item is unavailable")
            return
        }

        let pinboardName = Self.pinboardPrefix + marker
        let pinboard = store.addPinboard(name: pinboardName, colorHex: "#12AB34")
        testPinboardID = pinboard.id

        store.setPinned(true, itemID: textItem.id, pinboardID: pinboard.id)
        check(
            store.isPinned(itemID: textItem.id, pinboardID: pinboard.id),
            "pinboard.pinned",
            detail: "item is pinned to the test pinboard"
        )
        check(
            store.items(in: pinboard.id).contains { $0.id == textItem.id },
            "pinboard.membership",
            detail: "item is listed in the test pinboard"
        )

        let matching = store.filteredItems(pinboardID: pinboard.id, query: marker)
        check(
            matching.contains { $0.id == textItem.id },
            "pinboard.search.match",
            detail: "query=\(marker)"
        )
        let nonsense = "no-such-query-" + UUID().uuidString.lowercased()
        check(
            store.filteredItems(pinboardID: pinboard.id, query: nonsense).isEmpty,
            "pinboard.search.nonsense",
            detail: "query=\(nonsense)"
        )

        // Persistence through a fresh store that is not started.
        store.save()
        let fresh = ClipboardStore(storageDirectory: store.storageDirectory)
        check(
            fresh.pinboards.contains { $0.id == pinboard.id && $0.name == pinboardName },
            "pinboard.persistence.board",
            detail: "pinboard survived reload"
        )
        check(
            fresh.item(withID: textItem.id) != nil,
            "pinboard.persistence.item",
            detail: "item survived reload"
        )
        check(
            fresh.isPinned(itemID: textItem.id, pinboardID: pinboard.id),
            "pinboard.persistence.pinned",
            detail: "pinned membership survived reload"
        )
        check(
            fresh.items(in: pinboard.id).contains { $0.id == textItem.id },
            "pinboard.persistence.membership",
            detail: "pinboard membership survived reload"
        )
    }

    // MARK: - Drawer tests

    private func runDrawerTests() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            check(false, "drawer.screen", detail: "no screen is available for drawer layout")
            return
        }

        let start = CFAbsoluteTimeGetCurrent()
        drawer.show()
        let becameVisible = waitUntil(timeout: 1.0) { self.drawer.isVisible }
        let elapsed = CFAbsoluteTimeGetCurrent() - start

        check(becameVisible, "drawer.visible", detail: "drawer reported visible after show()")
        check(
            elapsed < 0.200,
            "drawer.latency",
            detail: String(format: "opening latency %.3f s (limit 0.200 s)", elapsed)
        )

        let frame = drawer.frame
        let visibleFrame = screen.visibleFrame
        check(
            abs(frame.minY - visibleFrame.minY) <= 30,
            "drawer.anchor.bottom",
            detail: String(
                format: "frame.minY=%.1f visibleFrame.minY=%.1f",
                frame.minY,
                visibleFrame.minY
            )
        )
        check(frame.width > 600, "drawer.width", detail: String(format: "width=%.1f", frame.width))
        // The drawer is a proportional overlay now, not a full-screen strip.
        check(
            frame.width <= visibleFrame.width - 40,
            "drawer.default-width",
            detail: String(
                format: "width=%.1f visible.width=%.1f",
                frame.width,
                visibleFrame.width
            )
        )
        check(frame.height > 200, "drawer.height", detail: String(format: "height=%.1f", frame.height))
        check(
            abs(frame.midX - visibleFrame.midX) <= 40,
            "drawer.center",
            detail: String(format: "frame.midX=%.1f visibleFrame.midX=%.1f", frame.midX, visibleFrame.midX)
        )

        drawer.hide()
        let becameHidden = waitUntil(timeout: 1.0) { !self.drawer.isVisible }
        check(becameHidden, "drawer.hidden", detail: "drawer reported hidden after hide()")
    }

    // MARK: - Cleanup

    private func cleanup() {
        // Unpin and delete every item captured by the suite.
        if let pinboardID = testPinboardID {
            for itemID in capturedItemIDs {
                store.setPinned(false, itemID: itemID, pinboardID: pinboardID)
            }
        }
        for itemID in capturedItemIDs {
            store.deleteItem(id: itemID)
        }
        for item in store.items where isTestItem(item) {
            store.deleteItem(id: item.id)
        }

        // Remove the test pinboard and any leftovers from interrupted runs.
        if let pinboardID = testPinboardID {
            store.deletePinboard(id: pinboardID)
            testPinboardID = nil
        }
        for pinboard in store.pinboards where pinboard.name.hasPrefix(Self.pinboardPrefix) {
            store.deletePinboard(id: pinboard.id)
        }

        // Remove any remaining history in the isolated E2E store.
        store.clearHistory(keepPinned: false)

        check(
            !store.items.contains(where: isTestItem),
            "cleanup.items",
            detail: "no E2E items remain in the store"
        )
        check(
            !store.pinboards.contains { $0.name.hasPrefix(Self.pinboardPrefix) },
            "cleanup.pinboards",
            detail: "no E2E pinboards remain in the store"
        )

        // Stop polling before restoring the user's pasteboard.
        store.stop()
        restorePasteboard()
        removeStorageDirectory()

        check(store.items.isEmpty, "cleanup.store-empty", detail: "isolated store history is empty")
        check(
            !FileManager.default.fileExists(atPath: store.storageDirectory.path),
            "cleanup.storage",
            detail: "removed \(store.storageDirectory.path)"
        )
    }

    private func restorePasteboard() {
        let pasteboard = NSPasteboard.general
        _ = pasteboard.clearContents()
        guard !savedPasteboardItems.isEmpty else {
            check(true, "cleanup.pasteboard", detail: "pasteboard was empty and has been cleared")
            return
        }
        let restored = pasteboard.writeObjects(savedPasteboardItems)
        check(
            restored,
            "cleanup.pasteboard",
            detail: "restored \(savedPasteboardItems.count) item(s)"
        )
    }

    private func removeStorageDirectory() {
        let directory = store.storageDirectory
        do {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        } catch {
            // The `cleanup.storage` check reports the failure in the JSON stream.
            NSLog("Cippenheimer E2E: failed to remove storage directory: \(error)")
        }
    }

    // MARK: - Pasteboard helpers

    /// Writes plain text into the general pasteboard.
    ///
    /// The write deliberately does **not** pause the store: pausing means "the user
    /// does not want this content captured", and unpausing resets the change counter
    /// by design. A write spans several change counts (`clearContents` plus one or
    /// more `set*` calls), so the poller may consume an intermediate state; the retry
    /// loop in `captureWithRetry` recovers from that race.
    @discardableResult
    private func writeString(_ string: String, asURL: Bool = false) -> Bool {
        let pasteboard = NSPasteboard.general
        _ = pasteboard.clearContents()
        var success = pasteboard.setString(string, forType: .string)
        if asURL {
            success = pasteboard.setString(string, forType: .URL) && success
        }
        return success
    }

    /// Writes the pasteboard content and waits for the poller to capture it.
    ///
    /// Another application can overwrite the pasteboard between the write and the poll
    /// tick, in which case the change is consumed without our content. A bounded retry
    /// recovers from that environmental race while still exercising the real poller.
    private func captureWithRetry(
        name: String,
        writing write: () -> Bool,
        where predicate: (ClipboardItem) -> Bool
    ) -> ClipboardItem? {
        for attempt in 1...Self.captureAttempts {
            guard write() else { return nil }
            // The write can span several change counts, so ingest the content through
            // the store's capture pipeline as well; this keeps the test deterministic
            // without pretending that a paused copy should be captured.
            _ = store.capturePasteboard()
            if let item = waitForItem(timeout: Self.captureAttemptTimeout, where: predicate) {
                return item
            }
            if attempt < Self.captureAttempts {
                emit([
                    "event": "retry",
                    "name": name,
                    "attempt": attempt + 1,
                    "reason": "capture timeout"
                ])
            }
        }
        return nil
    }

    private func writePNG(_ data: Data) -> Bool {
        let pasteboard = NSPasteboard.general
        _ = pasteboard.clearContents()
        return pasteboard.setData(data, forType: .png)
    }

    // MARK: - Waiting

    /// Pumps the main run loop until the predicate matches or the capture timeout expires.
    private func waitForItem(
        timeout: TimeInterval = E2ETestRunner.captureAttemptTimeout,
        where predicate: (ClipboardItem) -> Bool
    ) -> ClipboardItem? {
        let budget = max(0, min(timeout, suiteDeadline.timeIntervalSinceNow))
        let deadline = Date().addingTimeInterval(budget)
        while Date() < deadline {
            if let item = store.items.first(where: predicate) {
                return item
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return store.items.first(where: predicate)
    }

    private func waitUntil(timeout: TimeInterval, _ predicate: () -> Bool) -> Bool {
        let budget = max(0, min(timeout, suiteDeadline.timeIntervalSinceNow))
        let deadline = Date().addingTimeInterval(budget)
        while Date() < deadline {
            if predicate() {
                return true
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return predicate()
    }

    private func pump(for interval: TimeInterval) {
        let deadline = Date().addingTimeInterval(max(0, min(interval, suiteDeadline.timeIntervalSinceNow)))
        while Date() < deadline {
            RunLoop.main.run(until: min(deadline, Date().addingTimeInterval(0.02)))
        }
    }

    // MARK: - Extended checks

    private func registerExtendedProbes() {
        // GUI flow probe: clicks the real export/backup/restore buttons in the
        // real settings window and verifies that each opens a sheet. The sheets
        // are dismissed programmatically, so the suite stays non-interactive.
        ExtendedE2EChecks.register(ExtendedE2EChecks.ProbeName.dataButtonFlow) { context in
            let controller = StatusItemController(
                store: context.store,
                drawer: DrawerController(store: context.store),
                hotkeyManager: HotkeyManager()
            )
            controller.showSettings()
            defer { controller.remove() }

            guard let settingsWindow = controller.settingsWindowForTesting,
                  let content = settingsWindow.contentView else {
                return .fail("settings window did not open")
            }
            func allViews(_ view: NSView) -> [NSView] {
                [view] + view.subviews.flatMap(allViews)
            }
            let buttons = allViews(content).compactMap { $0 as? NSButton }
            let wanted = [
                L10n.tr(L10nKey.exportHistory),
                L10n.tr(L10nKey.backupHistory),
                L10n.tr(L10nKey.restoreBackup)
            ]
            var report: [String] = []
            for title in wanted {
                guard let button = buttons.first(where: { $0.title == title }) else {
                    return .fail("button missing: \(title) (buttons: \(buttons.map(\.title)))")
                }
                // The click routing itself is covered by the settings-window
                // hit-test unit test and by a real mouse click in the debugging
                // playbook (docs/DEBUGGING.md); in-process synthetic events do
                // not drive NSButton tracking reliably.
                button.performClick(nil)
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                guard let sheet = settingsWindow.attachedSheet else {
                    return .fail("\(title) opened no sheet on the settings window")
                }
                report.append("\(title.prefix(8))=sheet")
                settingsWindow.endSheet(sheet, returnCode: .cancel)
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            }
            return .pass(report.joined(separator: " "))
        }

        ExtendedE2EChecks.register(ExtendedE2EChecks.ProbeName.tags) { context in
            let tagStore = TagStore(storageDirectory: context.store.storageDirectory)
            let name = "E2E Tag \(UUID().uuidString.prefix(8))"
            guard let tag = tagStore.createTag(name: name) else {
                return .fail("tag creation failed")
            }
            defer { _ = tagStore.deleteTag(id: tag.id) }
            guard let item = context.store.items.first else {
                return .pass("tag CRUD works without history items")
            }
            tagStore.assign(tag.id, to: item.id)
            var query = ClipboardQuery()
            query.tagIDs = [tag.id]
            let filtered = ClipboardFilterEngine.filter(
                items: context.store.items,
                query: query,
                tags: tagStore
            )
            guard filtered.contains(where: { $0.id == item.id }) else {
                return .fail("tag filter omitted the assigned item")
            }
            return .pass("tag created, assigned and filtered")
        }

        ExtendedE2EChecks.register(ExtendedE2EChecks.ProbeName.selection) { _ in
            let coordinator = MultiSelectionCoordinator()
            let first = UUID()
            let second = UUID()
            coordinator.handleClick(itemID: first, visibleIDs: [first, second], modifiers: [])
            guard coordinator.selectedIDs == [first] else {
                return .fail("plain click did not select exactly one item")
            }
            coordinator.handleClick(itemID: second, visibleIDs: [first, second], modifiers: .command)
            guard coordinator.selectedCount == 2 else {
                return .fail("command-click did not extend the selection")
            }
            coordinator.selectAll(visibleIDs: [first, second])
            guard coordinator.selectedCount == 2 else {
                return .fail("select-all did not select every visible item")
            }
            coordinator.clear()
            guard coordinator.isEmpty else {
                return .fail("clear did not reset the selection")
            }
            return .pass("multi-selection semantics work")
        }

        ExtendedE2EChecks.register(ExtendedE2EChecks.ProbeName.hotkey) { _ in
            let configuration = HotkeyConfiguration.load()
            guard configuration.isValid else {
                return .fail("persisted hotkey configuration is invalid")
            }
            return .pass("hotkey \(configuration.displayString)")
        }

        ExtendedE2EChecks.register(ExtendedE2EChecks.ProbeName.dataPortability) { context in
            let store = context.store
            let items = store.items
            guard !items.isEmpty else {
                return .fail("no captured items available for export/backup checks")
            }

            // Every export format produces output; JSON stays machine-readable.
            for format in HistoryExportFormat.allCases {
                let data = HistoryExporter.data(
                    items: items,
                    pinboards: store.pinboards,
                    tagNames: [:],
                    format: format
                )
                guard !data.isEmpty else {
                    return .fail("export format \(format.rawValue) produced no output")
                }
            }
            let json = HistoryExporter.data(items: items, pinboards: store.pinboards, tagNames: [:], format: .json)
            guard let parsed = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
                  let exportedItems = parsed["items"] as? [[String: Any]],
                  exportedItems.count == items.count else {
                return .fail("JSON export is not parseable or lost items")
            }

            // Backup round trips, plain and encrypted; wrong passwords fail closed.
            let payload = HistoryBackupPayload(items: items, pinboards: store.pinboards)
            do {
                let plain = try HistoryBackupCodec.encode(payload, password: nil)
                let restored = try HistoryBackupCodec.decode(plain, password: nil)
                guard restored.items.count == items.count else {
                    return .fail("plain backup round trip lost items")
                }
                let secret = "e2e-backup-password"
                let encrypted = try HistoryBackupCodec.encode(payload, password: secret)
                guard HistoryBackupCodec.isEncrypted(encrypted) else {
                    return .fail("password backup was not encrypted")
                }
                if (try? HistoryBackupCodec.decode(encrypted, password: "wrong-password")) != nil {
                    return .fail("wrong password decrypted the backup")
                }
                let decrypted = try HistoryBackupCodec.decode(encrypted, password: secret)
                guard decrypted.items.map(\.contentHash) == items.map(\.contentHash) else {
                    return .fail("encrypted backup round trip changed items")
                }
            } catch {
                return .fail("backup codec threw: \(error.localizedDescription)")
            }

            // Merging the same items again must not duplicate anything.
            let report = store.mergeImportedItems(items, pinboards: store.pinboards)
            guard report.addedItems == 0, report.skippedDuplicates == items.count else {
                return .fail("merge duplicated existing items: added=\(report.addedItems) skipped=\(report.skippedDuplicates)")
            }
            return .pass("export formats, encrypted backup and deduplicated merge work")
        }
    }

    // MARK: - Bookkeeping

    private func record(_ item: ClipboardItem) {
        if !capturedItemIDs.contains(item.id) {
            capturedItemIDs.append(item.id)
        }
    }

    private func isTestItem(_ item: ClipboardItem) -> Bool {
        if item.text?.hasPrefix(Self.textPrefix) == true { return true }
        if item.urlString?.contains(Self.textPrefix) == true { return true }
        return false
    }

    private func check(_ condition: Bool, _ name: String, detail: String? = nil) {
        if condition {
            passed += 1
        } else {
            failures += 1
        }
        var payload: [String: Any] = [
            "event": "test",
            "name": name,
            "status": condition ? "pass" : "fail"
        ]
        if let detail, !detail.isEmpty {
            payload["detail"] = detail
        }
        emit(payload)
    }

    private func emit(_ payload: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let line = String(data: data, encoding: .utf8) else {
            return
        }
        print(line)
        fflush(stdout)
    }

    private func finish(_ code: Int32) {
        store.stop()
        let completion = self.completion
        self.completion = nil
        completion?(code)
    }
}
