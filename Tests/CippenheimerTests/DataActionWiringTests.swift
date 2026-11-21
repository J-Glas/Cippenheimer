import AppKit
import Foundation
import Testing
@testable import Cippenheimer

/// Verifies that the export/backup/restore buttons are wired to live actions.
///
/// The panels themselves are modal, so this suite only inspects the target and
/// selector; the panel flow is exercised end to end by the E2E probe.
@MainActor
struct DataActionWiringTests {
    @Test func dataActionButtonsHaveTargetsAndSelectors() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)

        let result = onMain { () -> [(title: String, target: String, action: String, responds: Bool)] in
            let drawer = DrawerController(store: store)
            let controller = StatusItemController(
                store: store,
                drawer: drawer,
                hotkeyManager: HotkeyManager()
            )
            controller.showSettings()
            defer { controller.remove() }

            guard let content = controller.settingsWindowForTesting?.contentView else {
                return []
            }
            return descendants(of: content)
                .compactMap { $0 as? NSButton }
                .filter { $0.title.contains("Export") || $0.title.contains("Backup") }
                .map { button in
                    (
                        button.title,
                        button.target.map { String(describing: type(of: $0)) } ?? "nil",
                        button.action.map(NSStringFromSelector) ?? "nil",
                        button.action.map { controller.responds(to: $0) } ?? false
                    )
                }
        }

        #expect(!result.isEmpty, "no export/backup buttons found in the settings window")
        for button in result {
            print("DATA-ACTION \(button)")
            #expect(button.target != "nil")
            #expect(button.responds)
        }
    }
}