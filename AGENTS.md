# Architecture and contributor constraints

Cippenheimer is a native macOS clipboard manager built with SwiftPM, AppKit,
SwiftUI-compatible views, Carbon, CryptoKit and other Apple frameworks. It is an
accessory/menu-bar app (`LSUIElement = true`, `.accessory` activation policy).
The minimum supported system is macOS 14.

## Repository map

- `Sources/Cippenheimer/App` — app shell and startup wiring.
- `Sources/Cippenheimer/Models` — clipboard item, pinboard and source-app models.
- `Sources/Cippenheimer/Storage` — polling, capture, encryption, retention,
  persistence, export and backup.
- `Sources/Cippenheimer/UI` — floating drawer, previews, settings, search, tags,
  filters, onboarding and selection interactions.
- `Sources/Cippenheimer/System` — Carbon hotkey, menu bar, direct paste and
  localized data actions.
- `Sources/Cippenheimer/E2E` — non-interactive end-to-end runner and benchmark.
- `Sources/Cippenheimer/Support` — paths, colors, crash logging and test support.
- `Tests/CippenheimerTests` — Swift Testing unit, UI and performance suites.
- `Resources` — app bundle metadata, privacy manifest and icon.
- `scripts` — build/test helpers, localization mirror and local packaging.

## Engineering rules

1. Keep source comments, log messages and test descriptions in English.
   User-facing strings may be localized.
2. Use Apple frameworks only; do not add external package dependencies.
3. Do not add permission prompts. Use Carbon `RegisterEventHotKey` for the global
   shortcut and poll `NSPasteboard.general` for capture. Never use event taps,
   global event monitors, Input Monitoring or Accessibility for clipboard reads.
4. Auto-paste may synthesize Cmd+V only when `AXIsProcessTrusted()` already
   returns true. Never request that permission; otherwise copy the item and
   return success.
5. Do not add network requests, analytics, remote crash reporting or favicon
   fetching. Keep thumbnails in memory.
6. Preserve local encryption, Keychain handling, sensitive-content filtering,
   fail-closed storage and user-private file permissions.
7. Keep the app in accessory mode with no Dock icon.
8. Add focused tests for behavior changes and run the checks in
   [CONTRIBUTING.md](CONTRIBUTING.md). E2E requires a graphical macOS session.

## Storage flow

`main.swift` starts `AppDelegate`, which owns a `ClipboardStore`. The store polls
the pasteboard every 250 ms, captures supported types, deduplicates by SHA-256,
applies exclusions/sensitive-content filters and notifies the drawer. Pinned
items are exempt from retention trimming.

Normal data lives in `~/Library/Application Support/Cippenheimer/`:

- `items.json` — encrypted index with generation/rollback state;
- `records/*.enc` — encrypted per-item records;
- `pinboards.json`, `tags.json`, `smart-filters.json` — encrypted metadata;
- `crashes/` — local crash logs;
- `E2E/` — isolated test data, removed by the E2E cleanup path.

Legacy plaintext files are migrated before normal use. If existing history
cannot be read, writes are blocked rather than overwriting it. The master key is
a 256-bit random value in the non-synchronizable macOS Keychain item
`io.github.cippenheimer.app.encryption`, accessible after first unlock. Records
and metadata use AES-256-GCM. See [PRIVACY.md](PRIVACY.md) and
[SECURITY.md](SECURITY.md).

## UI and test entry points

The drawer is a floating `NSPanel` anchored near the bottom of the screen. It
supports cards/list layout, search, filters, pinboards, tags, multi-selection,
drag-out and keyboard navigation. Settings use a remembered tab selection.

`./build.sh` builds and ad-hoc signs the app, then invokes `scripts/test-app.sh`
unless `SKIP_E2E=1`. The packaged runner `--e2e-test` emits machine-readable
JSON and exits nonzero on failure. `--benchmark-drawer` creates a synthetic
10,000-item store and enforces the drawer latency gate. Use synthetic data only.

For UI/event debugging, read [docs/DEBUGGING.md](docs/DEBUGGING.md). Durable
design rationale is in [docs/DECISIONS.md](docs/DECISIONS.md).
