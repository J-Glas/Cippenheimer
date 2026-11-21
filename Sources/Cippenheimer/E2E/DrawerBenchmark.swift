import AppKit
import Foundation
import Darwin
import QuartzCore

/// Exercises the production open path with synthetic content and an ephemeral key.
enum DrawerBenchmark {
    private enum Failure: Error { case fixture(line: Int), searchFocus, preview, budgetExceeded }

    static func run() -> Int32 {
        do {
            try measure()
            return 0
        } catch {
            print("Drawer benchmark failed: \(error)")
            return 1
        }
    }

    private static func measure() throws {
        var preferences = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        preferences["Cippenheimer.drawerLayoutMode"] = "grid"
        UserDefaults.standard.setVolatileDomain(preferences, forName: UserDefaults.argumentDomain)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        StoreCipher.shared.useInMemoryKeyForTesting()
        let board = Pinboard(name: "Design notes", colorHex: "#557BDC")
        let sampleImage = NSImage(size: NSSize(width: 160, height: 100), flipped: false) { bounds in
            NSGradient(starting: .systemIndigo, ending: .systemTeal)?.draw(in: bounds, angle: 25)
            return true
        }
        let imageData = sampleImage.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?
            .representation(using: .png, properties: [:])
        guard let imageData else { throw Failure.fixture(line: #line) }
        let now = Date()
        let items = (0..<10_000).map { index -> ClipboardItem in
            let kind: ClipboardItemKind = [.text, .color, .url, .image][index % 4]
            return ClipboardItem(
                kind: kind, text: kind == .text ? "Review the typography and spacing for the new release." : nil,
                urlString: kind == .url ? "https://developer.apple.com/design/" : nil,
                urlTitle: kind == .url ? "Human Interface Guidelines" : nil,
                imagePNGData: kind == .image ? imageData : nil,
                colorHex: kind == .color ? "#456AAC" : nil,
                sourceAppName: ["Notes", "Design", "Safari", "Preview"][index % 4],
                sourceColorHex: ["#9A7129", "#456AAC", "#3787BC", "#40847E"][index % 4],
                contentHash: "sample-\(index)", createdAt: now.addingTimeInterval(Double(-index)),
                isPinned: true, pinboardIDs: [board.id], byteSize: kind == .image ? imageData.count : 64
            )
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([board]).write(to: root.appendingPathComponent("pinboards.json"))
        try encoder.encode(items).write(to: root.appendingPathComponent("items.json"))
        do {
            let migrated = ClipboardStore(storageDirectory: root, pasteboard: pasteboard)
            guard migrated.persistenceIssue == nil, migrated.items.count == items.count else { throw Failure.fixture(line: #line) }
        }
        let store = ClipboardStore(storageDirectory: root, pasteboard: pasteboard)
        guard store.items(in: board.id).count == items.count, store.items.first?.id == items.first?.id else { throw Failure.fixture(line: #line) }
        let drawer = DrawerController(store: store)
        // Mirror the production launch path, which prewarms the drawer once.
        let prewarmStart = CACurrentMediaTime()
        drawer.prewarm()
        let prewarmMilliseconds = (CACurrentMediaTime() - prewarmStart) * 1_000
        let paste = PasteService()
        var timings: [Double] = []
        var searchMilliseconds = 0.0
        var scrollMilliseconds = 0.0
        for _ in 0..<20 {
            let start = CACurrentMediaTime()
            AppDelegate.openDrawer(drawer, pasteService: paste)
            guard let panel = drawer.panelObject, panel.isVisible,
                  let rootView = panel.contentView,
                  let content = rootView.subviews.compactMap({ $0 as? DrawerContentView }).first,
                  content.isSearchFieldFirstResponder(panel.firstResponder) else { throw Failure.searchFocus }
            panel.displayIfNeeded()
            CATransaction.flush()
            timings.append((CACurrentMediaTime() - start) * 1_000)
            RunLoop.main.run(until: Date().addingTimeInterval(DrawerTheme.animationDuration + 0.02))
            if timings.count == 1, let index = CommandLine.arguments.firstIndex(of: "--preview-path"),
               index + 1 < CommandLine.arguments.count {
                guard let bitmap = rootView.bitmapImageRepForCachingDisplay(in: rootView.bounds) else {
                    throw Failure.preview
                }
                rootView.cacheDisplay(in: rootView.bounds, to: bitmap)
                guard let png = bitmap.representation(using: .png, properties: [:]) else { throw Failure.preview }
                try png.write(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]), options: .atomic)
            }
            if timings.count == 1 {
                guard let search = content.subviews.compactMap({ $0 as? NSSearchField }).first,
                      let action = search.action,
                      let collection = content.subviews.compactMap({ ($0 as? NSScrollView)?.documentView as? NSCollectionView }).first else {
                    throw Failure.fixture(line: #line)
                }
                let searchStart = CACurrentMediaTime()
                search.stringValue = "typography"
                search.sendAction(action, to: search.target)
                // Large histories are filtered off the main thread after a short debounce.
                guard waitUntil(timeout: 2, { collection.numberOfItems(inSection: 0) == 2_500 }) else {
                    throw Failure.fixture(line: #line)
                }
                rootView.layoutSubtreeIfNeeded()
                searchMilliseconds = (CACurrentMediaTime() - searchStart) * 1_000
                search.stringValue = ""
                search.sendAction(action, to: search.target)
                guard waitUntil(timeout: 2, { collection.numberOfItems(inSection: 0) == items.count }) else {
                    throw Failure.fixture(line: #line)
                }
                let scrollStart = CACurrentMediaTime()
                collection.scrollToItems(at: [IndexPath(item: 9_999, section: 0)], scrollPosition: [.nearestHorizontalEdge, .nearestVerticalEdge])
                rootView.layoutSubtreeIfNeeded()
                panel.displayIfNeeded()
                scrollMilliseconds = (CACurrentMediaTime() - scrollStart) * 1_000
                collection.scrollToItems(at: [IndexPath(item: 0, section: 0)], scrollPosition: [.nearestHorizontalEdge, .nearestVerticalEdge])
            }
            drawer.hide()
            RunLoop.main.run(until: Date().addingTimeInterval(DrawerTheme.animationDuration + 0.02))
        }
        let p95 = timings.sorted()[18]
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let report: [String: Any] = ["event": "drawer-benchmark", "items": items.count,
                                    "search_ms": searchMilliseconds, "scroll_ms": scrollMilliseconds,
                                    "peak_resident_bytes": usage.ru_maxrss, "resident_bytes": currentResidentBytes(), "samples": timings.count, "p95_ms": p95, "cold_ms": timings[0],
                                    "prewarm_ms": prewarmMilliseconds]
        print(String(decoding: try JSONSerialization.data(withJSONObject: report), as: UTF8.self))
        guard p95 < 200 else { throw Failure.budgetExceeded }
    }

    /// Current resident set size, unlike `ru_maxrss` which is the historical peak.
    /// Reporting both distinguishes the one-time migration peak from steady state.
    private static func currentResidentBytes() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.resident_size) : 0
    }

    /// Pumps the main run loop until `condition` holds or the timeout elapses.
    private static func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return false }
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        return true
    }
}
