# Cippenheimer

Cippenheimer is a native, privacy-focused clipboard manager for macOS. It lives in
the menu bar, records clipboard history locally, and opens a fast bottom overlay
with search, pinboards, tags, filters, and keyboard-driven paste.

## Features

- Clipboard history for text, rich text, HTML, links, images, files, and colors
- Global overlay drawer with grid and list layouts
- Search, content-type filters, source-app filters, date ranges, tags, and saved
  smart filters
- Pinboards with rename, recolor, and delete actions
- Multi-selection, bulk copy/delete, tagging, and drag & drop into other apps
- Thumbnail cache for images, favicons, files, and colors
- Configurable global shortcut
- Optional launch at login
- AES-GCM encryption for stored history with a Keychain-managed master key
- Automatic retention policies and sensitive-content filtering
- German and English localization
- Accessibility labels and hints throughout the UI
- No Input Monitoring or Accessibility prompts; auto-paste falls back to copy-only

## Requirements

- macOS 14 or newer
- Xcode 16 / Swift 6 toolchain, or the matching Command Line Tools

## Build

```bash
./build.sh
```

The app is written to `dist/Cippenheimer.app`. The default signing mode is ad-hoc.
To sign with a Developer ID, pass an identity explicitly:

```bash
SIGN_IDENTITY="Developer ID Application: Example (TEAMID)" ./build.sh
```

To build without running the end-to-end suite:

```bash
SKIP_E2E=1 ./build.sh
```

## Tests

```bash
swift test
```

The end-to-end suite runs automatically after a normal `./build.sh`:

```bash
./build.sh
```

## Privacy and data

Clipboard history is stored locally at:

```text
~/Library/Application Support/Cippenheimer/
```

History, pinboards, tags, and smart filters are encrypted with AES-GCM. The
256-bit master key is stored in the macOS Keychain under
`io.github.cippenheimer.app.encryption`. Pasteboard content marked as concealed,
transient, sensitive, or copied from a known password manager is never recorded.

Cippenheimer uses Carbon `RegisterEventHotKey` for the global shortcut and
`NSPasteboard` polling for capture. It does not request Input Monitoring.
Auto-paste is only attempted when Accessibility access is already granted; the
app never opens a permission prompt.

Crash logs, when present, are written to:

```text
~/Library/Application Support/Cippenheimer/crashes/
```

## CI

The GitHub Actions workflow builds the app, runs the Swift Testing suite, and
attempts the non-interactive end-to-end suite with ad-hoc signing.

## License

MIT. See [LICENSE](LICENSE).
