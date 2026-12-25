# Architecture decisions

Short records of durable design choices, newest first. Product requirements are
in [REQUIREMENTS.md](REQUIREMENTS.md).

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

## 2026-11-21 — Archive diffing uses fingerprints

`HistoryArchive.previous` stores SHA-256 fingerprints instead of full item
copies to skip re-encoding unchanged records. Every new stored field must be
covered by `fingerprint(of:)`; otherwise unchanged records can be reused
incorrectly.

## 2026-11-21 — Settings use toggled stacks

A segmented header switches four prebuilt section stacks inside the existing
scroll view rather than using `NSTabView`. Tests must select the relevant tab
before asserting visibility.

## 2026-11-21 — Export and backup are separate

Export produces readable interchange files and may lose binary payloads.
Backup is a lossless `.cipbackup` snapshot. Restore merges, deduplicates by
content hash and matches pinboards/tags/filters by name. Backup timestamps use
`timeIntervalSinceReferenceDate` strings to avoid JSON-number precision loss.

## 2026-11-21 — Encrypted per-record history archive

Each item is an immutable encrypted record under `records/`; an atomic encrypted
`items.json` index commits generations under a file lock. Writes are coalesced.
Legacy plaintext migrates with read-back verification, and failed loads block
writes to protect the original data.

## 2026-11-21 — No network access or thumbnail files

URL metadata and favicon fetching were removed. Thumbnails are decoded in memory
and a legacy preview cache is deleted at launch. The drawer is prewarmed off
screen to reduce first-open latency.

## 2026-11-21 — Resizable overlay drawer

The drawer defaults to roughly 62% of screen width, with a 720-point minimum and
1040-point cap. Every edge resizes; the chosen size is stored in user defaults.
Pure geometry helpers keep the frame on screen and are unit tested.

## 2026-11-21 — Adaptive appearance

Drawer chrome uses adaptive `.popover` material with per-appearance colors and a
System/Light/Dark preference. New chrome should use `DrawerTheme` helpers rather
than hardcoded colors.

## 2026-11-21 — Dismiss on focus loss

`windowDidResignKey` hides the drawer without reactivating the previous app.
Menus, popovers, alerts and quick previews suspend dismissal while open.

## 2026-11-19 — Apple frameworks and no permission prompts

Carbon `RegisterEventHotKey` and `NSPasteboard` polling avoid Input Monitoring.
Accessibility is used only for best-effort paste when already granted; otherwise
the app copies the item. No external package dependencies are allowed.
