# Architecture decisions

Short records of durable design choices, newest first. Product requirements are
in [REQUIREMENTS.md](REQUIREMENTS.md).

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
