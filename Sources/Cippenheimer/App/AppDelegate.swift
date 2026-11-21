import AppKit
import Foundation

/// Wires the storage engine, overlay UI and system integrations together.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var store: ClipboardStore!
    private(set) var drawer: DrawerController!
    private(set) var hotkeyManager: HotkeyManager!
    private(set) var pasteService: PasteService!
    private(set) var statusItemController: StatusItemController!
    private(set) var retentionManager: RetentionManager!

    private var e2eRunner: E2ETestRunner?
    private var settingsObserver: NSObjectProtocol?
    private let isE2EMode = CommandLine.arguments.contains("--e2e-test")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        if CommandLine.arguments.contains("--benchmark-drawer") {
            exit(DrawerBenchmark.run())
        }

        let storageDirectory = isE2EMode ? AppPaths.e2eDirectory : ClipboardStore.defaultDirectory
        if isE2EMode {
            // E2E runs from a temporary app path after folder renames; use an
            // ephemeral encryption key so Keychain path ACLs cannot block tests.
            StoreCipher.shared.useInMemoryKeyForTesting()
            try? FileManager.default.removeItem(at: storageDirectory)
            try? AppPaths.ensureDirectory(storageDirectory)
        }

        // Encrypt legacy plaintext stores before ClipboardStore reads them.
        let migration = StoreCipher.shared.migrateStore(at: storageDirectory)
        if migration.hasFailures {
            for failure in migration.failures {
                NSLog(
                    "Cippenheimer: encryption migration failed for "
                        + "\(failure.url.lastPathComponent): \(failure.error)"
                )
            }
        }

        store = ClipboardStore(storageDirectory: storageDirectory)
        drawer = DrawerController(store: store)
        hotkeyManager = HotkeyManager()
        pasteService = PasteService()
        statusItemController = StatusItemController(
            store: store,
            drawer: drawer,
            hotkeyManager: hotkeyManager
        )
        store.delegate = self

        retentionManager = RetentionManager(store: store)
        retentionManager.onCleanup = { result in
            NSLog("Cippenheimer: retention removed \(result.removedCount) item(s)")
        }
        statusItemController.retentionManager = retentionManager

        if isE2EMode {
            let runner = E2ETestRunner(store: store, drawer: drawer)
            e2eRunner = runner
            runner.run { code in
                exit(code)
            }
            return
        }

        ThumbnailCache.removeLegacyPreviews()
        store.start()
        retentionManager.start()

        statusItemController.onOpenDrawer = { [weak self] in
            self?.toggleDrawer()
        }
        statusItemController.install()

        drawer.onSelect = { [weak self] item in
            self?.performDirectPaste(item)
        }
        drawer.onClose = { [weak self] in
            _ = self?.pasteService.restorePreviousApplication()
        }

        hotkeyManager.onHotkey = { [weak self] in
            self?.toggleDrawer()
        }
        _ = hotkeyManager.register()

        // Explain the shortcut and the privacy model on the very first launch.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            OnboardingWindowController.presentIfNeeded(hotkey: self.hotkeyManager.configuration)
        }

        // Render the drawer once off screen so the first hotkey press is as fast
        // as every later one.
        DispatchQueue.main.async { [weak self] in
            self?.drawer.prewarm()
        }

        // Lets other components ask for the settings window without linking to
        // `StatusItemController` directly.
        settingsObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("Cippenheimer.openSettings"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.statusItemController?.showSettings()
        }

        NSLog("Cippenheimer started (storage: \(storageDirectory.path))")
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
            self.settingsObserver = nil
        }
        hotkeyManager?.unregister()
        retentionManager?.stop()
        statusItemController?.remove()
        store?.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - Drawer

    private func toggleDrawer() {
        if drawer.isVisible {
            drawer.hide()
            return
        }
        Self.openDrawer(drawer, pasteService: pasteService)
    }

    /// Shared by the Carbon hotkey handler and the packaged performance probe.
    static func openDrawer(_ drawer: DrawerController, pasteService: PasteService) {
        pasteService.rememberFrontmostApplication()
        drawer.show()
    }

    private func performDirectPaste(_ item: ClipboardItem) {
        drawer.hide()

        // Copies the item, restores the previous application and schedules
        // Cmd+V only when Accessibility access is already granted.
        _ = pasteService.paste(item: item)
        store.noteOwnWrite(changeCount: NSPasteboard.general.changeCount)
    }
}

extension AppDelegate: ClipboardStoreDelegate {
    func clipboardStoreDidChange(_ store: ClipboardStore) {
        drawer?.refresh()
    }
}
