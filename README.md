# Cippenheimer

Cippenheimer is a native macOS clipboard manager. Press **⌘⇧V** to open your
history, search it, and press **Return** to use the selected item. Keep frequently
used snippets on pinboards. It runs in the menu bar and requires **macOS 14 or
later** on Apple Silicon or Intel Macs.

![Clipboard drawer showing synthetic sample history](docs/drawer-preview.png)

No public binary release is currently provided. Build the app from source using
the instructions below.

## Features

- Capture text, rich text, HTML, links, images, file references and colors.
- Browse cards or a list; search and filter by type, source application, date or
  tag, and save searches as smart filters.
- Use arrow keys to navigate, **Space** to preview and **Esc** to clear the
  search, then the selection, then close.
- Use **⌘-click** and **⇧-click** for multi-selection, **⌘A** to select all,
  **⌘C** to copy and **Delete** to remove.
- **⌘P** assigns the selection to a pinboard. **Home/End** and **Page Up/Down**
  move through long histories; **⌥⌘C** copies as plain text.
- Drag the drawer by its top edge or resize it from any edge. Its size is
  remembered.
- Configure the shortcut, appearance, history capacity, retention and launch at
  login in Settings.

With Accessibility already enabled for Cippenheimer, selection can paste directly
into the previous application. Otherwise it copies the item, ready for **⌘V**.
The global shortcut uses Carbon and does not require Input Monitoring.

## Build from source

Install Xcode 16 or later, or matching Swift 6.1 Command Line Tools. From the
repository root:

```sh
swift test
SKIP_E2E=1 ./build.sh
```

This creates the host-architecture, ad-hoc-signed `dist/Cippenheimer.app`. Move
it to `/Applications` if desired and launch it. It has no Dock icon; look for its
menu-bar icon.

To also run the non-interactive end-to-end suite:

```sh
./build.sh
```

Run E2E in a dedicated graphical macOS session. It exercises and restores the
general pasteboard and uses isolated history storage.

### Gatekeeper and signing

A source build made with the default identity (`-`) is **ad-hoc signed**, not
Developer ID signed or notarized. macOS may block or warn about it, especially
after downloading or copying it. Gatekeeper does not provide a general bypass
for arbitrary unsigned or improperly signed downloads.

Only if you built and trust the app yourself, macOS may allow opening it via
**System Settings → Privacy & Security → Open Anyway**. Removing the quarantine
attribute with `xattr` also bypasses a safety check; do not do this for files you
do not trust. Public binary distribution would require a separate signing and
notarization decision; see [docs/RELEASE_DECISION.md](docs/RELEASE_DECISION.md).

### Tests and packaging

```sh
# Unit and UI tests
swift test

# Universal local DMG, install-from-DMG E2E and benchmark
./scripts/package-dmg.sh

# Synthetic 10,000-item drawer benchmark
dist/Cippenheimer.app/Contents/MacOS/Cippenheimer --benchmark-drawer
```

Packaging writes `dist/` artifacts locally. It does not publish a release.
See [CONTRIBUTING.md](CONTRIBUTING.md) for development rules and verification.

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

## Privacy and storage

History, pinboards, tags and smart filters are encrypted locally with
AES-256-GCM. The 256-bit master key lives in the macOS Keychain. Data is stored
under `~/Library/Application Support/Cippenheimer/` as an encrypted index and
per-item encrypted records. If history cannot be read, the app blocks writes
rather than overwriting it.

The app makes **no network requests** and has no analytics or remote crash
reporting. Thumbnails are generated in memory. Pasteboard items marked
concealed, transient or sensitive are skipped; filtering for common password
managers is enabled by default. These filters are heuristic, not a guarantee
that every secret is recognized. Users can pause capture, exclude application
bundle IDs, configure retention and clear history.

See [PRIVACY.md](PRIVACY.md) for the full data model, Keychain accessibility and
backup/export details, and [SECURITY.md](SECURITY.md) for private reporting.

## Export and backup

**Export History…** (Settings → Data or the menu bar) writes plain text,
Markdown, JSON or CSV for all items or one pinboard. These files can contain
readable clipboard content.

**Backup History…** writes a `.cipbackup` containing items, images/RTF/HTML,
pinboards, tags and smart filters. Password-protected backups use AES-256-GCM
with PBKDF2-HMAC-SHA256 at 600,000 iterations. An unencrypted option is offered
with an explicit warning. **Restore Backup…** merges data, keeps existing items
and skips duplicate content hashes.

## Localization and development notes

English and German strings live in
`Sources/Cippenheimer/Resources/*.lproj/Localizable.strings`.
`Localizable.xcstrings` is an unshipped source mirror; after editing strings,
regenerate it with:

```sh
python3 scripts/sync-xcstrings.py
```

Architecture and contributor guidance are in [AGENTS.md](AGENTS.md),
[CONTRIBUTING.md](CONTRIBUTING.md) and [docs/DECISIONS.md](docs/DECISIONS.md).
Release history is in [CHANGELOG.md](CHANGELOG.md).

## License

Cippenheimer is licensed under the [MIT License](LICENSE). Third-party asset
provenance is tracked in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
