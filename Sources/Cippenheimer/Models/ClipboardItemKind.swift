import Foundation

/// The kind of content stored in a clipboard history item.
enum ClipboardItemKind: String, Codable, CaseIterable, Hashable {
    case text
    case richText
    case html
    case url
    case image
    case file
    case color

    /// A compact label shown in the card badge.
    var displayName: String {
        switch self {
        case .text: return L10n.tr(L10nKey.textType)
        case .richText: return L10n.tr(L10nKey.richTextType)
        case .html: return L10n.tr(L10nKey.htmlType)
        case .url: return L10n.tr(L10nKey.linkType)
        case .image: return L10n.tr(L10nKey.imageType)
        case .file: return L10n.tr(L10nKey.fileType)
        case .color: return L10n.tr(L10nKey.colorType)
        }
    }

    /// SF Symbol used by the card badge.
    var symbolName: String {
        switch self {
        case .text: return "text.alignleft"
        case .richText: return "textformat"
        case .html: return "chevron.left.forwardslash.chevron.right"
        case .url: return "link"
        case .image: return "photo"
        case .file: return "doc"
        case .color: return "paintpalette"
        }
    }

    /// Sort priority for stable ordering when items share a timestamp.
    var sortPriority: Int {
        switch self {
        case .image: return 6
        case .file: return 5
        case .color: return 4
        case .url: return 3
        case .html: return 2
        case .richText: return 1
        case .text: return 0
        }
    }
}
