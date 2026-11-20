import AppKit
import ApplicationServices
import Foundation

/// Writes a history item back to the pasteboard and optionally triggers `Cmd+V`.
///
/// Auto-paste is strictly best-effort: it only posts keyboard events when macOS
/// already reports Accessibility access through `AXIsProcessTrusted()`. The
/// service never asks for permission and never displays a system dialog.
final class PasteService {
    /// The application that was frontmost before the drawer opened.
    private(set) var previousApplication: NSRunningApplication?

    /// Remembers the current frontmost application before the overlay takes focus.
    ///
    /// Cippenheimer itself is ignored so that reopening the drawer cannot replace
    /// the real target application with the accessory app.
    func rememberFrontmostApplication() {
        guard let frontmost = NSWorkspace.shared.frontmostApplication else { return }
        guard frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        previousApplication = frontmost
    }

    /// Copies an item back to the general pasteboard, restoring every available
    /// representation (plain text, RTF, HTML, URL, PNG/TIFF image and file URLs).
    func copyToPasteboard(_ item: ClipboardItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        switch item.kind {
        case .file:
            writeFiles(item, to: pasteboard)
        case .image:
            writeImage(item, to: pasteboard)
        case .url:
            writeURL(item, to: pasteboard)
        case .color:
            let color = item.colorHex ?? item.text ?? ""
            if !color.isEmpty {
                pasteboard.setString(color, forType: .string)
            }
        case .text:
            writePlainText(item.text, to: pasteboard)
            writeRichRepresentations(item, to: pasteboard)
        case .richText, .html:
            writePlainText(item.text, to: pasteboard)
            writeRichRepresentations(item, to: pasteboard)
        }
    }

    /// Copies the item, restores the previous application and — only when
    /// Accessibility access is already granted — posts `Cmd+V`.
    ///
    /// - Returns: `true` when an auto-paste was scheduled. `false` means the item
    ///   is on the pasteboard but the user must paste manually.
    @discardableResult
    func paste(item: ClipboardItem) -> Bool {
        copyToPasteboard(item)

        guard restorePreviousApplication() else { return false }
        guard Self.isAccessibilityTrusted else { return false }

        scheduleCommandVPaste()
        return true
    }

    /// Brings the remembered application back to the front.
    ///
    /// - Returns: `true` when a running previous application was activated.
    @discardableResult
    func restorePreviousApplication() -> Bool {
        guard let application = previousApplication, !application.isTerminated else {
            return false
        }
        return application.activate(options: [])
    }

    /// Posts `Cmd+V` after the target application had a moment to regain focus.
    func scheduleCommandVPaste(after delay: TimeInterval = 0.12) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard AXIsProcessTrusted() else { return }
            Self.sendCommandV()
        }
    }

    /// Read-only Accessibility status. This call never prompts the user.
    static var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// Sends `Cmd+V` to the focused application. Only call when Accessibility is granted.
    static func sendCommandV() {
        guard AXIsProcessTrusted() else { return }
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return }
        let keyV: CGKeyCode = 9

        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: false) else {
            return
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    // MARK: - Pasteboard representations

    private func writeFiles(_ item: ClipboardItem, to pasteboard: NSPasteboard) {
        let urls = item.filePaths.map { URL(fileURLWithPath: $0) as NSURL }
        guard !urls.isEmpty else {
            writePlainText(item.text, to: pasteboard)
            return
        }

        if !pasteboard.writeObjects(urls) {
            // Fall back to a readable path list when the file objects are rejected.
            pasteboard.setString(item.filePaths.joined(separator: "\n"), forType: .string)
        }
    }

    private func writeImage(_ item: ClipboardItem, to pasteboard: NSPasteboard) {
        guard let data = item.imagePNGData else {
            writePlainText(item.text, to: pasteboard)
            return
        }

        pasteboard.setData(data, forType: .png)
        if let representation = NSBitmapImageRep(data: data),
           let tiff = representation.representation(using: .tiff, properties: [:]) {
            pasteboard.setData(tiff, forType: .tiff)
        }
    }

    private func writeURL(_ item: ClipboardItem, to pasteboard: NSPasteboard) {
        guard let urlString = item.urlString, !urlString.isEmpty else {
            writePlainText(item.text, to: pasteboard)
            writeRichRepresentations(item, to: pasteboard)
            return
        }

        pasteboard.setString(urlString, forType: .URL)
        pasteboard.setString(urlString, forType: .string)
        if let title = item.urlTitle, !title.isEmpty {
            pasteboard.setString(title, forType: NSPasteboard.PasteboardType("public.url-name"))
        }
    }

    private func writePlainText(_ text: String?, to pasteboard: NSPasteboard) {
        guard let text, !text.isEmpty else { return }
        pasteboard.setString(text, forType: .string)
    }

    private func writeRichRepresentations(_ item: ClipboardItem, to pasteboard: NSPasteboard) {
        if let rtf = item.rtfData {
            pasteboard.setData(rtf, forType: .rtf)
            if item.text == nil,
               let attributed = NSAttributedString(rtf: rtf, documentAttributes: nil) {
                writePlainText(attributed.string, to: pasteboard)
            }
        }
        if let html = item.html, !html.isEmpty {
            pasteboard.setString(html, forType: .html)
        }
    }
}
