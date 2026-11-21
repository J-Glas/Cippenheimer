import AppKit
import Carbon.HIToolbox
import Foundation
import ServiceManagement

// MARK: - Integration notes
//
// This file is self-contained and only adds new types. The lead can adopt it
// without changing existing public contracts:
//
// 1. Global hotkey
//    - `GlobalHotkeyRegistrar` is a drop-in replacement for the internals of
//      `HotkeyManager`. Either forward `HotkeyManager.register()`/`unregister()`
//      to a private registrar, or replace `HotkeyManager` with a thin wrapper.
//    - Use `registrar.rebind(to:)` from the settings UI so the chosen shortcut
//      is persisted automatically in `UserDefaults` under
//      `Cippenheimer.globalHotkey` (JSON-encoded `HotkeyConfiguration`).
//    - Add `HotkeySettingsRowView` to the settings window, e.g. below the
//      existing "Shortcut" section. It embeds a recorder and a reset button.
//      Wire `row.onChange` to `registrar.rebind(to:)`; when rebinding fails,
//      call `row.apply(registrar.configuration ?? .default)` and
//      `row.setStatus(L10n.tr(L10nKey.hotkeyUnavailable), isError: true)` to
//      restore the previous shortcut and explain the conflict inline.
//
// 2. Launch at login
//    - Add `LaunchAtLoginSettingsView` to the settings window, e.g. below the
//      "Capture" section. It only reads `SMAppService.mainApp.status` on
//      creation and never opens System Settings.
//
// 3. Localization
//    - Add `resources: [.process("Resources")]` to the `Cippenheimer` target in
//      `Package.swift`. SwiftPM copies the `*.lproj` folders into
//      `Cippenheimer_Cippenheimer.bundle`. Either call
//      `L10n.useBundle(Bundle.module)` once at startup, or copy the `.lproj`
//      folders directly into `Cippenheimer.app/Contents/Resources` from
//      `build.sh` (then `Bundle.main` is used automatically).
//    - Keep `CFBundleDevelopmentRegion` as `en` in `Info.plist`; optionally add
//      `CFBundleLocalizations` with `en` and `de`.
//    - Replace existing user-facing literals with `L10n.tr(L10nKey.xxx)` or
//      `L10n.tr("English string")`. Format strings use `L10n.format`.
//    - `Localizable.xcstrings` is a source-tree mirror of the same keys for Xcode;
//      it is NOT shipped (build.sh copies only the `.lproj` folders). Regenerate it
//      after editing strings with `python3 scripts/sync-xcstrings.py`. Ship either
//      the `.xcstrings` file or the two `.lproj` folders, not both, because both
//      compile to `Localizable.strings` and would overwrite each other.
//
// 4. App icon
//    - Copy `Resources/AppIcon.icns` to `Contents/Resources/AppIcon.icns` in
//      `build.sh` and set `CFBundleIconFile` to `AppIcon` in `Info.plist`.
//
// No code below requests Accessibility, Input Monitoring, or any other
// permission. The hotkey uses Carbon only; launch at login uses SMAppService.

// MARK: - Localized strings

/// Small lookup helper for the `Localizable.strings` resources.
///
/// The English string doubles as the lookup key, which keeps call sites
/// readable and lets the base localization fall back to the key itself.
enum L10n {
    private static var overrideBundle: Bundle?
    private static var cachedBundle: Bundle?

    /// Overrides the bundle used for lookups. Pass `Bundle.module` when the
    /// localization resources are embedded by SwiftPM, or `nil` to reset.
    static func useBundle(_ bundle: Bundle?) {
        overrideBundle = bundle
        cachedBundle = nil
    }

    /// Bundle that contains `Localizable.strings`.
    static var bundle: Bundle {
        if let overrideBundle {
            return overrideBundle
        }
        if let cachedBundle {
            return cachedBundle
        }
        let resolved = resolveBundle()
        cachedBundle = resolved
        return resolved
    }

    private static func resolveBundle() -> Bundle {
        // SwiftPM names the generated resource bundle after the package and
        // the target, for example `Cippenheimer_Cippenheimer.bundle`.
        let candidates = [
            "Cippenheimer_Cippenheimer.bundle",
            "Cippenheimer.bundle"
        ]
        var roots: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            roots.append(resourceURL)
        }
        roots.append(Bundle.main.bundleURL)
        if let executableDirectory = Bundle.main.executableURL?.deletingLastPathComponent() {
            roots.append(executableDirectory)
        }

        for root in roots {
            for name in candidates {
                let url = root.appendingPathComponent(name, isDirectory: true)
                if let bundle = Bundle(url: url) {
                    return bundle
                }
            }
        }
        // Fallback: the `.lproj` folders were copied into the app bundle.
        return Bundle.main
    }

    /// Returns the localized string for `key`, or `key` when no translation
    /// exists.
    static func tr(_ key: String) -> String {
        bundle.localizedString(forKey: key, value: key, table: "Localizable")
    }

    /// Returns a localized format string with `arguments` substituted.
    ///
    /// Use this instead of `String(format:)` so translators can reorder the
    /// placeholders.
    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: tr(key), locale: Locale.current, arguments: arguments)
    }
}

/// Typed constants for the main user-facing strings.
///
/// The raw values are the exact keys in `Localizable.strings`. Existing code
/// can adopt them incrementally; literals keep working because the English
/// string is also the key.
enum L10nKey {
    // Menu bar
    static let openCippenheimer = "Open Cippenheimer"
    static let pauseCapture = "Pause Capture"
    static let resumeCapture = "Resume Capture"
    static let ignorePasswordsAndSecrets = "Ignore Passwords & Secrets"
    static let clearHistory = "Clear History…"
    static let revealDataFolder = "Reveal Data Folder"
    static let settings = "Settings…"
    static let quitCippenheimer = "Quit Cippenheimer"
    static let statusItemToolTip = "Cippenheimer — ⌘⇧V"

    // Settings window
    static let settingsTitle = "Cippenheimer Settings"
    static let settingsSubtitle = "Clipboard history, one shortcut away."
    static let captureSection = "Capture"
    static let pauseClipboardCapture = "Pause clipboard capture"
    static let ignorePasswordsAndSensitiveContent = "Ignore passwords and sensitive content"
    static let privacyNote = "Skips pasteboard items marked as concealed, transient or sensitive, and ignores entries copied from password managers. Existing entries from those apps are purged when this option is enabled."
    static let dataSection = "Data"
    static let autoPasteSection = "Auto-paste"
    static let statusLabel = "Status"
    static let enabledStatus = "Enabled"
    static let copyOnlyStatus = "Copy-only"
    static let autoPasteNote = "Automatic Cmd+V requires Accessibility access. Without it, Cippenheimer still copies the selected item to the clipboard and never shows a system prompt."
    static let openAccessibilitySettings = "Open Accessibility Settings"
    static let pinboardsSection = "Pinboards"
    static let pinboardsNote = "Right-click a pinboard tab, or use the … button next to the search field, to rename, recolor, or delete a pinboard."
    static let shortcutSection = "Shortcut"
    static let shortcutDescription = "⌘⇧V — open clipboard drawer"
    static let revealButton = "Reveal"
    static let storageSummary = "items.json and pinboards.json · %d items (%d pinned) · %d pinboards · stored only on this Mac"

    // History size
    static let historySizeNote = "Pinned items and pinboards are always kept. Drag the slider or type an exact number (1–999)."
    static let exactHistoryLimit = "Exact history size (1–999)"
    static let exactHistoryLimitHint = "Enter a number between 1 and 999 and press Return."
    static let unlimitedHistory = "Unlimited"
    static let unlimitedHistoryHint = "Keep every clipboard entry without a limit."
    static let itemsUnit = "items"

    // Alerts
    static let clearClipboardHistoryTitle = "Clear Clipboard History?"
    static let clearClipboardHistoryMessage = "Choose whether pinned items should be kept."
    static let clearAll = "Clear All"
    static let keepPinned = "Keep Pinned"
    static let cancel = "Cancel"
    static let okButton = "OK"
    static let rename = "Rename"
    static let delete = "Delete"

    // Export and backup
    static let exportHistory = "Export History…"
    static let backupHistory = "Backup History…"
    static let restoreBackup = "Restore Backup…"
    static let exportFormatLabel = "Format"
    static let exportScopeLabel = "Scope"
    static let allHistoryScope = "All History"
    static let exportAndBackupNote = "Export creates readable files for other apps. Backup saves everything losslessly, including images, pinboards and tags, and can be restored on any Mac."
    static let encryptBackup = "Encrypt with password"
    static let passwordLabel = "Password"
    static let confirmPasswordLabel = "Confirm"
    static let backupPasswordHint = "At least 8 characters. The password cannot be recovered."
    static let backupUnencryptedNote = "Without a password the backup contains your full clipboard history as readable text."
    static let backupPasswordMismatch = "The passwords do not match."
    static let backupPasswordTooShort = "The password must be at least 8 characters."
    static let backupSuccessTitle = "Backup Created"
    static let backupSuccessMessage = "%d items and all settings saved. Keep the file and the password in a safe place."
    static let restoreBackupTitle = "Restore Backup?"
    static let restoreBackupMessage = "Adds up to %d items, %d pinboards, %d tags and %d filters. Existing data is kept; duplicates are skipped."
    static let restoreAction = "Restore"
    static let restoreDoneTitle = "Restore Complete"
    static let restoreDoneMessage = "%d items added, %d duplicates skipped, %d pinboards, %d tags, %d filters."
    static let enterBackupPasswordTitle = "Enter Backup Password"
    static let enterBackupPasswordMessage = "This backup is encrypted."
    static let exportDoneTitle = "Export Complete"
    static let exportDoneMessage = "%d items exported as %@."
    static let backupNotABackup = "This file is not a Cippenheimer backup."
    static let backupUnsupportedVersion = "This backup was created by a newer version of Cippenheimer."
    static let backupWrongPassword = "Wrong password or damaged backup file."
    static let backupTooLarge = "This backup file is too large to restore."
    static let backupTooManyEntries = "This backup contains too many entries to restore safely."
    static let nothingToExportTitle = "No Clipboard History"
    static let nothingToExportMessage = "Copy something first, then export or back it up."

    // Settings tabs
    static let appearanceSection = "Appearance"
    static let systemSection = "System"
    static let settingsSections = "Settings sections"
    static let appearanceNote = "Choose how the drawer looks. System follows macOS."

    // Tag management
    static let tagsSection = "Tags"
    static let tagsNote = "Rename, recolor or delete tags. Changes apply immediately."
    static let manageTagsTitle = "Manage Tags"
    static let manageTagsSubtitle = "Rename, recolor or delete tags. Changes apply immediately."
    static let addTagSection = "Add Tag"
    static let addTagButton = "Add"
    static let tagCount = "%d tags"
    static let noTagsYet = "No tags yet. Create one below."
    static let tagNameLabel = "Name"
    static let tagColor = "Tag color"
    static let deleteTag = "Delete Tag"
    static let deleteTagTitle = "Delete Tag?"
    static let deleteTagMessage = "Deleting “%@” also removes it from every item."
    static let tagNameRejected = "The name is empty or already in use."
    static let doneButton = "Done"

    // Drawer
    static let allPinboard = "All"
    static let createPinboard = "Create pinboard"
    static let pinboardActions = "Pinboard actions"
    static let searchClipboard = "Search clipboard"
    static let noMatchingItems = "No matching items\nTry a different search."
    static let emptyPinboard = "This pinboard is empty\nPin an item to keep it here."
    static let emptyHistory = "Nothing copied yet\nCopy text, links, images or colors to see them here."
    static let switchToListView = "Switch to list view"
    static let switchToGridView = "Switch to grid view"
    static let justNow = "Just now"
    static let minutesAgo = "%dm ago"
    static let hoursAgo = "%dh ago"
    static let daysAgo = "%dd ago"
    static let closePreview = "Close preview"
    static let closeDrawer = "Close"
    static let closeDrawerHelp = "Closes the clipboard drawer."
    static let editText = "Edit Text…"
    static let editClipboardTextTitle = "Edit Clipboard Text"
    static let editClipboardTextMessage = "Changes replace this history entry and are copied to the clipboard."
    static let previewHint = "Press Space or Esc to close"

    // Pinboards and their menus
    static let newPinboard = "New Pinboard"
    static let renamePinboardPattern = "Rename “%@”…"
    static let changeColor = "Change Color"
    static let deletePinboardPattern = "Delete “%@”…"
    static let selectPinboardHint = "Select a pinboard to rename or delete it"
    static let clearAllHistory = "Clear All History…"
    static let renamePinboardTitle = "Rename Pinboard"
    static let renamePinboardMessage = "Enter a new name for “%@”."
    static let clearAllHistoryTitle = "Clear All History?"
    static let clearAllHistoryMessage = "This removes every clipboard item, including pinned items, from this Mac. Pinboards themselves are kept."
    static let deletePinboardTitle = "Delete Pinboard?"
    static let deletePinboardMessage = "“%@” will be deleted. Its items stay in your clipboard history but are no longer pinned to this board."

    // Colors used by the pinboard palette
    static let colorRed = "Red"
    static let colorTeal = "Teal"
    static let colorIndigo = "Indigo"
    static let colorAmber = "Amber"
    static let colorPurple = "Purple"
    static let colorBlue = "Blue"
    static let colorPink = "Pink"
    static let colorGreen = "Green"
    static let colorOrange = "Orange"
    static let colorPeriwinkle = "Periwinkle"

    // Hotkey settings
    static let globalShortcut = "Global Shortcut"
    static let hotkeyRecorder = "Hotkey recorder"
    static let hotkeyRecorderHint = "Click, then press a new key combination."
    static let hotkeyRecording = "Recording shortcut… Press Esc to cancel."
    static let hotkeyNeedsModifier = "Shortcut requires ⌘, ⌃ or ⌥."
    static let hotkeyRecorderAccessibilityHint = "Press a key combination that includes Command, Control or Option."
    static let hotkeyRegistered = "Shortcut registered."
    static let hotkeyUnavailable = "Shortcut unavailable. Another app may already use it."
    static let resetToDefault = "Reset to Default"

    // Launch at login
    static let launchAtLogin = "Launch at Login"
    static let launchAtLoginCheckbox = "Launch Cippenheimer at login"
    static let launchAtLoginAccessibilityLabel = "Login item status"
    static let launchAtLoginEnabled = "Cippenheimer starts automatically when you log in."
    static let launchAtLoginDisabled = "Cippenheimer does not start automatically."
    static let launchAtLoginRequiresApproval = "Allow Cippenheimer in System Settings > General > Login Items to finish enabling this."
    static let launchAtLoginUnavailable = "Launch at login is unavailable because Cippenheimer is not in the Applications folder."
    static let launchAtLoginMoveToApplications = "Move Cippenheimer to the Applications folder to enable launch at login."
    static let launchAtLoginNotRegistered = "macOS has not registered Cippenheimer as a login item yet. Quit the app, open it again from the Applications folder, then try again."
    static let launchAtLoginUpdateFailed = "The login item could not be updated: %@"
    static let launchAtLoginRemoveFailed = "The login item could not be removed: %@"

    // Item actions and bulk operations
    static let copy = "Copy"
    static let copyAsPlainText = "Copy as Plain Text"
    static let tags = "Tags…"
    static let createTag = "Create Tag…"
    static let manageTags = "Manage Tags…"
    static let deleteSelectedItemTitle = "Delete Selected Item?"
    static let deleteSelectedItemsTitle = "Delete %d Selected Items?"
    static let deleteSelectedMessage = "The selected clipboard items will be removed from history. This cannot be undone."
    static let deleteItemTitle = "Delete Item?"
    static let deleteItemMessage = "Remove “%@” from clipboard history?"

    // Type names and preview fallbacks
    static let textType = "Text"
    static let richTextType = "Rich Text"
    static let htmlType = "HTML"
    static let linkType = "Link"
    static let imageType = "Image"
    static let fileType = "File"
    static let colorType = "Color"
    static let colorValue = "Color value"
}

// MARK: - Hotkey configuration

/// A persisted global shortcut described in Carbon terms.
///
/// `displayString` is derived from `carbonModifiers` and `keyName`, so the
/// stored representation stays stable across releases.
struct HotkeyConfiguration: Codable, Equatable, Hashable {
    /// Carbon virtual key code, for example `kVK_ANSI_V`.
    var keyCode: UInt32
    /// Carbon modifier mask, for example `cmdKey | shiftKey`.
    var carbonModifiers: UInt32
    /// Canonical key name such as `V`, `Space` or `F5`.
    var keyName: String

    /// `UserDefaults` key used to persist the shortcut.
    static let defaultsKey = "Cippenheimer.globalHotkey"

    /// Modifiers that are considered a deliberate shortcut prefix. Shift alone
    /// is not enough because it would swallow ordinary typing.
    static let primaryModifierMask = UInt32(cmdKey | controlKey | optionKey)

    /// Key codes that only represent a modifier key.
    static let modifierKeyCodes: Set<UInt32> = [
        UInt32(kVK_Command), UInt32(kVK_RightCommand),
        UInt32(kVK_Shift), UInt32(kVK_RightShift),
        UInt32(kVK_Option), UInt32(kVK_RightOption),
        UInt32(kVK_Control), UInt32(kVK_RightControl),
        UInt32(kVK_CapsLock)
    ]

    /// The default shortcut, ⌘⇧V.
    static let `default` = HotkeyConfiguration(
        keyCode: UInt32(kVK_ANSI_V),
        carbonModifiers: UInt32(cmdKey | shiftKey),
        keyName: "V"
    )

    init(keyCode: UInt32, carbonModifiers: UInt32, keyName: String) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.keyName = keyName
    }

    /// Builds a configuration from a recorded key event. Returns `nil` for
    /// modifier-only presses, Escape, and combinations without ⌘, ⌃ or ⌥.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let modifiers = Self.carbonModifiers(from: flags)
        guard modifiers & Self.primaryModifierMask != 0 else { return nil }

        let code = UInt32(event.keyCode)
        guard code != UInt32(kVK_Escape) else { return nil }
        guard !Self.modifierKeyCodes.contains(code) else { return nil }

        let name = Self.keyName(for: code, event: event)
        guard !name.isEmpty else { return nil }

        self.init(keyCode: code, carbonModifiers: modifiers, keyName: name)
    }

    /// Human-readable shortcut such as `⌘⇧V`.
    ///
    /// The order matches the strings used elsewhere in Cippenheimer, with Command
    /// first, so the default shortcut reads exactly `⌘⇧V`.
    var displayString: String {
        var value = ""
        if carbonModifiers & UInt32(cmdKey) != 0 { value += "⌘" }
        if carbonModifiers & UInt32(controlKey) != 0 { value += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { value += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { value += "⇧" }
        return value + keyName
    }

    /// Whether the shortcut is safe to register.
    var isValid: Bool {
        !keyName.isEmpty
            && carbonModifiers & Self.primaryModifierMask != 0
            && !Self.modifierKeyCodes.contains(keyCode)
            && keyCode != UInt32(kVK_Escape)
    }

    /// Converts AppKit modifier flags into a Carbon modifier mask.
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        return mask
    }

    /// Loads the persisted shortcut, falling back to the default.
    static func load(from defaults: UserDefaults = .standard) -> HotkeyConfiguration {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(HotkeyConfiguration.self, from: data),
              decoded.isValid else {
            return .default
        }
        return decoded
    }

    /// Persists the shortcut so it survives relaunches.
    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    private static func keyName(for keyCode: UInt32, event: NSEvent) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "Return"
        case kVK_ANSI_KeypadEnter: return "Enter"
        case kVK_Tab: return "Tab"
        case kVK_Delete: return "Delete"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        default: break
        }

        if let functionName = functionKeyNames[Int(keyCode)] {
            return functionName
        }

        let characters = event.charactersIgnoringModifiers ?? ""
        let trimmed = characters.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.uppercased()
    }

    private static let functionKeyNames: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4",
        kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16",
        kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"
    ]
}

// MARK: - Global hotkey registrar

/// Registers a single global shortcut with the Carbon hotkey API.
///
/// The class is reusable by the existing `HotkeyManager`: it can be registered,
/// rebound and unregistered repeatedly. It never asks for Input Monitoring or
/// Accessibility access, and always delivers `onHotkey` on the main thread.
final class GlobalHotkeyRegistrar {
    /// Invoked on the main thread when the registered shortcut is pressed.
    var onHotkey: (() -> Void)?

    /// Currently registered shortcut, if any.
    private(set) var configuration: HotkeyConfiguration?

    /// Whether `RegisterEventHotKey` succeeded for `configuration`.
    private(set) var isRegistered = false

    /// Result of the most recent Carbon registration attempt.
    private(set) var lastRegistrationStatus: OSStatus = noErr

    private static let signature: OSType = 0x5043484B // 'PCHK'
    private static let hotKeyID: UInt32 = 7

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    private static let eventHandler: EventHandlerUPP = { _, event, userData in
        guard let event, let userData else { return noErr }
        let registrar = Unmanaged<GlobalHotkeyRegistrar>.fromOpaque(userData).takeUnretainedValue()
        registrar.handleHotKeyEvent(event)
        return noErr
    }

    init(configuration: HotkeyConfiguration? = nil) {
        self.configuration = configuration
    }

    deinit {
        unregister()
    }

    /// Registers `configuration`, or the current/persisted shortcut when `nil`.
    ///
    /// Repeated calls with the same shortcut are idempotent and return `true`.
    /// If a new shortcut cannot be registered, the previous one is restored.
    @discardableResult
    func register(_ configuration: HotkeyConfiguration? = nil) -> Bool {
        let target = configuration ?? self.configuration ?? HotkeyConfiguration.load()
        guard target.isValid else {
            lastRegistrationStatus = OSStatus(paramErr)
            return false
        }

        if isRegistered, self.configuration == target {
            return true
        }

        let previous = self.configuration.flatMap { $0.isValid ? $0 : nil }
        releaseHotKey()

        if let ref = activate(target) {
            hotKeyRef = ref
            self.configuration = target
            isRegistered = true
            target.save()
            return true
        }

        // Restore the previous shortcut so the app stays usable.
        if let previous, let ref = activate(previous) {
            hotKeyRef = ref
            self.configuration = previous
            isRegistered = true
        } else {
            self.configuration = nil
            isRegistered = false
            removeEventHandler()
        }
        return false
    }

    /// Registers a different shortcut immediately and persists it on success.
    @discardableResult
    func rebind(to configuration: HotkeyConfiguration) -> Bool {
        register(configuration)
    }

    /// Removes the shortcut registration and the Carbon event handler.
    func unregister() {
        releaseHotKey()
        removeEventHandler()
        isRegistered = false
        lastRegistrationStatus = noErr
    }

    // MARK: Carbon plumbing

    private func activate(_ configuration: HotkeyConfiguration) -> EventHotKeyRef? {
        guard installEventHandler() else { return nil }

        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyID)
        let status = RegisterEventHotKey(
            configuration.keyCode,
            configuration.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        lastRegistrationStatus = status

        guard status == noErr, let ref else { return nil }
        return ref
    }

    private func installEventHandler() -> Bool {
        if eventHandlerRef != nil {
            return true
        }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.eventHandler,
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandlerRef
        )
        lastRegistrationStatus = status

        guard status == noErr else {
            eventHandlerRef = nil
            return false
        }
        return true
    }

    private func releaseHotKey() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }

    private func removeEventHandler() {
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    private func handleHotKeyEvent(_ event: EventRef) {
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )

        guard status == noErr,
              hotKeyID.signature == Self.signature,
              hotKeyID.id == Self.hotKeyID else {
            return
        }

        DispatchQueue.main.async { [weak self] in
            self?.onHotkey?()
        }
    }
}

// MARK: - Hotkey recorder

/// A button-like control that records a local key combination.
///
/// Recording uses the normal responder chain (`keyDown` and
/// `performKeyEquivalent`); it never installs a global monitor.
final class HotkeyRecorderView: NSView {
    /// Called after a new valid shortcut has been captured.
    var onChange: ((HotkeyConfiguration) -> Void)?
    /// Called when recording starts or stops.
    var onRecordingChanged: ((Bool) -> Void)?

    private(set) var configuration: HotkeyConfiguration
    private(set) var isRecording = false

    private let label = NSTextField(labelWithString: "")

    init(configuration: HotkeyConfiguration = .default) {
        self.configuration = configuration
        super.init(frame: .zero)
        commonInit()
    }

    override init(frame frameRect: NSRect) {
        self.configuration = .default
        super.init(frame: frameRect)
        commonInit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override var canBecomeKeyView: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 168, height: 28)
    }

    override var isFlipped: Bool { false }

    /// Replaces the displayed shortcut. The callback only fires when
    /// `notify` is `true` and the value actually changes.
    func setConfiguration(_ configuration: HotkeyConfiguration, notify: Bool = true) {
        let changed = self.configuration != configuration
        self.configuration = configuration
        updatePresentation()
        guard notify, changed else { return }
        onChange?(configuration)
    }

    /// Starts capturing the next key press.
    func beginRecording() {
        guard !isRecording else { return }
        isRecording = true
        window?.makeFirstResponder(self)
        updatePresentation()
        onRecordingChanged?(true)
    }

    /// Stops capturing without changing the shortcut.
    func cancelRecording() {
        guard isRecording else { return }
        isRecording = false
        updatePresentation()
        onRecordingChanged?(false)
    }

    // MARK: Setup

    private func commonInit() {
        wantsLayer = true
        focusRingType = .none

        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.isEditable = false
        label.isSelectable = false
        label.isBordered = false
        label.drawsBackground = false
        label.setAccessibilityElement(false)
        addSubview(label)

        toolTip = L10n.tr(L10nKey.hotkeyRecorderHint)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(L10n.tr(L10nKey.hotkeyRecorder))
        setAccessibilityHelp(L10n.tr(L10nKey.hotkeyRecorderAccessibilityHint))

        updatePresentation()
    }

    // MARK: Interaction

    override func mouseDown(with event: NSEvent) {
        if isRecording {
            return
        }
        beginRecording()
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            // Accessibility: Space or Return starts recording when the control
            // is focused, matching the behavior of a regular button.
            switch Int(event.keyCode) {
            case kVK_Space, kVK_Return, kVK_ANSI_KeypadEnter:
                beginRecording()
            default:
                super.keyDown(with: event)
            }
            return
        }
        handleRecordedEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording else {
            return super.performKeyEquivalent(with: event)
        }
        handleRecordedEvent(event)
        return true
    }

    override func resignFirstResponder() -> Bool {
        if isRecording {
            cancelRecording()
        }
        return super.resignFirstResponder()
    }

    override func cancelOperation(_ sender: Any?) {
        if isRecording {
            cancelRecording()
        } else {
            super.cancelOperation(sender)
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    private func handleRecordedEvent(_ event: NSEvent) {
        // Escape cancels without a modifier, so check it before validation.
        if event.keyCode == UInt16(kVK_Escape) {
            cancelRecording()
            return
        }

        guard let captured = HotkeyConfiguration(event: event) else {
            NSSound.beep()
            return
        }

        configuration = captured
        isRecording = false
        updatePresentation()
        onRecordingChanged?(false)
        onChange?(captured)
    }

    // MARK: Presentation

    private func updatePresentation() {
        label.stringValue = isRecording
            ? L10n.tr(L10nKey.hotkeyRecording)
            : configuration.displayString
        setAccessibilityValue(label.stringValue)
        setAccessibilityEnabled(true)
        needsDisplay = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 12
        label.frame = NSRect(
            x: inset,
            y: (bounds.height - 18) / 2,
            width: max(0, bounds.width - inset * 2),
            height: 18
        )
    }

    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let accent = NSColor.controlAccentColor

        layer?.cornerRadius = 7
        layer?.borderWidth = isRecording ? 2 : 1
        layer?.borderColor = (isRecording
            ? accent
            : (dark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.12))).cgColor
        layer?.backgroundColor = (dark
            ? NSColor.white.withAlphaComponent(isRecording ? 0.14 : 0.08)
            : NSColor.white.withAlphaComponent(isRecording ? 0.95 : 0.65)).cgColor

        label.textColor = isRecording ? .secondaryLabelColor : .labelColor
        label.font = .systemFont(ofSize: 13, weight: isRecording ? .regular : .medium)
    }
}

/// Settings row with a shortcut recorder, a reset button and inline feedback.
final class HotkeySettingsRowView: NSView {
    /// Called when the recorder captures a new shortcut or the user resets it.
    var onChange: ((HotkeyConfiguration) -> Void)?

    private let titleLabel = NSTextField(labelWithString: L10n.tr(L10nKey.globalShortcut))
    private let hintLabel = NSTextField(wrappingLabelWithString: L10n.tr(L10nKey.hotkeyRecorderHint))
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let recorder: HotkeyRecorderView
    private let resetButton: NSButton

    init(
        configuration: HotkeyConfiguration = .default,
        onChange: ((HotkeyConfiguration) -> Void)? = nil
    ) {
        self.recorder = HotkeyRecorderView(configuration: configuration)
        self.resetButton = NSButton(
            title: L10n.tr(L10nKey.resetToDefault),
            target: nil,
            action: nil
        )
        self.onChange = onChange
        super.init(frame: .zero)

        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)

        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.maximumNumberOfLines = 3

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 2
        statusLabel.isHidden = true

        resetButton.bezelStyle = .rounded
        resetButton.controlSize = .small
        resetButton.target = self
        resetButton.action = #selector(resetPressed)
        resetButton.setAccessibilityHelp(L10n.tr(L10nKey.resetToDefault))

        recorder.onChange = { [weak self] configuration in
            guard let self else { return }
            self.setStatus(L10n.tr(L10nKey.hotkeyRegistered), isError: false)
            self.onChange?(configuration)
        }

        let row = NSStackView(views: [recorder, resetButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [titleLabel, row, hintLabel, statusLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            recorder.widthAnchor.constraint(equalToConstant: 168),
            recorder.heightAnchor.constraint(equalToConstant: 28),
            hintLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var configuration: HotkeyConfiguration { recorder.configuration }

    /// Applies a shortcut without recording it, for example to revert after a
    /// failed `GlobalHotkeyRegistrar.rebind(to:)` attempt.
    func apply(_ configuration: HotkeyConfiguration, notify: Bool = false) {
        recorder.cancelRecording()
        recorder.setConfiguration(configuration, notify: notify)
    }

    /// Shows inline feedback below the recorder.
    func setStatus(_ text: String, isError: Bool) {
        statusLabel.stringValue = text
        statusLabel.textColor = isError ? .systemRed : .secondaryLabelColor
        statusLabel.isHidden = text.isEmpty
        statusLabel.setAccessibilityLabel(text)
    }

    @objc private func resetPressed() {
        recorder.cancelRecording()
        recorder.setConfiguration(.default)
        setStatus(L10n.tr(L10nKey.hotkeyRegistered), isError: false)
    }
}

// MARK: - Launch at login

/// Errors surfaced by `LaunchAtLoginManager`.
enum LaunchAtLoginError: LocalizedError, Equatable {
    case notInApplications
    case registrationFailed(String)
    case unregistrationFailed(String)

    var errorDescription: String? {
        switch self {
        case .notInApplications:
            return L10n.tr(L10nKey.launchAtLoginUnavailable)
        case .registrationFailed(let detail):
            return L10n.format(L10nKey.launchAtLoginUpdateFailed, detail)
        case .unregistrationFailed(let detail):
            return L10n.format(L10nKey.launchAtLoginRemoveFailed, detail)
        }
    }
}

/// Wraps `SMAppService.mainApp` without ever opening System Settings.
///
/// Registration may leave the item in the `requiresApproval` state; the
/// settings view explains that state instead of prompting or navigating away.
final class LaunchAtLoginManager {
    /// Effective user-facing state of the login item.
    enum State: Equatable {
        case enabled
        case disabled
        case requiresApproval
        case unavailable
        case failed(String)
    }

    /// Called after a successful or failed state change.
    var onStateChanged: (() -> Void)?

    private let service: SMAppService
    private(set) var lastErrorMessage: String?

    init(service: SMAppService = .mainApp) {
        self.service = service
    }

    /// `true` only when macOS reports the login item as enabled.
    var isEnabled: Bool {
        service.status == .enabled
    }

    /// Raw `SMAppService` status.
    var systemStatus: SMAppService.Status {
        service.status
    }

    /// Raw `SMAppService` status, matching the requested API name.
    var status: SMAppService.Status {
        service.status
    }

    /// Consolidated state used by the settings view.
    var state: State {
        switch service.status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered:
            // Running from a build folder or a disk image cannot register a
            // login item. Report that without calling into `SMAppService`.
            guard Self.isInApplicationsFolder else {
                return .unavailable
            }
            if let lastErrorMessage {
                return .failed(lastErrorMessage)
            }
            return .disabled
        case .notFound:
            // The app is in Applications but LaunchServices has not registered
            // it yet (typical after replacing the bundle while running). The
            // "move to Applications" hint would be wrong here.
            guard Self.isInApplicationsFolder else {
                return .unavailable
            }
            return .failed(L10n.tr(L10nKey.launchAtLoginNotRegistered))
        @unknown default:
            return .unavailable
        }
    }

    /// Whether the running bundle lives in a standard Applications folder.
    var isInApplications: Bool {
        Self.isInApplicationsFolder
    }

    /// Enables or disables the login item.
    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            guard !isEnabled else { return }
            try register()
        } else {
            guard service.status != .notRegistered else { return }
            try unregister()
        }
    }

    /// Registers the main app as a login item.
    ///
    /// The app must live in an Applications folder; otherwise a descriptive
    /// error is thrown without touching `SMAppService`.
    func register() throws {
        guard Self.isInApplicationsFolder else {
            lastErrorMessage = L10n.tr(L10nKey.launchAtLoginUnavailable)
            notifyStateChanged()
            throw LaunchAtLoginError.notInApplications
        }

        // The user already declined once; macOS keeps the item pending until it
        // is approved in System Settings. Do not re-trigger the system flow.
        guard service.status != .requiresApproval else { return }

        do {
            try service.register()
            lastErrorMessage = nil
        } catch {
            let message = L10n.format(L10nKey.launchAtLoginUpdateFailed, error.localizedDescription)
            lastErrorMessage = message
            notifyStateChanged()
            throw LaunchAtLoginError.registrationFailed(error.localizedDescription)
        }
        notifyStateChanged()
    }

    /// Removes the login item registration.
    func unregister() throws {
        do {
            try service.unregister()
            lastErrorMessage = nil
        } catch {
            let message = L10n.format(L10nKey.launchAtLoginRemoveFailed, error.localizedDescription)
            lastErrorMessage = message
            notifyStateChanged()
            throw LaunchAtLoginError.unregistrationFailed(error.localizedDescription)
        }
        notifyStateChanged()
    }

    /// Whether the running bundle lives in a standard Applications folder.
    static var isInApplicationsFolder: Bool {
        let path = Bundle.main.bundleURL.standardizedFileURL.path
        let systemFolders = ["/Applications/", "/System/Applications/"]
        if systemFolders.contains(where: { path.hasPrefix($0) }) {
            return true
        }
        let userApplications = FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
            .standardizedFileURL
            .path + "/"
        return path.hasPrefix(userApplications)
    }

    private func notifyStateChanged() {
        onStateChanged?()
    }
}

/// Settings control for the login item.
final class LaunchAtLoginSettingsView: NSView {
    private let manager: LaunchAtLoginManager
    private let checkbox: NSButton
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let hintLabel = NSTextField(wrappingLabelWithString: "")

    init(manager: LaunchAtLoginManager = LaunchAtLoginManager()) {
        self.manager = manager
        self.checkbox = NSButton(
            checkboxWithTitle: L10n.tr(L10nKey.launchAtLoginCheckbox),
            target: nil,
            action: nil
        )
        super.init(frame: .zero)

        checkbox.target = self
        checkbox.action = #selector(toggleLoginItem(_:))
        checkbox.setAccessibilityLabel(L10n.tr(L10nKey.launchAtLoginCheckbox))
        checkbox.setAccessibilityHelp(L10n.tr(L10nKey.launchAtLoginAccessibilityLabel))

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 3

        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.maximumNumberOfLines = 3
        hintLabel.stringValue = L10n.tr(L10nKey.launchAtLoginMoveToApplications)
        hintLabel.isHidden = true

        let stack = NSStackView(views: [checkbox, statusLabel, hintLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            hintLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        manager.onStateChanged = { [weak self] in
            self?.refresh()
        }
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Re-reads the login item state and updates all labels.
    func refresh() {
        checkbox.state = manager.isEnabled ? .on : .off

        switch manager.state {
        case .enabled:
            checkbox.isEnabled = true
            statusLabel.stringValue = L10n.tr(L10nKey.launchAtLoginEnabled)
            statusLabel.textColor = .secondaryLabelColor
            hintLabel.isHidden = true
        case .disabled:
            checkbox.isEnabled = true
            statusLabel.stringValue = L10n.tr(L10nKey.launchAtLoginDisabled)
            statusLabel.textColor = .secondaryLabelColor
            hintLabel.isHidden = true
        case .requiresApproval:
            checkbox.isEnabled = true
            statusLabel.stringValue = L10n.tr(L10nKey.launchAtLoginRequiresApproval)
            statusLabel.textColor = .systemOrange
            hintLabel.isHidden = true
        case .unavailable:
            checkbox.isEnabled = false
            checkbox.state = .off
            statusLabel.stringValue = L10n.tr(L10nKey.launchAtLoginUnavailable)
            statusLabel.textColor = .secondaryLabelColor
            hintLabel.isHidden = false
        case .failed(let message):
            checkbox.isEnabled = true
            statusLabel.stringValue = message
            statusLabel.textColor = .systemRed
            hintLabel.isHidden = manager.isInApplications
        }

        statusLabel.setAccessibilityLabel(statusLabel.stringValue)
        checkbox.setAccessibilityValue(checkbox.state == .on ? "1" : "0")
    }

    @objc private func toggleLoginItem(_ sender: NSButton) {
        let desired = sender.state == .on
        sender.isEnabled = false
        defer {
            sender.isEnabled = true
            refresh()
        }

        do {
            try manager.setEnabled(desired)
        } catch {
            statusLabel.stringValue = error.localizedDescription
            statusLabel.textColor = .systemRed
            statusLabel.setAccessibilityLabel(statusLabel.stringValue)
        }
    }
}
