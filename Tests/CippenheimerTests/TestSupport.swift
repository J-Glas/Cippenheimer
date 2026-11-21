import AppKit
import Foundation
import Testing
@testable import Cippenheimer

/// Uses an ephemeral encryption key so tests never touch the production keychain.
func configureTestCipher() {
    StoreCipher.shared.useInMemoryKeyForTesting()
}

func makeTemporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("CippenheimerTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func removeTemporaryDirectory(_ url: URL) {
    try? FileManager.default.removeItem(at: url)
}

/// An isolated pasteboard for capture fixtures in this test process.
let captureTestPasteboard = NSPasteboard.withUniqueName()

/// A snapshot of the capture fixture.
struct PasteboardSnapshot {
    private let items: [NSPasteboardItem]

    init(_ pasteboard: NSPasteboard = captureTestPasteboard) {
        items = (pasteboard.pasteboardItems ?? []).compactMap(Self.copy)
    }

    func restore(to pasteboard: NSPasteboard = captureTestPasteboard) {
        _ = pasteboard.clearContents()
        guard !items.isEmpty else { return }
        _ = pasteboard.writeObjects(items)
    }

    private static func copy(_ item: NSPasteboardItem) -> NSPasteboardItem? {
        let copy = NSPasteboardItem()
        var copiedAnyType = false
        for type in item.types {
            if let data = item.data(forType: type), copy.setData(data, forType: type) {
                copiedAnyType = true
            } else if let propertyList = item.propertyList(forType: type),
                      copy.setPropertyList(propertyList, forType: type) {
                copiedAnyType = true
            } else if let string = item.string(forType: type), copy.setString(string, forType: type) {
                copiedAnyType = true
            }
        }
        return copiedAnyType ? copy : nil
    }
}

/// Builds a store on `directory`, optionally seeding plaintext JSON files.
func makeStore(
    directory: URL,
    items: [ClipboardItem] = [],
    pinboards: [Pinboard] = []
) throws -> ClipboardStore {
    configureTestCipher()
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]

    if !items.isEmpty {
        let data = try encoder.encode(items)
        try data.write(to: directory.appendingPathComponent("items.json"), options: .atomic)
    }
    if !pinboards.isEmpty {
        let data = try encoder.encode(pinboards)
        try data.write(to: directory.appendingPathComponent("pinboards.json"), options: .atomic)
    }
    return ClipboardStore(storageDirectory: directory, pasteboard: captureTestPasteboard)
}

@discardableResult
func writePasteboardString(_ string: String) -> Bool {
    let pasteboard = captureTestPasteboard
    _ = pasteboard.clearContents()
    return pasteboard.setString(string, forType: .string)
}

func uniqueTextMarker(_ prefix: String = "cippenheimer-test") -> String {
    "\(prefix)-\(UUID().uuidString.lowercased())"
}

func descendants(of view: NSView) -> [NSView] {
    var result: [NSView] = [view]
    for subview in view.subviews {
        result.append(contentsOf: descendants(of: subview))
    }
    return result
}


/// Content height the settings window should end up with on this display.
///
/// The window asks for 720 points, but AppKit shrinks it when the screen is
/// shorter than that (for example a 768-point CI runner with menu bar and dock).
/// Tests therefore compare against the clamped value, not the raw constant.
func expectedSettingsContentHeight(
    for window: NSWindow,
    designed: CGFloat = 720
) -> CGFloat {
    let chrome = window.frame.height - window.contentLayoutRect.height
    guard let visibleHeight = (window.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.height else {
        return designed
    }
    return min(designed, visibleHeight - chrome)
}

/// Runs synchronous work on the process main thread.
///
/// Swift Testing may execute `@MainActor` tests on a task executor that is not
/// the process main thread; AppKit and NSPasteboard work must be dispatched here.
@discardableResult
func onMain<T>(_ body: () throws -> T) rethrows -> T {
    if Thread.isMainThread {
        return try body()
    }
    return try DispatchQueue.main.sync(execute: body)
}
