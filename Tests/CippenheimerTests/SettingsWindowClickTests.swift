import AppKit
import Foundation
import Testing
@testable import Cippenheimer

/// Regression test for the settings window's background-drag hit test.
///
/// `SettingsWindow` starts a window drag for clicks on non-interactive content.
/// The hit test must run in the window's base coordinate space (the content
/// view's superview space). Converting into the content view's own flipped space
/// first shifted every point by the content height, so clicks in the lower half
/// of the window hit the background and were swallowed as drags — the
/// export/backup/restore buttons looked dead while `performClick` still worked.
///
/// This checks the exact production decision function for every visible control.
/// The full sheet flow is covered by the E2E button-flow probe, and a real mouse
/// click procedure is documented in `docs/DEBUGGING.md`.
@MainActor
struct SettingsWindowClickTests {
    @Test func visibleControlsDoNotStartAWindowDrag() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)

        let failures = onMain { () -> [String] in
            let drawer = DrawerController(store: store)
            let controller = StatusItemController(
                store: store,
                drawer: drawer,
                hotkeyManager: HotkeyManager()
            )
            controller.showSettings()
            defer { controller.remove() }
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))

            guard let window = controller.settingsWindowForTesting,
                  let content = window.contentView else {
                return ["settings window did not open"]
            }
            func allViews(_ view: NSView) -> [NSView] {
                [view] + view.subviews.flatMap(allViews)
            }
            var failures: [String] = []
            let segmented: NSSegmentedControl? = allViews(content)
                .compactMap { (view: NSView) -> NSSegmentedControl? in
                    view as? NSSegmentedControl
                }
                .first { $0.segmentCount == 4 }
            // Check every tab: hidden tab content has an empty visibleRect and
            // would otherwise be skipped entirely.
            let tabCount = segmented?.segmentCount ?? 1
            for tab in 0..<tabCount {
                if let segmented {
                    segmented.selectedSegment = tab
                    segmented.sendAction(segmented.action, to: segmented.target)
                    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                    content.layoutSubtreeIfNeeded()
                }
                for button in allViews(content).compactMap({ $0 as? NSButton }) {
                    // Scrolled-out controls cannot be clicked; only visible ones matter.
                    guard !button.visibleRect.isEmpty else { continue }
                    let center = button.convert(
                        NSPoint(x: button.bounds.midX, y: button.bounds.midY),
                        to: nil
                    )
                    if SettingsWindow.shouldStartBackgroundDrag(atWindowPoint: center, in: window) {
                        failures.append("tab \(tab) \(button.title): click would start a window drag")
                    }
                }
            }

            // The empty inset left of the stack must still allow window dragging.
            let background = NSPoint(x: 4, y: content.frame.midY)
            if !SettingsWindow.shouldStartBackgroundDrag(atWindowPoint: background, in: window) {
                failures.append("background click no longer starts a window drag")
            }
            return failures
        }

        #expect(failures.isEmpty, Comment(rawValue: failures.joined(separator: "; ")))
    }
}