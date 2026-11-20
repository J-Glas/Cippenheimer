import Foundation

/// A single clipboard history entry.
struct ClipboardItem: Identifiable, Codable, Hashable {
    let id: UUID
    var kind: ClipboardItemKind
    var text: String?
    var rtfData: Data?
    var html: String?
    var urlString: String?
    var urlTitle: String?
    var faviconData: Data?
    var imagePNGData: Data?
    var filePaths: [String]
    var colorHex: String?
    var sourceBundleID: String?
    var sourceAppName: String
    var sourceColorHex: String
    var contentHash: String
    var createdAt: Date
    var isPinned: Bool
    var pinboardIDs: Set<UUID>
    var byteSize: Int

    init(
        id: UUID = UUID(),
        kind: ClipboardItemKind,
        text: String? = nil,
        rtfData: Data? = nil,
        html: String? = nil,
        urlString: String? = nil,
        urlTitle: String? = nil,
        faviconData: Data? = nil,
        imagePNGData: Data? = nil,
        filePaths: [String] = [],
        colorHex: String? = nil,
        sourceBundleID: String? = nil,
        sourceAppName: String = "Unknown App",
        sourceColorHex: String = "#6C7BFF",
        contentHash: String,
        createdAt: Date = Date(),
        isPinned: Bool = false,
        pinboardIDs: Set<UUID> = [],
        byteSize: Int = 0
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.rtfData = rtfData
        self.html = html
        self.urlString = urlString
        self.urlTitle = urlTitle
        self.faviconData = faviconData
        self.imagePNGData = imagePNGData
        self.filePaths = filePaths
        self.colorHex = colorHex
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.sourceColorHex = sourceColorHex
        self.contentHash = contentHash
        self.createdAt = createdAt
        self.isPinned = isPinned
        self.pinboardIDs = pinboardIDs
        self.byteSize = byteSize
    }

    /// Short one-line summary used in cards and search.
    var previewText: String {
        switch kind {
        case .image:
            let kb = max(1, byteSize / 1024)
            return "Image · \(kb) KB"
        case .file:
            if filePaths.count == 1 {
                return (filePaths.first as NSString?)?.lastPathComponent ?? "File"
            }
            return "\(filePaths.count) files"
        case .url:
            return urlTitle?.isEmpty == false ? urlTitle! : (urlString ?? "Link")
        case .color:
            return colorHex ?? "Color"
        case .html:
            return text ?? html ?? "HTML content"
        case .richText:
            return text ?? "Rich text"
        case .text:
            return text ?? ""
        }
    }

    /// Title displayed above the preview.
    var displayTitle: String {
        switch kind {
        case .url:
            return urlTitle?.isEmpty == false ? urlTitle! : (urlString ?? "Link")
        case .color:
            return colorHex ?? "Color"
        case .file:
            if filePaths.count == 1 {
                return (filePaths.first as NSString?)?.lastPathComponent ?? "File"
            }
            return "\(filePaths.count) files"
        case .image:
            return "Image"
        case .text, .richText, .html:
            let value = (text ?? html ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? kind.displayName : value
        }
    }

    var isEmpty: Bool {
        (text?.isEmpty ?? true)
            && (html?.isEmpty ?? true)
            && imagePNGData == nil
            && filePaths.isEmpty
            && urlString == nil
            && colorHex == nil
    }
}
