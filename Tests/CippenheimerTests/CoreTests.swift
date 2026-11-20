import AppKit
import Foundation
import Testing
@testable import Cippenheimer

@MainActor
@Suite("HexColor")
struct HexColorTests {
    @Test func threeDigitHexExpands() {
        #expect(HexColor.normalized("#abc") == "#AABBCC")
        #expect(HexColor.normalized("#0f0") == "#00FF00")
    }

    @Test func sixDigitHexIsUppercased() {
        #expect(HexColor.normalized("#12ab34") == "#12AB34")
        #expect(HexColor.normalized("#ffffff") == "#FFFFFF")
    }

    @Test func eightDigitHexDropsAlpha() {
        #expect(HexColor.normalized("#11223344") == "#112233")
        #expect(HexColor.normalized("#ABCDEF80") == "#ABCDEF")
    }

    @Test func whitespaceAndRGBAreNormalized() {
        #expect(HexColor.normalized("  #123456\n") == "#123456")
        #expect(HexColor.normalized("\trgb(0, 0, 0) ") == "#000000")
        #expect(HexColor.normalized("rgb(18, 171, 52)") == "#12AB34")
        #expect(HexColor.normalized("rgba(255, 0, 128, 0.5)") == "#FF0080")
        #expect(HexColor.normalized("rgb(0.6, 127.5, 254.6)") == "#0180FF")
    }

    @Test func invalidValuesReturnNil() {
        for value in [
            "", "hello", "#12", "#12345", "#GGGGGG", "#1234567",
            "rgb(1, 2)", "rgb(1, 2, 3, 4, 5)", "rgb(256, 0, 0)",
            "rgb(-1, 0, 0)", "rgb(a, b, c)", "hsl(120, 50%, 50%)"
        ] {
            #expect(HexColor.normalized(value) == nil, "expected nil for \(value)")
        }
        #expect(HexColor.parseHex("123456") == nil)
        #expect(HexColor.parseHex("#123456") == "#123456")
    }

    @Test func nsColorMappingIsValid() {
        let color = HexColor.nsColor("#12AB34")
        #expect(color.colorSpace == .sRGB)
        #expect(abs(color.redComponent - 18.0 / 255.0) < 0.001)
        #expect(abs(color.greenComponent - 171.0 / 255.0) < 0.001)
        #expect(abs(color.blueComponent - 52.0 / 255.0) < 0.001)
    }
}

@MainActor
@Suite("Core models")
struct CoreModelTests {
    private func item(
        kind: ClipboardItemKind,
        text: String? = nil,
        url: String? = nil,
        title: String? = nil,
        files: [String] = [],
        color: String? = nil
    ) -> ClipboardItem {
        ClipboardItem(
            kind: kind,
            text: text,
            urlString: url,
            urlTitle: title,
            filePaths: files,
            colorHex: color,
            sourceAppName: "Tests",
            contentHash: UUID().uuidString
        )
    }

    @Test func previewAndTitles() {
        #expect(item(kind: .text, text: "Hello").displayTitle == "Hello")
        #expect(item(kind: .url, url: "https://example.com", title: "Example").displayTitle == "Example")
        #expect(item(kind: .color, color: "#12AB34").displayTitle == "#12AB34")
        #expect(item(kind: .image).displayTitle == "Image")
        #expect(item(kind: .file, files: ["/tmp/report.pdf"]).displayTitle == "report.pdf")
    }

    @Test func codableRoundTrip() throws {
        let original = item(kind: .text, text: "round trip")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(ClipboardItem.self, from: encoder.encode(original))
        #expect(decoded.id == original.id)
        #expect(decoded.text == original.text)
        #expect(decoded.contentHash == original.contentHash)
    }

    @Test func hashIsDeterministic() {
        let first = ClipboardStore.hashValue(
            kind: .text, text: "same", image: nil, files: [],
            url: nil, color: nil, html: nil
        )
        let second = ClipboardStore.hashValue(
            kind: .text, text: "same", image: nil, files: [],
            url: nil, color: nil, html: nil
        )
        let third = ClipboardStore.hashValue(
            kind: .text, text: "different", image: nil, files: [],
            url: nil, color: nil, html: nil
        )
        #expect(first == second)
        #expect(first != third)
        #expect(first.count == 64)
    }

    @Test func pinboardRoundTrip() throws {
        let board = Pinboard(name: "Reading", colorHex: "#112233")
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        let decoded = try decoder.decode(Pinboard.self, from: encoder.encode(board))
        #expect(decoded.id == board.id)
        #expect(decoded.name == "Reading")
        #expect(decoded.colorHex == "#112233")
    }
}
