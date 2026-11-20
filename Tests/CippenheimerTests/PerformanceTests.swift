import Foundation
import Testing
@testable import Cippenheimer

@MainActor
@Suite("Performance smoke tests")
struct PerformanceTests {
    @Test func colorParsingIsFast() {
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<20_000 {
            _ = HexColor.normalized("#12AB34")
            _ = HexColor.normalized("rgb(18, 171, 52)")
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        #expect(elapsed < 2.0, "color parsing took \(elapsed)s")
    }

    @Test func filteringIsFast() {
        let items = (0..<500).map { index in
            ClipboardItem(
                kind: index % 3 == 0 ? .text : (index % 3 == 1 ? .url : .image),
                text: "item \(index) report",
                urlString: index % 3 == 1 ? "https://example.com/\(index)" : nil,
                sourceAppName: "App \(index % 5)",
                contentHash: "perf-\(index)"
            )
        }
        var query = ClipboardQuery()
        query.searchText = "report"
        query.types = [.text, .link, .image]

        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<50 {
            let result = ClipboardFilterEngine.filter(items: items, query: query, tags: nil)
            #expect(result.count == 500)
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        #expect(elapsed < 2.0, "filtering took \(elapsed)s")
    }

    @Test func hashingIsFast() {
        let start = CFAbsoluteTimeGetCurrent()
        for index in 0..<500 {
            _ = ClipboardStore.hashValue(
                kind: .text,
                text: "hash \(index)",
                image: nil,
                files: [],
                url: nil,
                color: nil,
                html: nil
            )
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        #expect(elapsed < 2.0, "hashing took \(elapsed)s")
    }
}
