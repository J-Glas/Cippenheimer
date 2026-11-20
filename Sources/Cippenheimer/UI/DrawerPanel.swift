import AppKit

/// Borderless panel that can accept keyboard focus without activating the app.
final class DrawerPanel: NSPanel {
    /// Receives key events that the panel itself handles. Returns `true` when consumed.
    var onKeyDown: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) == true {
            return
        }
        super.keyDown(with: event)
    }
}
