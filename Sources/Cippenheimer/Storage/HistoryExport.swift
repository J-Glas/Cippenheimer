import Foundation

/// Readable interchange formats for moving clipboard history into other apps.
///
/// Export is deliberately lossy and human-friendly; use `HistoryBackupCodec`
/// for a lossless, restorable copy of the whole history.
enum HistoryExportFormat: String, CaseIterable {
    case plainText
    case markdown
    case json
    case csv

    /// Label shown in the export format picker.
    var displayName: String {
        switch self {
        case .plainText: return "Plain Text"
        case .markdown: return "Markdown"
        case .json: return "JSON"
        case .csv: return "CSV"
        }
    }

    var fileExtension: String {
        switch self {
        case .plainText: return "txt"
        case .markdown: return "md"
        case .json: return "json"
        case .csv: return "csv"
        }
    }
}

/// Pure exporters for clipboard history.
///
/// All functions are free of AppKit and file system state so the exact output
/// can be unit tested. Items keep their history order (newest first).
enum HistoryExporter {
    /// Separator between items in the plain text export. A line of its own so
    /// multi-line items stay intact and the file can be split mechanically.
    static let plainTextSeparator = "\n\n---\n\n"

    /// Renders the history in the requested format.
    ///
    /// - Parameters:
    ///   - items: Items to export, newest first.
    ///   - pinboards: All pinboards, used to resolve membership names.
    ///   - tagNames: Tag names per item identifier.
    ///   - format: Target interchange format.
    static func data(
        items: [ClipboardItem],
        pinboards: [Pinboard],
        tagNames: [UUID: [String]],
        format: HistoryExportFormat
    ) -> Data {
        let boardNames = Dictionary(uniqueKeysWithValues: pinboards.map { ($0.id, $0.name) })
        switch format {
        case .plainText:
            return plainText(items: items).data(using: .utf8) ?? Data()
        case .markdown:
            return markdown(items: items, boardNames: boardNames, tagNames: tagNames).data(using: .utf8) ?? Data()
        case .json:
            return (try? json(items: items, boardNames: boardNames, tagNames: tagNames)) ?? Data()
        case .csv:
            return csv(items: items, boardNames: boardNames, tagNames: tagNames).data(using: .utf8) ?? Data()
        }
    }

    /// The text payload of an item. Images have no text representation, so a
    /// stable placeholder is used; JSON carries the actual PNG as base64.
    static func textContent(for item: ClipboardItem) -> String {
        switch item.kind {
        case .text, .richText:
            return item.text ?? ""
        case .html:
            return item.text ?? item.html ?? ""
        case .url:
            return item.urlString ?? item.text ?? ""
        case .color:
            return item.colorHex ?? ""
        case .file:
            return item.filePaths.joined(separator: "\n")
        case .image:
            let kb = max(1, item.byteSize / 1024)
            return "[Image · \(kb) KB]"
        }
    }

    // MARK: - Plain text

    static func plainText(items: [ClipboardItem]) -> String {
        let blocks = items.map(textContent(for:)).filter { !$0.isEmpty }
        guard !blocks.isEmpty else { return "" }
        return blocks.joined(separator: plainTextSeparator) + "\n"
    }

    // MARK: - Markdown

    static func markdown(
        items: [ClipboardItem],
        boardNames: [UUID: String],
        tagNames: [UUID: [String]]
    ) -> String {
        var lines: [String] = [
            "# Cippenheimer Export",
            "",
            "Exported \(isoDate(Date())) · \(items.count) items",
            ""
        ]
        for (index, item) in items.enumerated() {
            lines.append("## \(index + 1). \(headingTitle(for: item))")
            lines.append("")
            var meta = "- **Type:** \(item.kind.rawValue) · **Source:** \(item.sourceAppName) · **Copied:** \(isoDate(item.createdAt))"
            let boards = item.pinboardIDs.compactMap { boardNames[$0] }.sorted()
            if !boards.isEmpty {
                meta += "\n- **Pinboards:** \(boards.joined(separator: ", "))"
            }
            let tags = (tagNames[item.id] ?? []).sorted()
            if !tags.isEmpty {
                meta += "\n- **Tags:** \(tags.joined(separator: ", "))"
            }
            lines.append(meta)
            lines.append("")
            let content = textContent(for: item)
            let fence = String(repeating: "`", count: fenceLength(for: content))
            let language = item.kind == .html ? "html" : "text"
            lines.append("\(fence)\(language)")
            lines.append(content)
            lines.append(fence)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// Single-line, length-capped heading that cannot break the markdown structure.
    private static func headingTitle(for item: ClipboardItem) -> String {
        var title = item.displayTitle
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { title = item.kind.rawValue }
        if title.count > 80 {
            title = String(title.prefix(80)) + "…"
        }
        if title.hasPrefix("#") { title = "\\" + title }
        return title
    }

    /// A code fence must be longer than any backtick run inside the content.
    private static func fenceLength(for content: String) -> Int {
        var longest = 0
        var current = 0
        for character in content {
            if character == "`" {
                current += 1
                longest = max(longest, current)
            } else {
                current = 0
            }
        }
        return max(3, longest + 1)
    }

    // MARK: - JSON

    private struct ExportEnvelope: Codable {
        var app = "Cippenheimer"
        var formatVersion = 1
        var exportedAt: Date
        var itemCount: Int
        var items: [ExportItem]
    }

    private struct ExportItem: Codable {
        var id: UUID
        var kind: String
        var title: String
        var text: String?
        var url: String?
        var urlTitle: String?
        var colorHex: String?
        var filePaths: [String]
        var html: String?
        var sourceAppName: String
        var createdAt: Date
        var isPinned: Bool
        var pinboards: [String]
        var tags: [String]
        var contentHash: String
        var imagePNGBase64: String?
    }

    static func json(
        items: [ClipboardItem],
        boardNames: [UUID: String],
        tagNames: [UUID: [String]]
    ) throws -> Data {
        let exported = items.map { item in
            ExportItem(
                id: item.id,
                kind: item.kind.rawValue,
                title: item.displayTitle,
                text: item.text,
                url: item.urlString,
                urlTitle: item.urlTitle,
                colorHex: item.colorHex,
                filePaths: item.filePaths,
                html: item.html,
                sourceAppName: item.sourceAppName,
                createdAt: item.createdAt,
                isPinned: item.isPinned,
                pinboards: item.pinboardIDs.compactMap { boardNames[$0] }.sorted(),
                tags: (tagNames[item.id] ?? []).sorted(),
                contentHash: item.contentHash,
                imagePNGBase64: item.imagePNGData?.base64EncodedString()
            )
        }
        let envelope = ExportEnvelope(exportedAt: Date(), itemCount: exported.count, items: exported)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(envelope)
    }

    // MARK: - CSV

    static func csv(
        items: [ClipboardItem],
        boardNames: [UUID: String],
        tagNames: [UUID: [String]]
    ) -> String {
        let header = [
            "createdAt", "kind", "sourceApp", "title", "text", "url",
            "colorHex", "filePaths", "pinboards", "tags", "contentHash"
        ]
        var rows = [header.map(csvField).joined(separator: ",")]
        for item in items {
            let fields = [
                isoDate(item.createdAt),
                item.kind.rawValue,
                item.sourceAppName,
                item.displayTitle.replacingOccurrences(of: "\n", with: " "),
                textContent(for: item),
                item.urlString ?? "",
                item.colorHex ?? "",
                item.filePaths.joined(separator: "; "),
                item.pinboardIDs.compactMap { boardNames[$0] }.sorted().joined(separator: "; "),
                (tagNames[item.id] ?? []).sorted().joined(separator: "; "),
                item.contentHash
            ]
            rows.append(fields.map(csvField).joined(separator: ","))
        }
        // RFC 4180 uses CRLF line endings; every field is quoted.
        return rows.joined(separator: "\r\n") + "\r\n"
    }

    private static func csvField(_ value: String) -> String {
        // Neutralize spreadsheet formula injection (CWE-1236): a clipboard value
        // starting with one of these characters would otherwise be evaluated as a
        // formula when the CSV is opened in Excel/LibreOffice/Numbers.
        let dangerous = "=+-@\t\r\n＝＋－＠"
        let firstSignificant = value.first(where: { !$0.isWhitespace })
        let needsGuard = firstSignificant.map { dangerous.contains($0) } ?? false
        let safe = needsGuard ? "'" + value : value
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    // MARK: - Helpers

    private static func isoDate(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}