import Foundation
import Testing
@testable import Cippenheimer

/// Covers the readable interchange formats used to move history into other apps.
struct HistoryExportTests {
    private let board = Pinboard(name: "Work", colorHex: "#FF6B6B")
    private let first = ClipboardItem(
        kind: .text,
        text: "first entry",
        sourceAppName: "Notes",
        contentHash: "hash-first",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
    private let second = ClipboardItem(
        kind: .text,
        text: "second\nwith \"quotes\", commas\nand lines",
        sourceAppName: "Terminal",
        contentHash: "hash-second",
        createdAt: Date(timeIntervalSince1970: 1_699_999_000)
    )

    // MARK: - Plain text

    @Test func plainTextJoinsItemsWithASeparatorLine() {
        let text = HistoryExporter.plainText(items: [first, second])
        #expect(text.contains("first entry"))
        #expect(text.contains("second\nwith \"quotes\", commas\nand lines"))
        #expect(text.contains(HistoryExporter.plainTextSeparator))
        #expect(text.hasSuffix("\n"))
        // The separator sits on its own line so the file can be split mechanically.
        let blocks = text.components(separatedBy: HistoryExporter.plainTextSeparator)
        #expect(blocks.count == 2)
    }

    @Test func plainTextSkipsEmptyItemsAndHandlesEmptyHistory() {
        let empty = ClipboardItem(kind: .text, text: "", contentHash: "hash-empty")
        #expect(HistoryExporter.plainText(items: [empty, first]) == "first entry\n")
        #expect(HistoryExporter.plainText(items: []) == "")
    }

    @Test func textContentCoversEveryKind() {
        let url = ClipboardItem(kind: .url, urlString: "https://example.com", contentHash: "h")
        #expect(HistoryExporter.textContent(for: url) == "https://example.com")
        let color = ClipboardItem(kind: .color, colorHex: "#FF0000", contentHash: "h")
        #expect(HistoryExporter.textContent(for: color) == "#FF0000")
        let file = ClipboardItem(kind: .file, filePaths: ["/tmp/a.txt", "/tmp/b.txt"], contentHash: "h")
        #expect(HistoryExporter.textContent(for: file) == "/tmp/a.txt\n/tmp/b.txt")
        let image = ClipboardItem(kind: .image, imagePNGData: Data([1, 2, 3]), contentHash: "h", byteSize: 2048)
        #expect(HistoryExporter.textContent(for: image) == "[Image · 2 KB]")
        let html = ClipboardItem(kind: .html, html: "<b>bold</b>", contentHash: "h")
        #expect(HistoryExporter.textContent(for: html) == "<b>bold</b>")
    }

    // MARK: - Markdown

    @Test func markdownContainsHeadingsMetadataAndFencedContent() {
        let pinned = ClipboardItem(
            kind: .text,
            text: "pinned note",
            contentHash: "hash-pinned",
            isPinned: true,
            pinboardIDs: [board.id]
        )
        let markdown = HistoryExporter.markdown(
            items: [pinned],
            boardNames: [board.id: board.name],
            tagNames: [pinned.id: ["important"]]
        )
        #expect(markdown.hasPrefix("# Cippenheimer Export"))
        #expect(markdown.contains("## 1. pinned note"))
        #expect(markdown.contains("**Pinboards:** Work"))
        #expect(markdown.contains("**Tags:** important"))
        #expect(markdown.contains("```text\npinned note\n```"))
    }

    @Test func markdownFenceOutgrowsBacktickRunsInTheContent() {
        let tricky = ClipboardItem(
            kind: .text,
            text: "before\n```\ncode\n````\nafter",
            contentHash: "hash-tricky"
        )
        let markdown = HistoryExporter.markdown(items: [tricky], boardNames: [:], tagNames: [:])
        // The content contains a run of four backticks, so the fence must use five.
        #expect(markdown.contains("`````text"))
        #expect(markdown.contains("\n`````\n"))
    }

    @Test func markdownEscapesLeadingHashesAndLongTitles() throws {
        let heading = ClipboardItem(kind: .text, text: "# not a heading", contentHash: "h")
        let markdown = HistoryExporter.markdown(items: [heading], boardNames: [:], tagNames: [:])
        #expect(markdown.contains("## 1. \\# not a heading"))

        let long = ClipboardItem(kind: .text, text: String(repeating: "x", count: 200), contentHash: "h")
        let longMarkdown = HistoryExporter.markdown(items: [long], boardNames: [:], tagNames: [:])
        // Only the heading is capped; the fenced content keeps the full text.
        let headingLine = try #require(longMarkdown.components(separatedBy: "\n").first { $0.hasPrefix("## 1. ") })
        #expect(headingLine == "## 1. " + String(repeating: "x", count: 80) + "…")
        #expect(longMarkdown.contains(String(repeating: "x", count: 200)))
    }

    // MARK: - CSV

    @Test func csvQuotesEveryFieldAndEscapesQuotes() {
        let csv = HistoryExporter.csv(items: [second], boardNames: [:], tagNames: [:])
        let lines = csv.components(separatedBy: "\r\n")
        #expect(lines.count == 3) // header + row + trailing empty component
        #expect(lines[0].hasPrefix("\"createdAt\",\"kind\""))
        #expect(lines[1].contains("\"second\nwith \"\"quotes\"\", commas\nand lines\""))
        #expect(csv.hasSuffix("\r\n"))
    }

    @Test func csvIncludesPinboardAndTagNames() {
        let pinned = ClipboardItem(
            kind: .text,
            text: "note",
            contentHash: "h",
            isPinned: true,
            pinboardIDs: [board.id]
        )
        let csv = HistoryExporter.csv(items: [pinned], boardNames: [board.id: "Work"], tagNames: [pinned.id: ["a", "b"]])
        #expect(csv.contains("\"Work\""))
        #expect(csv.contains("\"a; b\""))
    }

    @Test func csvNeutralizesFormulaInjection() {
        let formula = ClipboardItem(kind: .text, text: "=HYPERLINK(\"http://evil\",\"x\")", contentHash: "h")
        let plus = ClipboardItem(kind: .text, text: "+1+1", contentHash: "h2")
        let csv = HistoryExporter.csv(items: [formula, plus], boardNames: [:], tagNames: [:])
        // Dangerous leading characters are prefixed with an apostrophe; quoting stays RFC 4180.
        #expect(csv.contains("\"'=HYPERLINK(\"\"http://evil\"\",\"\"x\"\")\""))
        #expect(csv.contains("\"'+1+1\""))
        #expect(!csv.contains("\"=HYPERLINK"))
        let tab = ClipboardItem(kind: .text, text: "\t=cmd", contentHash: "h3")
        let fullWidth = ClipboardItem(kind: .text, text: "＝SUM(A1)", contentHash: "h4")
        let more = HistoryExporter.csv(items: [tab, fullWidth], boardNames: [:], tagNames: [:])
        #expect(more.contains("\"'\t=cmd\""))
        #expect(more.contains("\"'＝SUM(A1)\""))
    }

    @Test func emptyHistoryStillProducesAHeaderRow() {
        let csv = HistoryExporter.csv(items: [], boardNames: [:], tagNames: [:])
        #expect(csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }.count == 1)
    }

    // MARK: - JSON

    @Test func jsonExportIsParseableAndKeepsMetadata() throws {
        let image = ClipboardItem(
            kind: .image,
            imagePNGData: Data([0x89, 0x50, 0x4E, 0x47]),
            contentHash: "hash-image",
            byteSize: 4
        )
        let data = try HistoryExporter.json(
            items: [first, image],
            boardNames: [board.id: "Work"],
            tagNames: [first.id: ["tag"]]
        )
        let parsed = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(parsed["app"] as? String == "Cippenheimer")
        #expect(parsed["itemCount"] as? Int == 2)
        let items = try #require(parsed["items"] as? [[String: Any]])
        #expect(items.count == 2)
        #expect(items[0]["text"] as? String == "first entry")
        #expect(items[0]["tags"] as? [String] == ["tag"])
        #expect(items[0]["contentHash"] as? String == "hash-first")
        #expect(items[1]["imagePNGBase64"] as? String == Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString())
    }

    @Test func emptyHistoryExportsValidDocumentsInEveryFormat() throws {
        for format in HistoryExportFormat.allCases {
            let data = HistoryExporter.data(items: [], pinboards: [], tagNames: [:], format: format)
            switch format {
            case .plainText:
                #expect(data.isEmpty)
            case .markdown:
                let text = try #require(String(data: data, encoding: .utf8))
                #expect(text.contains("0 items"))
            case .json:
                let parsed = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
                #expect((parsed["items"] as? [[String: Any]])?.isEmpty == true)
            case .csv:
                let text = try #require(String(data: data, encoding: .utf8))
                #expect(text.hasPrefix("\"createdAt\""))
            }
        }
    }
}