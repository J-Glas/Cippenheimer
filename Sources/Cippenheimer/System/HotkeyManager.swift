import Foundation

/// Registers the configurable global shortcut through the Carbon hotkey API.
///
/// This wrapper delegates to `GlobalHotkeyRegistrar`, which supports dynamic
/// rebinding from the settings window. Carbon hotkeys do not require Input
/// Monitoring or Accessibility permission and never trigger a system prompt.
final class HotkeyManager {
    private let registrar = GlobalHotkeyRegistrar()

    /// Invoked on the main thread when the registered shortcut is pressed.
    var onHotkey: (() -> Void)? {
        get { registrar.onHotkey }
        set { registrar.onHotkey = newValue }
    }

    /// The shortcut currently registered, or the persisted default.
    var configuration: HotkeyConfiguration {
        registrar.configuration ?? HotkeyConfiguration.load()
    }

    deinit {
        unregister()
    }

    /// Registers the persisted shortcut. Repeated calls are safe.
    @discardableResult
    func register() -> Bool {
        registrar.register(HotkeyConfiguration.load())
    }

    /// Dynamically rebinds the shortcut and persists it on success.
    @discardableResult
    func rebind(to configuration: HotkeyConfiguration) -> Bool {
        let success = registrar.rebind(to: configuration)
        if success {
            configuration.save()
        }
        return success
    }

    func unregister() {
        registrar.unregister()
    }
}
