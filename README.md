# Cippenheimer

A native macOS clipboard manager. Press **⌘⇧V** to open your history, type to
search, and press **Return** to use the selected item. Keep frequently used
snippets on a pinboard. Requires macOS 14 or later.

![Clipboard drawer showing synthetic sample history](docs/drawer-preview.png)

## Installation

Open the universal disk image, drag **Cippenheimer** to **Applications**, eject
the image, and launch the app from Applications. It runs in the menu bar.
Intel and Apple Silicon Macs use the same disk image. The menu provides settings,
capture pause/resume, and the current auto-paste permission status.

## Everyday use

- Capture text, rich text, HTML, links, images, file references, and colors.
- Browse the drawer as cards or a list. Search by content and narrow results by
  type, source application, date, or tag. Save frequent searches as smart filters.
- Use arrow keys to navigate, **Space** to preview, and **Esc** to close.
  Use **⌘-click** and **⇧-click** for multi-selection.
- Pin, edit or tag entries from the drawer. Use Settings to configure the
  shortcut, history capacity, retention period, and launch at login.
- With Accessibility already enabled for the app, selection can paste directly
  into the previous application. Otherwise selection copies the item, ready for
  **⌘V**. The global shortcut uses Carbon and requires no Input Monitoring.

## Privacy and storage

History, pinboards, tags, and smart filters are encrypted locally with AES-GCM.
The master key lives in the macOS Keychain. Application data is in
`~/Library/Application Support/Cippenheimer/`. Marked concealed, transient,
sensitive and generated clipboard items are skipped. Password manager filtering
is enabled by default. To exclude other apps from future capture, add their bundle
identifiers under **Excluded application bundle IDs** in Settings. Link previews
use local clipboard data. Clear history from the drawer or Settings.

## Development

Use Xcode 16 or newer, or matching Command Line Tools. SwiftPM uses Apple frameworks.
The bundle's version and minimum OS are defined in `Resources/Info.plist`.

```sh
swift test
SKIP_E2E=1 ./build.sh
./build.sh
```

The second command creates the host-architecture, ad-hoc-signed
`dist/Cippenheimer.app`. The third also runs its non-interactive end-to-end suite.
Run E2E from a dedicated graphical macOS test session. It snapshots, exercises,
and restores the general pasteboard. Its history and encryption key are isolated.

## Private distribution

```sh
./scripts/package-dmg.sh
(cd dist && shasum -a 256 -c *.dmg.sha256)
```

Packaging builds both architectures, verifies the signature, creates a compressed
disk image, mounts it read-only, and runs E2E against a copy installed from it.
The installed app must also migrate a synthetic 10,000-item history and open
the drawer within 200 ms at the 95th percentile. The
DMG and adjacent checksum are written to `dist/`. The default ad-hoc build is
intended for local testing. A Developer ID Application certificate and Apple
notarization credentials are required for a Gatekeeper-verified distribution.

With a Developer ID identity installed and a named `notarytool` keychain profile,
set `SIGN_IDENTITY` and `NOTARY_PROFILE` when running the packaging script. This
explicitly submits the application and disk image to Apple's notary service,
staples their tickets, and checks Gatekeeper acceptance.

CI runs Swift Testing, the packaged E2E suite, the 10,000-item benchmark and
universal image validation. To prepare a GitHub release, configure the
`private-release` Actions environment with `SIGN_IDENTITY`,
`CERTIFICATE_P12_BASE64`, `CERTIFICATE_PASSWORD`, `NOTARY_KEY_BASE64`,
`NOTARY_KEY_ID` and `NOTARY_ISSUER` (team App Store Connect key). Create a
`vX.Y.Z` tag matching the bundle version and manually select that tag in the
**Prepare private draft release** workflow. After qualification, signing and
notarization, it writes a draft with the DMG, SHA-256 checksum, and generated
release notes to the private repository.

## License

[MIT](LICENSE).
