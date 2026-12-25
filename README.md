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

### Installing from a private release

Releases live in the private repository, so sign in to GitHub first, then:

1. Download `Cippenheimer-<version>-universal.dmg` and its `.dmg.sha256` file
   from the repository's **Releases** page.
2. Verify the download: `shasum -a 256 -c Cippenheimer-<version>-universal.dmg.sha256`.
3. Open the DMG and drag **Cippenheimer** to **Applications**.

Notarized builds open without a warning. Locally built ad-hoc images trigger
Gatekeeper on other Macs: open **System Settings → Privacy & Security** and choose
**Open Anyway**, or run `xattr -dr com.apple.quarantine /Applications/Cippenheimer.app`.

## Everyday use

- Capture text, rich text, HTML, links, images, file references, and colors.
- Browse the drawer as cards or a list. Search by content and narrow results by
  type, source application, date, or tag. Save frequent searches as smart filters.
- Use arrow keys to navigate, **Space** to preview, and **Esc** to clear the
  search, then the selection, then close. Type anywhere to filter.
- Use **⌘-click** and **⇧-click** for multi-selection, **⇧-arrow** to extend it,
  **⌘A** to select all, **⌘C** to copy and **Delete** to remove.
- **⌘P** assigns the selection to a pinboard. **Home/End** and **Page Up/Down**
  jump through long histories. **⌥⌘C** copies as plain text.
- Drag the top edge to move the drawer, or any edge/corner to resize it. The
  drawer opens at about 60 % of the screen width and remembers the size you pick.
- Click outside the drawer to dismiss it, like any other overlay.
- Pin, edit or tag entries from the drawer. Use Settings to configure the
  shortcut, appearance, history capacity, retention period, and launch at login.
- With Accessibility already enabled for the app, selection can paste directly
  into the previous application. Otherwise selection copies the item, ready for
  **⌘V**. The global shortcut uses Carbon and requires no Input Monitoring.

## Privacy and storage

History, pinboards, tags, and smart filters are encrypted locally with AES-GCM.
The master key lives in the macOS Keychain. Application data is in
`~/Library/Application Support/Cippenheimer/`: an encrypted index plus one
encrypted record per entry. The app makes **no network requests** at all, and
thumbnails never touch the disk. Marked concealed, transient, sensitive and
generated clipboard items are skipped. Password manager filtering is enabled by
default. To exclude other apps from future capture, pick them under **Excluded
application bundle IDs** in Settings. Clear history from the drawer or Settings.
If the history cannot be read, the store blocks writes instead of overwriting it.

## Export and backup

**Export History…** (Settings → Data or the menu bar) writes the history as Plain
Text, Markdown, JSON or CSV, either for all items or a single pinboard. Plain text
separates items with a `---` line; Markdown uses headings and fenced blocks with
metadata; JSON and CSV include type, source app, timestamp, pinboards, tags and a
content hash, and JSON embeds images as base64. This is designed for importing into
other apps.

**Backup History…** writes a single `.cipbackup` file that restores exactly:
items including images/RTF/HTML, pinboards, tags with their assignments and smart
filters. The file is encrypted with a password by default (AES-256-GCM with
PBKDF2-HMAC-SHA256 key derivation); an unencrypted backup is possible but warns
that the history is then readable text. **Restore Backup…** merges a backup on any
Mac: existing data is kept, duplicates are skipped by content hash, and pinboards,
tags and filters are matched by name.

## Settings, tags and localization

The settings window is organized into tabs (Capture, Data, Appearance, System) and
remembers the last selection. **Manage Tags** (Settings → Data, and the drawer's tag
editor) creates, renames, recolors and deletes tags; deletion asks for confirmation
and removes the tag from every item. The English and German strings live in
`Sources/Cippenheimer/Resources/*.lproj/Localizable.strings`.
`Localizable.xcstrings` is an unshipped source mirror; regenerate it after editing
strings with `python3 scripts/sync-xcstrings.py`.

## Development

Use Xcode 16 or newer, or matching Command Line Tools. SwiftPM uses Apple frameworks.
The bundle's version and minimum OS are defined in `Resources/Info.plist`.

```sh
swift test
SKIP_E2E=1 ./build.sh
./build.sh
dist/Cippenheimer.app/Contents/MacOS/Cippenheimer --benchmark-drawer
```

The second command creates the host-architecture, ad-hoc-signed
`dist/Cippenheimer.app`. The third also runs its non-interactive end-to-end suite.
Run E2E from a dedicated graphical macOS test session. It snapshots, exercises,
and restores the general pasteboard. Its history and encryption key are isolated.
The benchmark builds a synthetic 10,000-item history and fails when the drawer
needs 200 ms or more at the 95th percentile.

For a fresh clone on macOS with GitHub access, build and test in one command:

```sh
git clone https://github.com/J-Glas/Cippenheimer.git && cd Cippenheimer && swift test && SKIP_E2E=1 ./build.sh
```

### Verification scope

GitHub Actions on macOS 15 with Xcode 16.4 is the supported verification path for
compilation, Swift Testing, universal app/DMG packaging, non-interactive E2E and
the 10,000-item drawer benchmark. CI does **not** prove behavior that depends on
the owner's Mac: Keychain access and migration, Accessibility/auto-paste with a
real target app, global hotkey delivery across apps, Gatekeeper/notarization, or
launch at login. Those require a real Mac and remain explicitly not verified by
CI.

The repository carries an AI handoff kit: read `docs/HANDOFF.md` before changing
code and run `node scripts/handoff.mjs update` after code or git-state changes.
Release history is in [CHANGELOG.md](CHANGELOG.md).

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

Until Apple credentials exist, releases are published from the locally verified
artifacts instead: after `./scripts/package-dmg.sh` and pushing the matching
tag, run `./scripts/publish-release.sh`. It refuses public repositories, checks
the tag and the SHA-256 checksum, builds the notes from `CHANGELOG.md`, states
the actual signing status, and marks the current bundle version as **Latest**.
Every version bump must refresh the release this way.

## License

[MIT](LICENSE).
