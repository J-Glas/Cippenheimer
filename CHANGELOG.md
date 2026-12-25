# Changelog

All notable changes to Cippenheimer. Versions follow semantic versioning and
`CFBundleShortVersionString` must match the `vX.Y.Z` git tag.

## Unreleased

### Documentation and repository hygiene

- Documented source builds, ad-hoc signing and Gatekeeper limitations in the
  README; removed private-release publishing instructions.
- Added contributor, conduct, security and privacy policies plus issue/PR
  templates.
- Replaced agent/session handoff material with concise architecture and
  contributor guidance, and removed the obsolete `NEXT.md` checklist.
- Added asset provenance notes, an owner release decision pack and hygiene
  rules for build output, local data and signing material.
- Integrated the tests/CI and security/privacy audits locally; no release,
  repository visibility or GitHub setting was changed.

### Security

- Bound hostile backup HTML, images, favicons and file lists before import while
  preserving valid capture-boundary UTF-8 data.
- Write exports and backups owner-only from creation, removing inherited ACLs
  before payload bytes and using bounded temporary filenames.

### Tests and CI

- Expanded sensitive-content and invalid-settings regression coverage, added
  static workflow policy checks and full-history Gitleaks scanning, and removed
  baseline compiler warnings without changing runtime behavior.

## 1.4.5 — 2026-11-22

### Security

- The encrypted `records/` directory is now created/tightened to 0700. Previously
  the cipher's directory creation left it at the umask default (0755), exposing
  the record listing even though the files themselves were 0600.

## 1.4.4 — 2026-11-21

### Build

- Split the import `byteSize` sum and the per-item payload-cap condition into
  distinct sub-expressions so the source compiles within the Swift 6.1
  type-checker budget used by CI (the chained optional/`??` expression timed out).
  No behavioural change; the 1.4.3 binary was already correct.

## 1.4.3 — 2026-11-21

### Security (final hardening round)

- Encrypted index carries a monotonic commit sequence with an encrypted high-water
  mark; replaying an older index (rollback) is rejected.
- Tags and smart filters reject a plaintext downgrade once encrypted (per-file
  marker), while genuine legacy plaintext still migrates.
- Import recomputes `byteSize` from payloads; the archive fingerprint flags
  optional favicon presence to avoid theoretical aliasing.
- Verified the pinned CI action SHAs against their upstream tags.

## 1.4.2 — 2026-11-21

### Security (independent review of the audit fixes)

- Closed a downgrade bypass: a plaintext *index-shaped* JSON object was previously
  adopted as the commit point. Only an encrypted index is valid now; the index is
  read once (no TOCTOU), and a migration marker lets an interrupted first migration
  self-heal while rejecting any later plaintext downgrade.
- Backup restore: file-size guard fails closed, mapped file read, per-item payload
  caps, and far-future timestamps clamped so a restore cannot evict local history.
- PNG capture requires readable, within-cap image dimensions (overflow-safe).
- Legacy encrypted records are re-bound to their AAD identity on read; fixed an
  unreachable boards fallback.
- Cipher writes always use 0600 (legacy broader permissions tightened on rewrite).
- Imported file paths keep legal APFS characters (no silent data loss).
- CSV formula guard broadened (first significant character, CR/LF, full-width).

## 1.4.1 — 2026-11-21

### Security (pre-publication audit remediation)

- Pasteboard capture is bounded: text/RTF/HTML capped at 2 MB, images at 32 MB /
  40 MP (dimensions read without decoding), file counts capped. Protects the main
  thread and store from hostile payloads.
- Backup restore rejects files over 512 MB and bounds imported items/pinboards/
  tags/filters; imported content hashes are recomputed from payloads and file
  paths sanitized; the password-manager exclusion policy is honoured on import.
- CSV export neutralizes spreadsheet formula injection.
- App directories are 0700; crash logs, exports and backups are 0600.
- The encrypted archive rejects a plaintext index once records exist, AAD-binds
  records/index/boards to their identity, and uses length-prefixed fingerprints.
- Backups use PBKDF2-HMAC-SHA256 at 600k iterations with the round count embedded
  in a new header; older backups remain readable.
- The history lock file is opened with `O_NOFOLLOW`; storage falls back to a
  user-private location, never the world-writable temp dir.
- CI actions are pinned to commit SHAs.

## 1.4.0 — 2026-11-21

### Settings and tags

- The settings window is organized into **tabs** (Capture, Data, Appearance,
  System) with a remembered selection, instead of one long scrolling list.
- New **Manage Tags** window (Settings → Data and the drawer's tag editor):
  create, rename, recolor and delete tags; deleting asks for confirmation and
  removes the tag from every item. Changes apply immediately.

### Memory

- The encrypted archive no longer keeps a second full copy of every item in
  memory to detect unchanged records; it stores SHA-256 fingerprints instead.
  Steady-state resident memory in the 10,000-item benchmark drops from ~353 MB
  to ~242 MB. The remaining ~359 MB peak is the one-time legacy migration.
- The benchmark now reports current resident bytes alongside the historical
  peak, so steady state and the migration peak are distinguishable.

### Localization

- `Localizable.xcstrings` is regenerated from the shipped `.strings` files by
  `scripts/sync-xcstrings.py` (325 keys, no mojibake); duplicate and conflicting
  `.strings` entries were removed (a German "Pinboard %d" was untranslated).

## 1.3.2 — 2026-11-21

### Fixes

- **Settings buttons work again.** The background-drag hit test converted the
  click point into the content view's flipped coordinate space before calling
  `hitTest` (which expects superview space). Clicks in the lower half of the
  settings window hit the background and were swallowed as window drags, so
  Export/Backup/Restore looked dead while the menu bar worked. The hit test now
  uses window base coordinates; the decision is a pure, unit-tested function.
- Verified with a real mouse click through the Accessibility API, plus a
  regression test asserting no visible control starts a window drag.

### Process

- Added `docs/DEBUGGING.md`: case study of the diagnosis loop and rules to avoid
  it (reproduce first, verify at the failing layer, instrument instead of
  guessing, distrust in-process event simulation).

## 1.3.1 — 2026-11-21

### Fixes

- Export, backup and restore now open their panels **as sheets attached to the
  settings window**. Free-floating modal panels of the accessory app could end up
  behind other windows or on another Space when the app was not frontmost, which
  looked like the buttons did nothing. Menu bar actions still fall back to
  app-modal presentation with an explicit activation request.
- Launch at login no longer claims the app is missing from the Applications
  folder when macOS simply has not registered it yet (`SMAppService.notFound`).
- Added a GUI-flow E2E check that clicks all three buttons and verifies the
  sheets open, plus a backup file round-trip test on disk (100 unit tests).

## 1.3.0 — 2026-11-21

### Export and backup

- **Export History…** writes the history (all items or one pinboard) as Plain
  Text, Markdown, JSON or CSV for use in other apps. JSON and CSV carry
  metadata (type, source app, timestamp, pinboards, tags, content hash); JSON
  also embeds images as base64. Markdown uses fenced blocks with metadata;
  plain text separates items with a `---` line.
- **Backup History…** saves a lossless `.cipbackup` snapshot of everything:
  items including images/RTF/HTML, pinboards, tags with assignments and smart
  filters. Encrypted with a user password by default (AES-256-GCM,
  PBKDF2-HMAC-SHA256, 210,000 rounds); an unencrypted option is offered with an
  explicit warning. Timestamps round-trip exactly.
- **Restore Backup…** merges a backup into the live history on any Mac:
  nothing is overwritten or deleted, duplicates are skipped by content hash,
  pinboards/tags/filters match by name, and tag assignments are re-attached.
- Available from Settings → Data and from the menu bar menu. Localized in
  German and English.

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