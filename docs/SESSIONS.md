# Development notes

Concise, contributor-useful milestones. Detailed user-facing changes are in
[../CHANGELOG.md](../CHANGELOG.md); durable design rationale is in
[DECISIONS.md](DECISIONS.md). Raw chat transcripts and personal session details
are intentionally not stored here.

## 2026-12-25 — Issue #1 public-release security gate (audit branch)

- **Asked:** Audit the private repo before any owner-approved public release: full history,
  GitHub surface, encryption/Keychain, concealed items, parsers, auto-paste, zero-network
  and release assets. No merge, no visibility flip, no release/asset changes; synthetic
  fixtures only.
- **Done:** Claimed Issue #1, created `audit/devin-security-public-release`, inventoried
  branches/tags/releases/workflows, scanned all fetched refs (including sibling audit PR
  heads) with gitleaks/trufflehog and custom email/IP/secret-path checks, and reviewed the
  clipboard/storage/system/supply-chain code paths. Implemented behavior-preserving
  hardening fixes: hostile backup images/HTML/file lists/favicons are bounded before import;
  legacy U+FFFD UTF-8-boundary captures remain losslessly restorable; exports/backups are
  written owner-only from creation with inherited extended ACLs stripped before payload
  bytes, bounded temporary filenames and atomic rename. Added synthetic regression tests.
  Opened PR #6 with `PUBLIC_RELEASE_VERDICT: NO-GO` and triaged all Devin Review findings.
- **Verified locally:** gitleaks exit 0 / no leaks; trufflehog exit 0 / no findings
  (1,119 chunks, 1,353,973 bytes); custom scan of 26 refs, 66 commits and 398 unique blobs
  found no emails, IPv4s, private-key/token patterns or secret-like paths in blob content.
  Pre-existing commit identities used only `users.noreply.github.com`, but the pushed audit
  branch's own commits use a non-noreply identity domain; that metadata is
  a public-flip blocker and was not rewritten because the owner rule forbids history rewrite.
  GitHub issue/PR/release text scan found no matching
  secret/token/private-key/email patterns. Linux VM cannot compile macOS Swift/AppKit;
  macOS CI remains the required verification but does not start because of the account
  billing/spending-limit error, so compile/test verification is externally blocked.
- **GitHub surface:** repo still PRIVATE; 11 published non-draft releases v1.1.0–v1.4.5
  each carry a DMG + SHA256 asset (29.05 MiB of DMGs total, download count 0). No Actions
  artifacts and no configured environments were visible. Branch protection and repo secret
  names could not be read with the available GitHub integration permission.
- **Next:** Owner must fix GitHub Actions billing/spending limit for compile/test CI,
  review PR #6, choose an owner-approved cleanup path for the branch's non-noreply commit
  metadata, and remove/unpublish release assets before any future public flip. No merge,
  visibility flip, release change or asset change was performed.


## 2026-12-25 — Issue #2 tests, code quality and CI

- **Asked:** Own issue #2 autonomously on `audit/step-tests-ci`; no behavior/dependency
  changes, synthetic data only, no merge/public/release. After the Actions billing blocker,
  Jens explicitly chose local Arch validation instead of activating GitHub Actions.
- **Done:** Expanded sensitive pasteboard tests to seven required cases; added invalid
  retention/hotkey/history-limit fallback tests; removed three baseline compiler-warning
  classes without runtime behavior changes; added static policy checks, commit-SHA action
  verification and Gitleaks; documented fresh-clone build and CI limits. Opened PR #5.
- **Decisions:** Verdict is `NO-GO` because macOS runtime checks remain unverified. Linux
  results are reported only as static/pure-code evidence. Removed only an unreachable
  nil-coalescing fallback; effective runtime behavior is unchanged.
- **Verified:** Baseline CI run 44998766346 green (134 tests, E2E 52/52, extended 11/11).
  Local Arch: ShellCheck/actionlint/Gitleaks (no leaks), handoff/workflow-SHA checks, Swift
  parse 61/61 files, SwiftPM manifest with 0 dependencies, and existing HistoryExportTests
  12/12 in an isolated harness all pass. Full `swift test` fails only at `no such module 'AppKit'`.
- **Next:** Real-Mac runtime verification if desired. Repository remains private; nothing
  merged or released.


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
