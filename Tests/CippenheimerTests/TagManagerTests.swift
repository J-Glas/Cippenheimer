import AppKit
import Foundation
import Testing
@testable import Cippenheimer

/// Covers the tag manager window and the TagStore mutations behind it.
@MainActor
struct TagManagerTests {
    @Test func managerListsRenamesAndRecolorsTags() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = TagStore(storageDirectory: directory)
        let first = try #require(store.createTag(name: "Alpha", colorHex: "#FF0000"))
        _ = try #require(store.createTag(name: "Beta", colorHex: "#00FF00"))

        let window = onMain { () -> NSWindow? in
            TagManagerWindowController.present(tagStore: store)
            return NSApp.windows.first {
                $0.title == L10n.tr(L10nKey.manageTagsTitle) && $0.isVisible
            }
        }
        defer { onMain { window?.close() } }
        let manager = try #require(window)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        func allViews(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(allViews)
        }
        let content = try #require(manager.contentView)
        let editableFields = allViews(content)
            .compactMap { $0 as? NSTextField }
            .filter(\.isEditable)
        #expect(editableFields.contains { $0.stringValue == "Alpha" })
        #expect(editableFields.contains { $0.stringValue == "Beta" })

        // Rename Alpha -> Gamma through the field's action, like pressing Return.
        let alphaField = try #require(editableFields.first { $0.stringValue == "Alpha" })
        alphaField.stringValue = "Gamma"
        alphaField.sendAction(alphaField.action, to: alphaField.target)
        #expect(store.tag(withID: first.id)?.name == "Gamma")

        // A duplicate name is rejected and the field reverts.
        let betaField = try #require(editableFields.first { $0.stringValue == "Beta" })
        betaField.stringValue = "Gamma"
        betaField.sendAction(betaField.action, to: betaField.target)
        #expect(store.tag(withID: first.id)?.name == "Gamma")
        #expect(store.tags.contains { $0.name == "Beta" })

        // Recolor through the color well.
        let well = try #require(allViews(content).compactMap { $0 as? NSColorWell }.first {
            $0.identifier?.rawValue == first.id.uuidString
        })
        well.color = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        well.sendAction(well.action, to: well.target)
        #expect(store.tag(withID: first.id)?.colorHex == "#0000FF")
    }

    @Test func deletingATagRemovesItsAssignments() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }
        let store = TagStore(storageDirectory: directory)
        let tag = try #require(store.createTag(name: "Temporary"))
        let itemID = UUID()
        store.assign(tag.id, to: itemID)
        #expect(store.tagIDs(for: itemID) == [tag.id])

        #expect(store.deleteTag(id: tag.id))
        #expect(store.tags.isEmpty)
        #expect(store.tagIDs(for: itemID).isEmpty)
    }
}