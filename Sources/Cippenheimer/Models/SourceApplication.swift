import AppKit
import Foundation

/// A source application that contributed a clipboard item.
struct SourceApplication: Codable, Hashable {
    var bundleID: String?
    var name: String
    var colorHex: String

    /// Fallback palette used to give each application a stable accent color.
    private static let palette: [String] = [
        "#FF6B6B", "#4ECDC4", "#5567FF", "#FFB84D", "#9B5DE5",
        "#00BBF9", "#F15BB5", "#00C896", "#FF8C42", "#6C7BFF"
    ]

    static func make(bundleID: String?, name: String?) -> SourceApplication {
        let resolvedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = (resolvedName?.isEmpty == false) ? resolvedName! : "Unknown App"
        let seed = bundleID ?? displayName
        let color = palette[stableIndex(for: seed, modulo: palette.count)]
        return SourceApplication(bundleID: bundleID, name: displayName, colorHex: color)
    }

    /// Captures the currently frontmost application without prompting for permissions.
    static func current() -> SourceApplication {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return make(bundleID: nil, name: "Unknown App")
        }
        return make(bundleID: app.bundleIdentifier, name: app.localizedName)
    }

    /// Deterministic, process-independent hash used for palette selection.
    private static func stableIndex(for value: String, modulo: Int) -> Int {
        var hash: UInt64 = 1469598103934665603
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return Int(hash % UInt64(max(modulo, 1)))
    }
}
