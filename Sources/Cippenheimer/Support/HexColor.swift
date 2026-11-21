import AppKit
import Foundation

/// Color helpers shared by storage, cards and the drawer.
enum HexColor {
    /// Returns a normalized `#RRGGBB` string when the input is a HEX or RGB color.
    static func normalized(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        if let hex = parseHex(value) {
            return hex
        }
        if let rgb = parseRGB(value) {
            return rgb
        }
        return nil
    }

    /// Parses `#RGB`, `#RRGGBB` and `#RRGGBBAA`.
    static func parseHex(_ value: String) -> String? {
        var candidate = value
        guard candidate.hasPrefix("#") else { return nil }
        candidate.removeFirst()
        guard candidate.count == 3 || candidate.count == 6 || candidate.count == 8 else { return nil }
        guard candidate.allSatisfy({ $0.isHexDigit }) else { return nil }

        if candidate.count == 3 {
            let chars = Array(candidate)
            candidate = "\(chars[0])\(chars[0])\(chars[1])\(chars[1])\(chars[2])\(chars[2])"
        } else if candidate.count == 8 {
            candidate = String(candidate.prefix(6))
        }
        return "#\(candidate.uppercased())"
    }

    /// Parses `rgb(r, g, b)` and `rgba(r, g, b, a)` with 0...255 channels.
    static func parseRGB(_ value: String) -> String? {
        let lowered = value.lowercased()
        guard lowered.hasPrefix("rgb(") || lowered.hasPrefix("rgba(") else { return nil }
        guard let open = value.firstIndex(of: "("), let close = value.lastIndex(of: ")"), open < close else {
            return nil
        }
        let inner = value[value.index(after: open)..<close]
        let components = inner.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard components.count == 3 || components.count == 4 else { return nil }
        var channels: [Int] = []
        for component in components.prefix(3) {
            guard let number = Double(component), number >= 0, number <= 255 else { return nil }
            channels.append(Int(number.rounded()))
        }
        return String(format: "#%02X%02X%02X", channels[0], channels[1], channels[2])
    }

    static func nsColor(_ hex: String, fallback: NSColor = .systemBlue) -> NSColor {
        guard let normalized = normalized(hex) ?? parseHex(hex) else { return fallback }
        let digits = normalized.dropFirst()
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return fallback }
        let red = CGFloat((value >> 16) & 0xFF) / 255.0
        let green = CGFloat((value >> 8) & 0xFF) / 255.0
        let blue = CGFloat(value & 0xFF) / 255.0
        return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1.0)
    }

    /// Formats a color as `#RRGGBB` in the sRGB color space.
    static func hexString(from color: NSColor) -> String {
        guard let rgb = color.usingColorSpace(.sRGB) else { return "#000000" }
        let red = Int((rgb.redComponent * 255).rounded())
        let green = Int((rgb.greenComponent * 255).rounded())
        let blue = Int((rgb.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", red, green, blue)
    }
}
