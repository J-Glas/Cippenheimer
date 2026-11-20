import AppKit
import Foundation
import Testing
@testable import Cippenheimer

@Suite("History limit settings input", .serialized)
struct HistoryLimitInputTests {
    @Test func providesSliderExactFieldAndUnlimitedCheckbox() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        try onMain {
            configureTestCipher()
            let store = ClipboardStore(storageDirectory: directory)
            let view = HistoryLimitSettingsView(store: store)
            view.frame = NSRect(x: 0, y: 0, width: 520, height: 180)
            view.layoutSubtreeIfNeeded()

            let allViews = descendants(of: view)
            let sliders = allViews.compactMap { $0 as? NSSlider }
            let slider = try #require(sliders.first)
            #expect(sliders.count == 1)
            #expect(slider.minValue == 1)
            #expect(slider.maxValue == 1000)

            let editableFields = allViews
                .compactMap { $0 as? NSTextField }
                .filter { $0.isEditable }
            #expect(editableFields.contains { $0.formatter is NumberFormatter })

            let buttons: [NSButton] = allViews.compactMap { $0 as? NSButton }
            #expect(buttons.contains { (button: NSButton) in
                button.title == L10n.tr(L10nKey.unlimitedHistory)
            })
        }
    }

    @Test func adapterWidthIsFlexible() throws {
        let directory = try makeTemporaryDirectory()
        defer { removeTemporaryDirectory(directory) }

        onMain {
            configureTestCipher()
            let store = ClipboardStore(storageDirectory: directory)
            let view = HistoryLimitSettingsView(store: store)

            let fitting = view.fittingSize
            #expect(fitting.width <= 520)
            #expect(!view.constraints.contains { $0.constant == 520 && $0.firstAttribute == .width })
        }
    }
}
