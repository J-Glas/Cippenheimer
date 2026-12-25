# Session log

Portable, curated summary of what was discussed and done. Newest first.
This is **not** a raw transcript: keep it short, factual and free of secrets or user data.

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
  found no emails, IPv4s, private-key/token patterns or secret-like paths; commit identities
  use only `users.noreply.github.com`. GitHub issue/PR/release text scan found no matching
  secret/token/private-key/email patterns. Linux VM cannot compile macOS Swift/AppKit;
  macOS CI remains the required verification but does not start because of the account
  billing/spending-limit error, so compile/test verification is externally blocked.
- **GitHub surface:** repo still PRIVATE; 11 published non-draft releases v1.1.0–v1.4.5
  each carry a DMG + SHA256 asset (29.05 MiB of DMGs total, download count 0). No Actions
  artifacts and no configured environments were visible. Branch protection and repo secret
  names could not be read with the available GitHub integration permission.
- **Next:** Owner must fix GitHub Actions billing/spending limit for compile/test CI,
  review PR #6, and remove/unpublish release assets before any future public flip. No merge,
  visibility flip, release change or asset change was performed.

## 2026-11-22 — Re-verification of the audit + records-dir fix (1.4.5)

- **Asked:** "überprüfe nochmal ob alles aus dem security audit jetzt funktioniert/beoben wurde".
- **Done:** Re-ran the full suite (134/134), E2E 52/52 + extended 11/11, gitleaks 0/0,
  CI green; checked live permissions. Found `records/` still 0755 (cipher created it
  without tightening) — fixed in `atomicWrite` (0700), live dir tightened, added
  `recordDirectoryIsOwnerOnly`. Shipped as **1.4.5** (private). Updated handoff docs.
- **Verified:** all audit findings mapped to passing tests / live checks; app running,
  no crashes; repo PRIVATE.
- **Next:** Nothing required; only owner-cancelled / deliberately-deferred items remain.

## 2026-11-21 — Final hardening round (1.4.3)

- **Asked:** "alles auf einmal umsetzen und aufhören" — finish everything, stop asking.
- **Done:** Generation counter + encrypted high-water (rollback rejected); tags/smart-
  filters plaintext-downgrade guard; import byteSize recompute; fingerprint favicon
  flag; verified CI action SHAs vs upstream tags. Deliberately deferred XPC helper,
  vendored Argon2id, off-main capture refactor, .icns generation, path existence checks
  (disproportionate risk for LOW/INFO residuals) — documented in NEXT.md.
- **Verified:** swift test 133/133; E2E 52/52 + extended 11/11; gitleaks 0/0.
- **Next:** Nothing required. Public publication still gated on explicit owner authorization.

## 2026-11-21 — Independent review + second remediation round (1.4.2)

- **Asked:** "steht noch etwas aus, auch im bezug auf meinen langen security prompt".
- **Done:** Completed Phase 12.5 (independent reviewer agent) and Phase 9 shellcheck
  (installed 0.11.0, all scripts clean). The reviewer found a real CIP-04 downgrade
  bypass (plaintext index-shaped object), a TOCTOU, a migration-lockout regression,
  and edge gaps in CIP-01/02/05/08/18/03. All fixed in `83afd90`, shipped as **1.4.2**.
- **Verified:** swift test 130/130; E2E 52/52 + extended 11/11; gitleaks 0/0.
- **Next:** Only owner-cancelled items and optional P3 remain (NEXT.md).

## 2026-11-21 — Pre-publication security audit + remediation (1.4.1)

- **Asked:** Full local security/privacy audit before any future public release; then
  "mach alles ohne zu stoppen" / "weiter bis alles fertig" — finish autonomously.
- **Done:** Two read-only subagents + independent verification. No secrets/real PII in
  tree or history; no CRITICAL/HIGH. Fixed all MEDIUM + most LOW findings across six
  commits (capture/restore caps, CSV neutralization, 0700/0600 permissions, plaintext-
  index guard, AAD record binding, KDF 600k + header, import hash recomputation + policy
  + path sanitization, O_NOFOLLOW + private fallback, SHA-pinned CI actions). Wrote
  `security-audit/` reports (Report/Findings/Remediation/Checklist/Status/Threat-Model).
  Merged to `main`, shipped as **1.4.1** (private release). Recorded owner-only blockers
  in `NEXT.md` (notarization credentials, keychain decision, legal, release-asset policy).
- **Verified:** `swift test` 125/125; E2E 52/52 + extended 11/11; benchmark p95 ~17 ms;
  gitleaks 0/0 (history + tree). Nothing made public.
- **Next:** Owner decisions in NEXT.md; optional P3 hardening.

## 2026-11-21 — Polish backlog: settings tabs, tag manager, memory, xcstrings (1.4.0)

- **Asked:** "leg los" on the optional backlog.
- **Done:** Tabbed settings (segmented header, remembered tab, stacks toggled inside the
  existing scroll view); Manage Tags window (create/rename/recolor/delete, confirm on
  delete) from Settings → Data and the drawer tag editor; archive diffing now stores
  SHA-256 fingerprints instead of a full second item copy; benchmark reports current
  resident bytes; `Localizable.xcstrings` regenerated by `scripts/sync-xcstrings.py`
  and duplicate/conflicting `.strings` entries removed.
- **Verified:** `swift test` 104/104; benchmark peak ~359 MB (migration), steady-state
  resident ~242 MB (was ~353 MB), p95 ~15 ms; package-dmg E2E + benchmark green.
- **Next:** Notarization still needs Apple credentials.

## 2026-11-21 — Real root cause of dead settings buttons (1.3.2) + debugging playbook

- **Asked:** Buttons still dead in 1.3.1; menu bar works. Later: explain the diagnosis
  loop and remember it.
- **Done:** Reproduced with a real CGEvent click via Accessibility; instrumented
  `sendEvent`/hit test/action in the live app. Root cause: the background-drag hit test
  converted the point into the content view's flipped space before `hitTest` (superview
  space expected) → lower-half clicks swallowed as drags. Fixed the coordinate space and
  extracted `SettingsWindow.shouldStartBackgroundDrag` (pure, unit tested for every visible
  control). Reverted the E2E probe to `performClick` (in-process synthetic events do not
  drive NSButton tracking). Wrote `docs/DEBUGGING.md` with the loop analysis and six rules.
- **Verified:** real mouse click opens the Backup sheet (instrumented run showed
  `ACTION backupHistory action received`); `swift test` 102/102; package-dmg E2E + benchmark.
- **Next:** Notarization still needs Apple credentials.

## 2026-11-21 — Data action buttons fixed (1.3.1)

- **Asked:** Backup/restore buttons did nothing in the settings window.
- **Done:** Proved wiring and panel presentation with a GUI-flow E2E probe; root cause
  was free-floating modal panels of the accessory app opening behind other windows or
  Spaces when inactive. Rewrote all three flows as **sheets on the settings window**
  (async completion handlers, password retry keeps the panel). Fixed the launch-at-login
  message for `SMAppService.notFound`. Added a permanent GUI-flow probe and a backup
  file round-trip test.
- **Verified:** `swift test` → 101/101; E2E 52/52 + extended 11/11 (button-flow probe
  opens and dismisses all three sheets); DMG 1.3.1 via package-dmg.sh.
- **Next:** Notarization still needs Apple credentials.

## 2026-11-21 — Export, backup and restore (1.3.0)

- **Asked:** Plain-text/Markdown export for other programs plus a backup function;
  decide separate vs combined based on other clipboard managers and best practices.
- **Done:** Researched CopyQ/Maccy/Paste; chose separate-but-adjacent (CopyQ model).
  Export (TXT/MD/JSON/CSV, all or one pinboard), lossless password-encrypted
  `.cipbackup` (AES-256-GCM + PBKDF2-SHA256 210k), merge-restore that never overwrites.
  Settings → Data + menu bar, DE/EN. Fixed two date-precision traps so backups are
  truly lossless (reference-date strings, not JSON numbers / 1970 epoch).
- **Verified:** `swift test` → 99/99; `./scripts/package-dmg.sh` → E2E 51/51 +
  extended 10/10 (new `extended.data.portability` probe), benchmark p95 ≈ 19 ms /
  cold ≈ 16 ms; `dist/Cippenheimer-1.3.0-universal.dmg` + SHA-256; installed 1.3.0
  and relaunched (no crash logs).
- **Next:** Notarization still needs Apple credentials; optional polish backlog unchanged.

## 2026-11-21 — Requirements file as the single source of truth

- **Asked:** Record all user requirements in a project file so any other AI always knows
  the current state and the goal.
- **Done:** Created `docs/REQUIREMENTS.md` (product goal, standing rules S1–S6, release
  acceptance criteria, dated requirement log with status/evidence, current state, open
  goals). Wired into `AGENTS.md` (read/update protocol), `docs/HANDOFF.md` (pointer) and
  `scripts/handoff.mjs` (included in `pack`, required by `check`).
- **Verified:** `node scripts/handoff.mjs check` → OK; `pack` includes REQUIREMENTS.md.
- **Next:** Every new user requirement gets a dated entry here; notarization still blocked.

## 2026-11-21 — Releases brought in sync (1.1.0 + 1.2.0 published)

- **Asked:** The GitHub release was still old; releases must always be updated with changes.
- **Done:** Added `scripts/publish-release.sh` (PRIVATE check, tag + checksum verification,
  changelog notes, signing-status probe, Latest marking). Published releases for `v1.1.0`
  and `v1.2.0` with the verified universal DMGs + SHA-256; 1.2.0 is now **Latest**.
  Documented the rule in README, DECISIONS and the AGENTS handoff protocol.
- **Verified:** `gh release list` → 1.2.0 Latest, assets present, not draft; CI run
  44916505913 on `b3dee0c` → success.
- **Next:** Notarized releases via the `private-release` workflow once Apple credentials
  exist; optional cleanup of legacy v1.0.x releases.

## 2026-11-21 — Version alignment: 1.2.0 tagged with the resizable drawer

- **Asked:** Changes seemed missing on GitHub; always commit and push after changes.
- **Done:** Verified `main` already contained the resize commits (`5a567ee`, confirmed via
  GitHub API). The mismatch was the tag: `v1.1.0` predated the feature while the changelog
  and installed app claimed 1.1.0. Bumped to **1.2.0** (build 9), moved the resize entry
  into its own changelog section, refreshed HANDOFF, rebuilt and reinstalled.
- **Verified:** `swift test` → 76 passed; `./scripts/package-dmg.sh` → E2E 50/50,
  benchmark p95 ≈ 21 ms / cold ≈ 17 ms, `dist/Cippenheimer-1.2.0-universal.dmg` + SHA-256.
- **Next:** Tag `v1.2.0` pushed; private draft release still needs Apple credentials.

## 2026-11-21 — Drawer becomes a resizable window (follow-up)

- **Asked:** The drawer spanned the display and could only be dragged; it should shrink
  like a normal macOS window.
- **Done:** Default width is now ~62 % of the screen (720-1040 pt, 720x360 minimum),
  every edge/corner resizes it with standard cursors, the frame stays on screen and the
  size is remembered. The top-centre grip still moves the drawer. Added
  `DrawerResizeGeometry` with 13 unit tests and an E2E check that rejects a full-width
  default. Fixed the drawer-position test to use the panel's own screen.
- **Verified:** `swift test` → 76 tests passed; `./build.sh` → E2E 50/50; installed
  1.1.0 on this Mac and relaunched.
- **Next:** Developer ID signing/notarization still needs Apple credentials.

## 2026-11-21 — CI repair, premium drawer polish, onboarding (continuation)

- **Asked:** Continue the professional upgrade after Codex ran out of quota; repository and
  releases must stay private.
- **Done:** Fixed the Swift type-checker timeout that kept CI red, pinned Xcode 16.4, declared
  the FileTimestamp privacy reason and completed the bundle metadata. Added an adaptive
  light/dark drawer with a System/Light/Dark setting, focus-loss dismissal that does not steal
  focus back, working keyboard shortcuts after a mouse click (Cmd+A/C/E, Delete, Opt+Cmd+C,
  Home/End/Page Up/Down, Shift+Arrow), type-to-filter, Escape layering, Cmd+P anchored to the
  card, paused menu-bar badge with the live shortcut, an app picker for exclusions, a localized
  VoiceOver hint set, off-main quick-preview decoding with capped text, thumbnail prewarm,
  empty-state symbols, a first-run welcome assistant and a CHANGELOG/README release section.
  Fixed an E2E helper that paused the store before writing the pasteboard; unpausing resets the
  change counter by design, so no capture ever happened.
- **Decisions:** See `docs/DECISIONS.md` (adaptive appearance, focus-loss dismissal).
- **Verified:** `swift test` → 63 tests passed; `SKIP_E2E=1 ./build.sh` → exit 0;
  `./scripts/package-dmg.sh` → universal DMG, E2E 49/49 on the installed copy,
  benchmark p95 16 ms / cold 12 ms; CI run 44913709483 green (first green run of the
  repository) after pinning Xcode 16.4, fixing the type-checker budget, the lipo
  architecture check and the screen-dependent settings-window tests.
- **Next:** Developer ID signing/notarization still needs Apple credentials; merge to `main`
  and tag `v1.1.0` after a final review.

## 2026-11-21 — Private professional upgrade (Codex → Antigravity handoff)

- **Asked:** Audit against leading clipboard managers (Maccy, Paste), then rebuild into a
  production-grade, installable app. Repository must stay **private**.
- **Done:** Codex implemented the baseline (uncommitted when it ran out of quota); Antigravity
  verified and committed it on `codex/private-clipboard-upgrade`:
  encrypted per-record `HistoryArchive` with atomic index commit and resumable migration,
  coalesced background `HistoryWriter`, write-protection when history cannot be read,
  user app exclusions, pause hardening, removal of all URL/favicon network fetches,
  in-memory-only thumbnails with legacy PNG cache purge, viewport-only collection layout,
  Cmd+P pinboard assignment, universal build, DMG script, private release workflow and
  a 10,000-item drawer benchmark. Antigravity added: off-screen drawer prewarm at launch,
  benchmark fix for debounced search, Cmd+V waits for target activation (session tap).
- **Decisions:** See `docs/DECISIONS.md` (history archive, privacy, private release).
- **Verified:** `swift test` → 63 tests passed; `SKIP_E2E=1 ./build.sh` → exit 0;
  `--benchmark-drawer` (10,000 items) → p95 13 ms, cold 21 ms, search 59 ms, prewarm 131 ms.
- **Next:** Developer ID signing + notarization need Apple credentials (only a local
  "LeisteDev" identity exists); merge the branch after review.

## 2026-11-21 — Portable AI handoff kit installed

- **Asked:** Make the repository easy to hand to another AI assistant with context about what
  was done.
- **Done:** Added the handoff protocol to `AGENTS.md`, created `CLAUDE.md`, `docs/HANDOFF.md`,
  `docs/SESSIONS.md`, `docs/DECISIONS.md`, `scripts/handoff.mjs` and the `docs/CONTEXT.md`
  ignore entry. Removed `AGENTS.md` from `.gitignore` so the instructions travel with the repo.
- **Decisions:** Curated session log instead of raw transcripts; context pack generated on demand.
- **Verified:** `node scripts/handoff.mjs check`. The build/test suite was not rerun in this session.
- **Next:** Fill in project-specific goals at the next working session.

## 2026-11-20 — Floating drawer and settings fixes

- **Done:** Draggable floating drawer with preserved position; reliable settings activation and
  resizing; floating-window audit tests; version 1.0.5.
- **Verified:** `swift test` and the E2E suite at that time.
- **Next:** Continue with whatever the next session records.
