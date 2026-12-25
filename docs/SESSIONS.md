# Development notes

Concise, contributor-useful milestones. Detailed user-facing changes are in
[../CHANGELOG.md](../CHANGELOG.md); durable design rationale is in
[DECISIONS.md](DECISIONS.md). Raw chat transcripts and personal session details
are intentionally not stored here.

## 2026-11-22 — 1.4.5 storage permissions

- Tightened encrypted `records/` directory permissions to 0700 while retaining
  0600 files.
- Recorded a regression test for owner-only record directories.

## 2026-11-21 — 1.4.3 final hardening

- Added rollback protection for the encrypted index.
- Rejected plaintext downgrade for tags and smart filters after migration.
- Recomputed imported byte sizes and included favicon presence in fingerprints.
- Verified pinned CI action SHAs.

## 2026-11-21 — 1.4.2 independent review

- Rejected plaintext index-shaped JSON once encrypted records exist.
- Closed read/migration races and bounded backup restore input.
- Validated image dimensions and payload caps before decoding.
- Bound legacy records to authenticated identities and tightened file writes.

## 2026-11-21 — 1.4.1 privacy hardening

- Bounded clipboard capture and backup imports.
- Neutralized CSV spreadsheet formulas.
- Applied user-private directory/file permissions.
- Added AES-GCM authenticated identities, PBKDF2 backup headers and a
  non-symlink history lock with a private fallback path.

## 2026-11-21 — 1.4.0 settings, tags and memory

- Added tabbed settings and a tag manager.
- Replaced full-item archive diff copies with SHA-256 fingerprints.
- Regenerated the localization catalog from shipped English/German strings.

## 2026-11-21 — export, backup and restore

- Added TXT/Markdown/JSON/CSV export and lossless `.cipbackup` snapshots.
- Password-protected backups use AES-GCM with PBKDF2-HMAC-SHA256; restore merges
  without overwriting existing items.

## 2026-11-20/21 — native clipboard manager baseline

- Added encrypted per-record history, a floating drawer, pinboards, keyboard
  navigation, adaptive appearance, onboarding, universal packaging and E2E.
- Removed URL metadata/favicon network fetching and on-disk thumbnail caching.
