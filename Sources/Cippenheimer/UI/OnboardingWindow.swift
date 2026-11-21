import AppKit
import Foundation

/// First-run assistant. Explains the shortcut, the privacy model and how pasting
/// works, then never appears again unless the user opts in from Settings.
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private static let completedKey = "Cippenheimer.didCompleteOnboarding"

    /// Keeps the controller and its window alive while the assistant is visible.
    private static var active: OnboardingWindowController?

    /// `true` once the user dismissed the assistant at least once.
    static var hasCompleted: Bool {
        UserDefaults.standard.bool(forKey: completedKey)
    }

    static func markCompleted() {
        UserDefaults.standard.set(true, forKey: completedKey)
    }

    /// Shows the assistant only on the first launch.
    static func presentIfNeeded(hotkey: HotkeyConfiguration) {
        guard !hasCompleted else { return }
        presentAgain(hotkey: hotkey)
    }

    /// Shows the assistant on demand (used by the Settings window).
    static func presentAgain(hotkey: HotkeyConfiguration) {
        if let active {
            NSApp.activate()
            active.window?.makeKeyAndOrderFront(nil)
            return
        }
        let controller = OnboardingWindowController(hotkey: hotkey)
        active = controller
        controller.present()
    }

    private let hotkey: HotkeyConfiguration
    private var window: NSWindow?

    init(hotkey: HotkeyConfiguration) {
        self.hotkey = hotkey
        super.init()
    }

    func present() {
        if let window {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }

        let content = makeContent()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 404),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.tr("Welcome to Cippenheimer")
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = content
        window.center()
        self.window = window

        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        if OnboardingWindowController.active === self {
            OnboardingWindowController.active = nil
        }
    }

    private func makeContent() -> NSView {
        let container = NSView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)

        if let icon = NSImage(named: NSImage.applicationIconName) {
            let iconView = NSImageView(image: icon)
            iconView.imageScaling = .scaleProportionallyUpOrDown
            iconView.translatesAutoresizingMaskIntoConstraints = false
            iconView.widthAnchor.constraint(equalToConstant: 68).isActive = true
            iconView.heightAnchor.constraint(equalToConstant: 68).isActive = true
            stack.addArrangedSubview(iconView)
        }

        let title = NSTextField(labelWithString: L10n.tr("Welcome to Cippenheimer"))
        title.font = .systemFont(ofSize: 22, weight: .bold)
        stack.addArrangedSubview(title)

        let subtitle = NSTextField(wrappingLabelWithString: L10n.tr(
            "Your clipboard history, one shortcut away. Everything stays on this Mac."
        ))
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor
        subtitle.maximumNumberOfLines = 2
        stack.addArrangedSubview(subtitle)
        subtitle.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        stack.addArrangedSubview(makeRow(
            symbol: "keyboard",
            title: L10n.format("Open it with %@", hotkey.displayString),
            subtitle: L10n.tr("Search, pin and paste without leaving the app you are working in.")
        ))
        stack.addArrangedSubview(makeRow(
            symbol: "lock.shield",
            title: L10n.tr("Private by design"),
            subtitle: L10n.tr("History is encrypted on this Mac, never sent anywhere, and password managers are ignored by default.")
        ))
        stack.addArrangedSubview(makeRow(
            symbol: "arrow.down.doc",
            title: L10n.tr("Paste in one step"),
            subtitle: PasteService.isAccessibilityTrusted
                ? L10n.tr("Press Return to paste into the previous app.")
                : L10n.tr("Press Return to copy. Enable Accessibility in Settings for automatic pasting.")
        ))

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.heightAnchor.constraint(equalToConstant: 4).isActive = true
        stack.addArrangedSubview(spacer)

        let startButton = NSButton(
            title: L10n.tr("Start Using Cippenheimer"),
            target: self,
            action: #selector(startPressed)
        )
        startButton.bezelStyle = .rounded
        startButton.keyEquivalent = "\r"
        startButton.controlSize = .large

        let settingsButton = NSButton(
            title: L10n.tr(L10nKey.settings),
            target: self,
            action: #selector(settingsPressed)
        )
        settingsButton.bezelStyle = .rounded

        let buttons = NSStackView(views: [startButton, settingsButton])
        buttons.orientation = .horizontal
        buttons.spacing = 10
        buttons.alignment = .centerY
        stack.addArrangedSubview(buttons)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 36),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -32),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -24)
        ])
        return container
    }

    private func makeRow(symbol: String, title: String, subtitle: String) -> NSView {
        let icon = NSImageView()
        icon.image = DrawerTheme.symbol(symbol, size: 20, weight: .medium)
        icon.contentTintColor = .controlAccentColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 26).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 26).isActive = true

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)

        let subtitleLabel = NSTextField(wrappingLabelWithString: subtitle)
        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.maximumNumberOfLines = 3

        let text = NSStackView(views: [titleLabel, subtitleLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2

        let row = NSStackView(views: [icon, text])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 10
        return row
    }

    @objc private func startPressed() {
        OnboardingWindowController.markCompleted()
        window?.close()
    }

    @objc private func settingsPressed() {
        OnboardingWindowController.markCompleted()
        window?.close()
        NotificationCenter.default.post(name: .cippenheimerOpenSettings, object: nil)
    }
}