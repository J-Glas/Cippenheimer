import AppKit
import Foundation

/// User-selectable presentation of the drawer.
///
/// `system` follows macOS; `light` and `dark` pin the drawer so it stays readable
/// next to any wallpaper. The choice is persisted and applied to the panel, which
/// makes every dynamic color inside the drawer resolve consistently.
enum DrawerAppearancePreference: String, CaseIterable {
    case system
    case light
    case dark

    static let defaultsKey = "Cippenheimer.drawerAppearance"

    /// Posted after the preference changed so an open drawer can re-apply it.
    static let didChangeNotification = Notification.Name("Cippenheimer.drawerAppearanceDidChange")

    static var current: DrawerAppearancePreference {
        guard let raw = UserDefaults.standard.string(forKey: defaultsKey),
              let preference = DrawerAppearancePreference(rawValue: raw) else {
            return .system
        }
        return preference
    }

    /// Persists the preference and notifies observers.
    static func store(_ preference: DrawerAppearancePreference) {
        UserDefaults.standard.set(preference.rawValue, forKey: defaultsKey)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    /// `nil` means "inherit the system appearance".
    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    var displayName: String {
        switch self {
        case .system: return L10n.tr("System")
        case .light: return L10n.tr("Light")
        case .dark: return L10n.tr("Dark")
        }
    }
}
