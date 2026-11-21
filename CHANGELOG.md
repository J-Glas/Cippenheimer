# Changelog

All notable changes to Cippenheimer. Versions follow semantic versioning and
`CFBundleShortVersionString` must match the `vX.Y.Z` git tag.

## 1.2.0 — 2026-11-21

### Drawer

- The drawer opens at a proportional width (about 60 % of the screen, capped at
  1040 points) instead of spanning almost the whole display. Every edge and
  corner resizes it like a normal window, and the chosen size is remembered.
- The top-centre grip still moves the drawer; the frame always stays inside the
  visible screen and respects a 720 × 360 point minimum.

## 1.1.0 — 2026-11-21

### Storage and privacy

- History now lives in an encrypted per-record archive (`records/*.enc`) with an
  atomic encrypted index, coalesced background writes and a resumable migration
  from the previous single-file store.
- Writes are blocked when the existing history cannot be read, so a transient
  read error can never overwrite user data.
- Removed every network request: no URL metadata or favicon fetching, and the
  legacy on-disk thumbnail cache is deleted at launch.
- Application exclusions and pause are enforced on all capture paths, with an
  app picker in Settings.
- Declared the FileTimestamp required-reason API and turned off automatic and
  sudden termination in the bundle metadata.

### Drawer and keyboard

- Adaptive frosted panel for light and dark mode, plus a System/Light/Dark
  preference in Settings.
- The drawer dismisses when another app takes focus and no longer reactivates
  the previous app in that case.
- Cmd+A/C/E and Delete act on the selection after a mouse click; typing still
  filters. Escape clears the search, then the selection, then closes.
- Cmd+P is anchored to the selected card; Home/End/Page Up/Page Down and
  Shift+Arrow navigation; Opt+Cmd+C copies as plain text.
- Quick preview decodes images off the main thread, caps large text previews and
  follows arrow navigation.
- Empty states show a symbol; the menu bar shows a paused badge and the live
  shortcut in its tooltip.
- First-run welcome assistant (also available from Settings → About).

### Performance and delivery

- Drawer is prewarmed off screen at launch: 10,000-item benchmark p95 ≈ 13 ms,
  cold open ≈ 21 ms (gate: p95 < 200 ms).
- Universal (arm64 + x86_64) DMG packaging with signature, E2E and benchmark
  verification against the installed copy.
- CI pins Xcode 16.4 and now type-checks on Swift 6.1; the private release
  workflow verifies repository privacy before signing and prints Apple's
  notarization log when a submission is rejected.

## 1.0.6 — 2026-11-20

- Reliable settings window activation, floating and resizing; draggable drawer
  with preserved position; exact history-limit input.