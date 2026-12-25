# Decisions

Short architecture decision records (ADRs). Newest first.

## 2026-12-25 — Backup restores are hostile input; sensitive outputs are owner-only at creation

- **Context:** The pre-public audit re-checked restore/export paths. A syntactically valid
  backup can still be hostile because it is user-selected input, and exports/backups can
  contain the full clipboard history in a user-chosen directory.
- **Decision:** Apply capture-equivalent bounds during restore before items enter the
  encrypted store: HTML byte cap, file-count cap, image byte/pixel validation and favicon
  byte/pixel validation. Invalid nonessential favicons are stripped; invalid primary image
  or oversized payloads are skipped. The only tolerated cap overflow is the narrow legacy
  capture shape (at most two bytes over the cap and ending in U+FFFD), preserved exactly
  rather than silently truncated. Write exports/backups to a bounded random `0600`
  temporary file in the destination directory using `O_EXCL|O_NOFOLLOW`, remove inherited
  extended ACLs before payload bytes are written, then atomically rename it.
- **Consequences:** Backup parsing keeps its additive behavior but cannot use oversized
  embedded payloads as a memory/decompression vector. Sensitive output never exists as a
  newly created umask-readable or inherited-ACL-readable file, including when replacing a
  broader-permission file or using a destination filename near the filesystem limit.

## 2026-11-21 — Archive diffing uses fingerprints, not full item copies

- **Context:** `HistoryArchive.previous` retained a full `[UUID: ClipboardItem]`
  copy (including image/RTF payloads) solely to skip re-encoding unchanged records.
  Measurement showed the benchmark's ~359 MB peak is the one-time legacy migration;
  steady state was flat but carried that second payload copy.
- **Decision:** Store a SHA-256 fingerprint per item (`contentHash` already covers
  text/HTML/URL/color/files/RTF/image; favicon and metadata are added). Unchanged
  records are still reused without re-encoding; steady-state RSS drops ~353 → ~242 MB.
  The benchmark reports `resident_bytes` (current) next to `peak_resident_bytes`.
- **Consequences:** Correctness depends on the fingerprint covering every stored
  field; any new `ClipboardItem` field must be added to `fingerprint(of:)`. Further
  migration-peak reduction would need streaming JSON parsing and is deferred.

## 2026-11-21 — Settings tabs via toggled stacks, not NSTabView

- **Context:** The settings list grew long; tabs improve scannability. Existing tests
  require the window content view to stay an `NSScrollView` and the 580×720 default.
- **Decision:** A segmented header switches four prebuilt section stacks by `isHidden`
  inside the existing scroll view (NSStackView skips hidden arranged subviews). The
  selection is persisted (`Cippenheimer.settingsTab`). No NSTabView, no window-size change.
- **Consequences:** All controls exist in the hierarchy at once; visibility-based tests
  must select each tab before asserting. Resize/scroll guarantees are unchanged.

## 2026-11-21 — Export and backup are separate, restore merges

- **Context:** The user wants plain-text/Markdown export for other programs plus a
  backup function, and asked whether to combine them. Research: CopyQ separates
  Export/Import (optional password, import never overwrites) from directory-level
  backup; Maccy has no export (community CSV tools); Paste relies on iCloud sync.
- **Decision:** Two adjacent features in Settings → Data and the menu bar.
  **Export** is lossy and readable (TXT/MD/JSON/CSV, all history or one pinboard);
  JSON/CSV carry metadata and JSON embeds images. **Backup** is a lossless
  `.cipbackup` JSON envelope (items, pinboards, tags + assignments, smart filters),
  password-encrypted by default with AES-256-GCM + PBKDF2-HMAC-SHA256 (210k rounds,
  random salt); unencrypted is allowed with a warning. **Restore merges** (CopyQ
  model): dedupe by content hash, match pinboards/tags/filters by name, re-attach
  tag assignments via the returned ID maps; never delete or overwrite.
- **Consequences:** `HistoryExporter` and `HistoryBackupCodec` are pure and unit
  tested; `ClipboardStore.mergeImportedItems` is additive (no frozen signature
  changed). Backup timestamps use the shortest round-trippable string of
  `timeIntervalSinceReferenceDate` — JSON numbers and the 1970-epoch conversion
  both lose sub-second precision on Darwin. Tag/SmartFilter types live in the UI
  area but are referenced from Storage (same module); moving them to Models would
  break the frozen contract, so the coupling is accepted.

## 2026-11-21 — Releases are refreshed with every version bump

- **Context:** The `v1.1.0` tag predated the resizable drawer and the Releases page still
  showed 1.0.6 as latest, so GitHub did not reflect the shipped state.
- **Decision:** Every version bump ends with `scripts/publish-release.sh`: it verifies the
  repo is PRIVATE, the tag exists on origin and the DMG checksum, extracts the changelog
  section as notes, states the real signing status (stapler probe) and marks the current
  bundle version as Latest. The notarized `private-release` workflow remains the target
  path once Apple credentials exist; until then releases carry the locally verified ad-hoc
  universal DMG and say so explicitly.
- **Consequences:** Tag, bundle version, changelog, installed app and release always agree.
  Legacy ad-hoc releases (v1.0.0–v1.0.6) stay untouched until a deliberate cleanup.

## 2026-11-21 — Resizable overlay drawer with a remembered size

- **Context:** The borderless panel filled almost the whole screen width and could only
  be moved; it behaved like a strip, not like a window.
- **Decision:** Default to ~62 % of the screen width (minimum 720, maximum 1040 points)
  and add edge/corner resize handles to the borderless panel. Resize math lives in
  `DrawerResizeGeometry` (pure, unit tested); the frame stays inside the visible screen
  and respects a 720x360 minimum. The chosen size is stored under
  `Cippenheimer.drawerSize` and reused on the next launch.
- **Consequences:** The drawer feels like a normal macOS window; the filter bar's fixed
  control widths set the 720-point floor. Any future chrome must accept that minimum.

## 2026-11-21 — Adaptive drawer appearance instead of a fixed dark HUD

- **Context:** The panel used the permanently dark `.hudWindow` material while every
  card, tab and label color branched on `effectiveAppearance`. In light mode that
  produced dark-on-dark text and light controls on dark chrome.
- **Decision:** Use the adaptive `.popover` material, resolve every chrome color per
  appearance, and expose a System/Light/Dark preference (`DrawerAppearancePreference`).
  The preference applies to the panel, so dynamic colors follow it everywhere.
- **Consequences:** One design supports both modes; screenshots and contrast remain
  consistent. New chrome colors must use `DrawerTheme` helpers instead of hardcoding.

## 2026-11-21 — Dismiss on focus loss without stealing focus back

- **Context:** The drawer stayed floating after the user clicked another app.
- **Decision:** `windowDidResignKey` hides the drawer, but that path skips `onClose`
  so the remembered previous application is not activated. Menus, popovers, modal
  alerts and the quick preview suspend dismissal while they are open.
- **Consequences:** The drawer behaves like a utility overlay. Any new modal UI inside
  the drawer must raise the same guard or it will close the drawer mid-interaction.

## 2026-11-21 — Private-only distribution

- **Decision:** The GitHub repository and all releases stay private. Every push and the
  release workflow verify `visibility == PRIVATE` first. Releases are drafts with a
  universal, Developer ID-signed and notarized DMG plus SHA-256 checksum.
- **Consequences:** Without Developer ID credentials only ad-hoc signed local DMGs exist;
  Gatekeeper will warn on other Macs.

## 2026-11-21 — Encrypted per-record history archive

- **Context:** The single encrypted `items.json` was rewritten in full on every change and
  re-read on every drawer open.
- **Decision:** Keep the history in memory; persist each item as an immutable encrypted record
  in `records/`, committed atomically by an encrypted index (`items.json`, version 1) under a
  file lock. Writes are coalesced on a background queue. Legacy files migrate on first save
  with read-back verification. If loading fails, writes are blocked to protect the original.
- **Consequences:** Unchanged items are never re-encrypted; interrupted commits leave the
  previous generation readable.

## 2026-11-21 — No network access, no thumbnail files

- **Decision:** No URL metadata or favicon fetches (previously leaked hosts to Google);
  thumbnails live only in memory; the legacy PNG preview cache is deleted at launch.
- **Drawer:** The panel is prewarmed off screen at launch so the first hotkey press is fast.

## 2026-11-21 — Adopt the portable AI handoff kit

- **Context:** Another AI assistant must continue work without the previous chat.
- **Decision:** Keep `AGENTS.md`, `CLAUDE.md`, `docs/HANDOFF.md`, `docs/SESSIONS.md` and
  `docs/DECISIONS.md` in the repository; generate `docs/CONTEXT.md` on demand and keep it
  untracked.
- **Consequences:** The repo carries its own context. Session summaries are curated and
  portable; raw transcripts are not committed. `AGENTS.md` is now tracked.
- **Alternatives:** Rely on chat history (not portable), commit raw transcripts (noisy,
  privacy risk).

## 2026-11-19 — Apple frameworks only, no permission prompts

- **Context:** The app must be privacy-focused and avoid Input Monitoring/Accessibility prompts.
- **Decision:** Use Carbon `RegisterEventHotKey` and `NSPasteboard` polling; never request
  Accessibility. Auto-paste is best-effort only when access is already granted.
- **Consequences:** No system permission dialogs; auto-paste falls back to copy-only.
- **Alternatives:** `CGEventTap`/global event monitors (rejected: requires permissions).
