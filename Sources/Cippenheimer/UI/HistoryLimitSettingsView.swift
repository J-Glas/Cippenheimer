import AppKit

/// Settings section for the number of unpinned clipboard entries to keep.
///
/// The section offers three equivalent controls: a slider, an exact numeric
/// field and an “Unlimited” checkbox. All of them update the store immediately
/// so trimming and persistence happen without an explicit save step.
final class HistoryLimitSettingsView: NSView {
    private let store: ClipboardStore
    private let slider = NSSlider()
    private let numberField = NSTextField()
    private let unlimitedCheckbox: NSButton
    private let countLabel = NSTextField(labelWithString: "")
    private let noteLabel = NSTextField(wrappingLabelWithString: "")
    private let numberFormatter = NumberFormatter()

    /// Last finite limit so unchecking “Unlimited” restores a sensible value.
    private var lastFiniteLimit: Int

    /// Called after the limit changes and the store has trimmed its history.
    var onLimitChanged: ((Int) -> Void)?

    init(store: ClipboardStore) {
        self.store = store
        let storedLimit = store.historyLimit
        if storedLimit > 0 {
            self.lastFiniteLimit = min(storedLimit, ClipboardStore.maximumFiniteHistoryLimit)
        } else {
            self.lastFiniteLimit = ClipboardStore.defaultHistoryLimit
        }
        self.unlimitedCheckbox = NSButton(
            checkboxWithTitle: L10n.tr(L10nKey.unlimitedHistory),
            target: nil,
            action: nil
        )
        super.init(frame: .zero)
        setup()
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Setup

    private func setup() {
        let title = NSTextField(labelWithString: L10n.tr("History Size"))
        title.font = .systemFont(ofSize: 11, weight: .bold)
        title.textColor = .secondaryLabelColor

        let caption = NSTextField(labelWithString: L10n.tr("Keep up to"))
        caption.font = .systemFont(ofSize: 12)
        caption.setContentHuggingPriority(.required, for: .horizontal)
        caption.setContentCompressionResistancePriority(.required, for: .horizontal)

        slider.minValue = 1
        slider.maxValue = 1000
        slider.doubleValue = Double(ClipboardStore.defaultHistoryLimit)
        slider.isContinuous = false
        slider.controlSize = .regular
        slider.target = self
        slider.action = #selector(sliderChanged(_:))
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        slider.setAccessibilityLabel(L10n.tr("History size limit"))
        slider.setAccessibilityHelp(
            L10n.tr(
                "Choose how many unpinned clipboard entries are kept. Older entries are deleted immediately."
            )
        )

        numberFormatter.numberStyle = .none
        numberFormatter.allowsFloats = false
        numberFormatter.usesGroupingSeparator = false
        numberFormatter.minimum = 1
        numberFormatter.maximum = NSNumber(value: ClipboardStore.maximumFiniteHistoryLimit)
        numberFormatter.generatesDecimalNumbers = false

        numberField.formatter = numberFormatter
        numberField.isEditable = true
        numberField.isSelectable = true
        numberField.isBezeled = true
        numberField.bezelStyle = .roundedBezel
        numberField.drawsBackground = true
        numberField.alignment = .right
        numberField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        numberField.controlSize = .small
        numberField.placeholderString = "\(ClipboardStore.defaultHistoryLimit)"
        numberField.target = self
        numberField.action = #selector(numberFieldCommitted(_:))
        numberField.delegate = self
        numberField.setContentHuggingPriority(.required, for: .horizontal)
        numberField.setContentCompressionResistancePriority(.required, for: .horizontal)
        numberField.setAccessibilityLabel(L10n.tr(L10nKey.exactHistoryLimit))
        numberField.setAccessibilityHelp(L10n.tr(L10nKey.exactHistoryLimitHint))

        let itemsLabel = NSTextField(labelWithString: L10n.tr(L10nKey.itemsUnit))
        itemsLabel.font = .systemFont(ofSize: 12)
        itemsLabel.textColor = .secondaryLabelColor
        itemsLabel.setContentHuggingPriority(.required, for: .horizontal)
        itemsLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        unlimitedCheckbox.target = self
        unlimitedCheckbox.action = #selector(unlimitedChanged(_:))
        unlimitedCheckbox.setContentHuggingPriority(.required, for: .horizontal)
        unlimitedCheckbox.setContentCompressionResistancePriority(.required, for: .horizontal)
        unlimitedCheckbox.setAccessibilityLabel(L10n.tr(L10nKey.unlimitedHistory))
        unlimitedCheckbox.setAccessibilityHelp(L10n.tr(L10nKey.unlimitedHistoryHint))

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let sliderRow = NSStackView(views: [caption, slider])
        sliderRow.orientation = .horizontal
        sliderRow.alignment = .centerY
        sliderRow.spacing = 8
        sliderRow.translatesAutoresizingMaskIntoConstraints = false

        let inputRow = NSStackView(views: [numberField, itemsLabel, spacer, unlimitedCheckbox])
        inputRow.orientation = .horizontal
        inputRow.alignment = .centerY
        inputRow.spacing = 8
        inputRow.translatesAutoresizingMaskIntoConstraints = false

        noteLabel.font = .systemFont(ofSize: 11)
        noteLabel.textColor = .secondaryLabelColor
        noteLabel.maximumNumberOfLines = 3
        noteLabel.stringValue = L10n.tr(L10nKey.historySizeNote)

        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .tertiaryLabelColor

        let stack = NSStackView(views: [title, sliderRow, inputRow, noteLabel, countLabel])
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
            sliderRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            inputRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            noteLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            countLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            slider.widthAnchor.constraint(greaterThanOrEqualToConstant: 260),
            numberField.widthAnchor.constraint(equalToConstant: 64),
            noteLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 14)
        ])
    }

    // MARK: - State

    /// Maps a stored limit to a slider position. The maximum position means
    /// unlimited history.
    private func sliderPosition(for limit: Int) -> Double {
        if limit <= 0 || limit >= 1000 {
            return 1000
        }
        return Double(max(1, min(ClipboardStore.maximumFiniteHistoryLimit, limit)))
    }

    /// Refreshes every control from the store's current limit.
    func refresh() {
        let limit = store.historyLimit
        let isUnlimited = limit <= 0

        if !isUnlimited {
            lastFiniteLimit = max(1, min(limit, ClipboardStore.maximumFiniteHistoryLimit))
        }

        slider.doubleValue = sliderPosition(for: limit)
        unlimitedCheckbox.state = isUnlimited ? .on : .off
        numberField.isEnabled = !isUnlimited
        numberField.stringValue = isUnlimited ? "" : "\(lastFiniteLimit)"
        numberField.setAccessibilityValue(isUnlimited ? "" : "\(lastFiniteLimit)")
        countLabel.stringValue = L10n.format("Currently %d entries", store.items.count)
        countLabel.setAccessibilityLabel(countLabel.stringValue)
        noteLabel.setAccessibilityLabel(noteLabel.stringValue)
        unlimitedCheckbox.setAccessibilityValue(isUnlimited ? "1" : "0")
    }

    // MARK: - Actions

    @objc private func sliderChanged(_ sender: NSSlider) {
        if sender.doubleValue >= 999.5 {
            applyUnlimited()
        } else {
            applyFiniteLimit(Int(sender.doubleValue.rounded()))
        }
    }

    @objc private func numberFieldCommitted(_ sender: NSTextField) {
        commitNumberField()
    }

    @objc private func unlimitedChanged(_ sender: NSButton) {
        if sender.state == .on {
            applyUnlimited()
        } else {
            let restored = max(
                1,
                min(lastFiniteLimit, ClipboardStore.maximumFiniteHistoryLimit)
            )
            applyFiniteLimit(restored)
        }
    }

    private func commitNumberField() {
        let trimmed = numberField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let entered = Int(trimmed) else {
            refresh()
            return
        }
        let clamped = max(
            1,
            min(entered, ClipboardStore.maximumFiniteHistoryLimit)
        )
        applyFiniteLimit(clamped)
    }

    private func applyFiniteLimit(_ limit: Int) {
        let clamped = max(
            1,
            min(limit, ClipboardStore.maximumFiniteHistoryLimit)
        )
        lastFiniteLimit = clamped
        store.setHistoryLimit(clamped)
        refresh()
        onLimitChanged?(clamped)
    }

    private func applyUnlimited() {
        store.setHistoryLimit(ClipboardStore.unlimitedHistoryLimit)
        refresh()
        onLimitChanged?(ClipboardStore.unlimitedHistoryLimit)
    }
}

// MARK: - NSTextFieldDelegate

extension HistoryLimitSettingsView: NSTextFieldDelegate {
    func controlTextDidEndEditing(_ obj: Notification) {
        guard obj.object as? NSTextField === numberField else { return }
        commitNumberField()
    }
}
