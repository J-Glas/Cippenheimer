import AppKit

/// Settings section for the number of unpinned clipboard entries to keep.
final class HistoryLimitSettingsView: NSView {
    private let store: ClipboardStore
    private let slider = NSSlider()
    private let valueLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let noteLabel = NSTextField(wrappingLabelWithString: "")

    /// Called after the limit changes and the store has trimmed its history.
    var onLimitChanged: ((Int) -> Void)?

    init(store: ClipboardStore) {
        self.store = store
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

        valueLabel.font = .systemFont(ofSize: 12, weight: .medium)
        valueLabel.alignment = .right

        slider.minValue = 1
        slider.maxValue = 1000
        slider.isContinuous = false
        slider.target = self
        slider.action = #selector(sliderChanged(_:))
        slider.setAccessibilityLabel(L10n.tr("History size limit"))
        slider.setAccessibilityHelp(
            L10n.tr(
                "Choose how many unpinned clipboard entries are kept. Older entries are deleted immediately."
            )
        )

        let valueRow = NSStackView(views: [caption, slider, valueLabel])
        valueRow.orientation = .horizontal
        valueRow.alignment = .centerY
        valueRow.spacing = 8
        valueRow.translatesAutoresizingMaskIntoConstraints = false
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        valueLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 76).isActive = true

        noteLabel.font = .systemFont(ofSize: 11)
        noteLabel.textColor = .secondaryLabelColor
        noteLabel.maximumNumberOfLines = 3
        noteLabel.stringValue = L10n.tr(
            "Pinned items and pinboards are always kept. Drag the slider to the far right for unlimited history."
        )

        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .tertiaryLabelColor

        let stack = NSStackView(views: [title, valueRow, noteLabel, countLabel])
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
            valueRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            noteLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])

        let preferredWidth = widthAnchor.constraint(equalToConstant: 520)
        preferredWidth.priority = .defaultHigh
        preferredWidth.isActive = true
    }

    // MARK: - State

    /// Maps a stored limit to a slider position. The maximum position means
    /// unlimited history.
    private func sliderPosition(for limit: Int) -> Double {
        if limit <= 0 || limit >= 1000 {
            return 1000
        }
        return Double(max(1, min(999, limit)))
    }

    private func limit(forSliderPosition position: Double) -> Int {
        if position >= 999.5 {
            return ClipboardStore.unlimitedHistoryLimit
        }
        return max(1, Int(position.rounded()))
    }

    func refresh() {
        let limit = store.historyLimit
        slider.doubleValue = sliderPosition(for: limit)
        if limit <= 0 {
            valueLabel.stringValue = L10n.tr("Unlimited")
        } else {
            valueLabel.stringValue = L10n.format("%d items", limit)
        }
        valueLabel.setAccessibilityLabel(valueLabel.stringValue)
        countLabel.stringValue = L10n.format("Currently %d entries", store.items.count)
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        let limit = limit(forSliderPosition: sender.doubleValue)
        store.setHistoryLimit(limit)
        refresh()
        onLimitChanged?(limit)
    }
}
