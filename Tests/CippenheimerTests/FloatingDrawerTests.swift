import AppKit
import Foundation
import Testing
@testable import Cippenheimer

@MainActor
@Suite("Floating clipboard drawer", .serialized)
struct FloatingDrawerTests {
    @Test func drawerMovesAndKeepsUserPosition() throws {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = try makeStore(directory: directory)

        let result = onMain { () -> (movable: Bool, backgroundDraggable: Bool, hasDragHandle: Bool, preserved: Bool) in
            let drawer = DrawerController(store: store)
            defer { drawer.hide() }
            drawer.show()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))

            guard let panel = drawer.panelObject else {
                return (false, false, false, false)
            }
            let movable = panel.isMovableByWindowBackground
            let content = panel.contentView?.subviews.compactMap { $0 as? DrawerContentView }.first
            let backgroundDraggable = content?.mouseDownCanMoveWindow ?? false
            let hasDragHandle = content.map { view in
                descendants(of: view).contains { $0 is DrawerDragHandleView }
            } ?? false
            let handle = content.flatMap { view in
                descendants(of: view).compactMap { $0 as? DrawerDragHandleView }.first
            }

            let visible = (panel.screen ?? screen).visibleFrame
            let width = min(panel.frame.width, visible.width)
            let height = min(panel.frame.height, visible.height)
            let target = NSPoint(
                x: min(max(visible.minX + 80, visible.minX), visible.maxX - width),
                y: min(max(visible.midY, visible.minY), visible.maxY - height)
            )
            // Execute the same drag path used by the top grip, not just setFrameOrigin.
            let start = NSPoint(x: 200, y: 5)
            let end = NSPoint(
                x: start.x + (target.x - panel.frame.origin.x),
                y: start.y + (target.y - panel.frame.origin.y)
            )
            let down = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: start,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: panel.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
            let dragged = NSEvent.mouseEvent(
                with: .leftMouseDragged,
                location: end,
                modifierFlags: [],
                timestamp: 0.01,
                windowNumber: panel.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            )
            if let handle, let down, let dragged {
                handle.mouseDown(with: down)
                handle.mouseDragged(with: dragged)
                handle.mouseUp(with: dragged)
            } else {
                panel.setFrameOrigin(target)
            }
            drawer.hide()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            drawer.show()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            let preserved = abs(drawer.frame.minX - target.x) < 2
                && abs(drawer.frame.minY - target.y) < 2
            return (movable, backgroundDraggable, hasDragHandle, preserved)
        }

        #expect(result.movable, "The drawer panel must be movable by window background")
        #expect(result.backgroundDraggable, "The drawer content must allow background dragging")
        #expect(result.hasDragHandle, "The drawer must expose a draggable top-edge handle")
        #expect(result.preserved, "A user-moved drawer must keep its position on reopen")
    }
}
