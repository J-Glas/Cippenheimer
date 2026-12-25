# Product requirements

This document summarizes maintained product requirements. Contributor rules and
verification commands live in [../CONTRIBUTING.md](../CONTRIBUTING.md).

## Product goal

Cippenheimer is a fast, keyboard-driven macOS clipboard manager with local
encrypted history, pinboards, tags, smart filters, export and backup. It targets
macOS 14 or later on Apple Silicon and Intel Macs.

## Standing requirements

1. **Local by default.** No network, analytics, cloud sync or remote crash
   reporting.
2. **Private capture.** Poll the pasteboard with Carbon hotkeys; do not request
   Input Monitoring or Accessibility to read history.
3. **Protected storage.** Encrypt local history with AES-GCM and keep the master
   key in the macOS Keychain. Fail closed instead of overwriting unreadable data.
4. **User control.** Provide pause, exclusions, retention, history clearing,
   sensitive-content filtering and transparent export/backup behavior.
5. **Native experience.** Accessory/menu-bar app with search, cards/list layout,
   pinboards, tags, keyboard navigation and direct paste when permission already
   exists.
6. **Portable source build.** Build with Apple frameworks and no external package
   dependencies. Keep local build and test instructions reproducible.
7. **Honest documentation.** Verify privacy, permission and release claims against
   the source. Never include real clipboard data in documentation or tests.

## Acceptance checks

- Unit/UI suite: `swift test`.
- Build and optional E2E: `SKIP_E2E=1 ./build.sh` or `./build.sh`.
- Universal package, installed-copy E2E and benchmark:
  `./scripts/package-dmg.sh`.
- Drawer benchmark: p95 below 200 ms for 10,000 synthetic items.
- Privacy manifest and shipped behavior remain consistent.

Status: 1, 2, 5 are met (p95 ≈ 21 ms, E2E 50/50, CI green). 3 and 4 are **blocked** on
Apple credentials (see Open goals). Current releases are ad-hoc signed and say so.

## Requirement log (newest first)

### 2026-12-25 — Final private public-release cleanup
- **Requirement:** Integrate current audit PRs locally, fix local blockers, run
  available verification, and keep GitHub strictly read-only. No public flip,
  release/asset change, real installer, update or synthetic-data substitution.
- **Status:** PRs #4, #5 and #6 merged locally into `release/final-cleanup`.
  Conflict resolutions preserve the concise docs plus both audit records. The
  missing handoff auto markers introduced by integration were restored and the
  stale 210,000-round backup comment was corrected to describe current 600,000
  rounds and legacy compatibility. Eight PR #6 commits with a private identity
  domain were squashed locally into a noreply-identity integration commit; the
  unchanged remote PR remains an owner-action publication blocker.
- **Verified:** local static checks and full-history Gitleaks; exact results and
  external macOS/billing/release blockers are in the final-cleanup repo report.
- **Next:** Owner must resolve GitHub Actions billing, provide macOS verification,
  and choose a release-asset distribution option before any public GO.

### 2026-12-25 — Issue #2 tests, code quality and CI
- **Requirement:** Work autonomously on `audit/step-tests-ci` against `main`; no
  behavior changes, no new app dependencies, synthetic test data only. Jens explicitly
  opted not to activate GitHub Actions; perform the available validation locally on Arch
  and never present Linux results as macOS verification.
- **Status:** implementation and local Arch validation complete in PR #5. Baseline `main`
  CI run 44998766346 was green (134 tests, E2E 52/52, extended 11/11). Repository remains
  private; macOS runtime verification remains open.
- **Verified:** `git diff --check`, ShellCheck 0.12.0, actionlint 1.7.12, Gitleaks 8.30.1
  (58 commits, no leaks), handoff check, workflow commit-SHA policy, Swift 6.1.2 parse of
  all 61 Swift files, SwiftPM manifest (0 dependencies), and 12/12 existing HistoryExportTests
  in an isolated Foundation-only harness. Full `swift test` reaches compilation and fails
  with `no such module 'AppKit'`, as expected on Linux.
- **Next:** A real Mac is still required for AppKit build/tests, Keychain, Accessibility,
  hotkey, Gatekeeper and launch-at-login behavior. No merge, public flip or release without
  explicit owner GO.
### 2026-12-25 — Independent public-release security gate (Issue #1)
- **Requirement:** Before any explicit owner GO, audit the private repository and its
  GitHub surface for secrets/personal data, clipboard privacy, encryption/Keychain,
  concealed-content handling, untrusted parser bounds, auto-paste, zero-network and
  release assets. Work on `audit/devin-security-public-release`, open a PR with a
  `PUBLIC_RELEASE_VERDICT`, use only synthetic fixtures, never merge, never flip
  visibility and never change releases/assets.
- **Status:** in progress. Full-ref automated scans found no secret leak in blob content;
  parser/import and owner-only-output hardening is implemented on the audit branch, including
  inherited ACL removal, bounded temporary names and lossless legacy UTF-8-boundary restore
  handling. Published private release assets and the audit branch's own non-noreply commit
  metadata are owner-action blockers for any future visibility flip. macOS CI is externally
  blocked before startup by the account billing/spending-limit error, so compile/test
  verification remains outstanding.

### 2026-11-21 — Pre-publication security & privacy audit
- **Requirement:** Audit the whole codebase for risks that would matter if the repo
  ever became public; then finish all remediation autonomously ("mach alles ohne zu
  stoppen", "weiter bis alles fertig"). Never publish; no external uploads; mask secrets.
- **Status:** done — see `security-audit/` (Report/Findings/Remediation/Checklist).
  No CRITICAL/HIGH; no secrets/real PII. All MEDIUM + most LOW fixed, shipped as 1.4.1
  (private). Owner cancelled notarization, keychain device-binding and legal/provenance
  review (2026-11-21). Adopted release-asset policy: binaries stay private; strip all
  release assets before any public flip. See `NEXT.md`. Publication gated on explicit
  owner authorization.

### 2026-11-21 — Background-first execution (standing rule)
- **Requirement:** Never steal focus during automated work in the active session:
  no app activation, no global `CGEvent` posts; prefer AX actions and window-specific
  captures. Foreground-dependent tests (real clicks, hotkeys, paste) are gated
  (`E2E_FOREGROUND=1`) and deferred to isolated/night sessions. Git/GitHub operations
  are pre-approved. Retry without hanging (bounded commands, no lost background shells).
- **Status:** adopted — `docs/DEBUGGING.md` procedure updated accordingly.

### 2026-11-21 — Optional polish backlog ("leg los")
- **Requirement:** Work through the optional backlog: memory optimization, Settings tabs,
  tag rename/recolor/delete UI, and `Localizable.xcstrings` cleanup.
- **Status:** done in **1.4.0**.
  - Settings tabs (Capture/Data/Appearance/System, remembered selection).
  - Manage Tags window (create/rename/recolor/delete) from Settings → Data and the drawer.
  - Memory: archive keeps SHA-256 fingerprints instead of a second full item copy;
    benchmark steady-state RSS ~353 → ~242 MB; peak (~359 MB) is the one-time migration.
    Benchmark reports current resident bytes next to the peak.
  - xcstrings regenerated via `scripts/sync-xcstrings.py` (325 keys); duplicate/conflicting
    `.strings` entries removed.
- **Verified:** `swift test` 104/104; package-dmg E2E + benchmark; real settings/tag flows.

### 2026-11-21 — Backup/restore buttons appeared dead (bug report)
- **Requirement:** "backup und restore knopf funktioniert noch gar nicht"; later clarified:
  the menu bar works, the settings-window buttons do not.
- **First hypothesis (wrong):** free-floating modal panels behind other windows → sheets
  (1.3.1). The E2E probe used `performClick`, which bypassed the failing layer, so it
  could not catch the real bug. See `docs/DEBUGGING.md` for the loop analysis.
- **Root cause (proven by instrumenting the live app):** `SettingsWindow`'s background-drag
  hit test converted the click point into the content view's flipped space before calling
  `hitTest` (which expects superview space). Clicks in the lower window half hit the
  background and were swallowed as window drags.
- **Fix (1.3.2):** hit test in window base coordinates; decision extracted into the pure
  `SettingsWindow.shouldStartBackgroundDrag` and unit tested for every visible control.
  Sheets from 1.3.1 are kept (better UX). Verified with a real mouse click via Accessibility.
- **Status:** fixed.

### 2026-11-21 — Debugging loop must not repeat (process requirement)
- **Requirement:** "du warst in einem endlosen loop gefangen – finde raus warum und merke
  dir das fürs nächste mal".
- **Status:** done — `docs/DEBUGGING.md` records the case study, six rules (reproduce first,
  verify at the failing layer, instrument instead of guessing, stop after two failed
  hypotheses, distrust in-process event simulation, record evidence) and a real-click
  procedure. Linked from `AGENTS.md`.

### 2026-11-21 — Data export (plain text, Markdown) + backup/restore
- **Requirement:** Export clipboard data as plain text and Markdown so it can be imported
  into other programs later; add a backup function. Decide whether export and backup
  should be separate or combined, based on how other clipboard managers do it and on
  best practices.
- **Decision (research: CopyQ, Maccy, Paste):** separate but adjacent. Export = lossy,
  readable interchange (TXT/MD/JSON/CSV, all history or one pinboard). Backup = lossless
  `.cipbackup` (items incl. images, pinboards, tags, smart filters), password-encrypted
  by default. Restore = merge, never overwrite (CopyQ model). See `docs/DECISIONS.md`.
- **Status:** implemented in **1.3.0** — Settings → Data + menu bar; German/English;
  23 new unit tests (99 total) and an E2E probe for export/backup/merge.

### 2026-11-21 — Requirements must live in the project (S6)
- **Requirement:** Write all user requirements into a project file any AI can read, so
  the current state and the goal are always clear.
- **Status:** done — this file, wired into `AGENTS.md`, `scripts/handoff.mjs` (pack/check)
  and `docs/HANDOFF.md`.

### 2026-11-21 — Releases must always be up to date (S5)
- **Requirement:** The GitHub release was still old after changes; it must always be
  adjusted accordingly.
- **Status:** done — `scripts/publish-release.sh` created; releases `v1.1.0` and `v1.2.0`
  published in the private repo with verified universal DMG + SHA-256; **1.2.0 is Latest**.
  Rule recorded in `AGENTS.md` and `docs/DECISIONS.md`.

### 2026-11-21 — Push after every change
- **Requirement:** Changes must always be pushed to GitHub following best practices.
- **Status:** done/verified — `main` matched `origin/main` at the time; the perceived gap
  was the stale `v1.1.0` tag, fixed by the 1.2.0 bump. Process: verify PRIVATE → commit →
  push → tag → release.

### 2026-11-21 — Drawer must resize like a normal macOS window
- **Requirement:** The drawer spanned the screen and could only be dragged; it must
  shrink/grow dynamically like a normal window.
- **Status:** done in **1.2.0** — proportional default (~62 % of screen width, 720–1040 pt),
  every edge/corner resizable with standard cursors, 720×360 minimum, stays on screen,
  size remembered (`Cippenheimer.drawerSize`), top-centre grip still moves it.
  Verified: 76 unit tests, E2E 50/50 incl. a check rejecting a full-width default.

### 2026-11-20/21 — Commercial-grade upgrade (continuation after Codex quota)
- **Requirement:** Turn Cippenheimer into a commercial-grade, installable app: premium
  UI/UX, performance, privacy, `.app`/DMG; keep everything private; delete the public
  releases repo; make the other private project repos private.
- **Status:** done in **1.1.0** — encrypted per-record history, no network, sensitive-content
  filter, adaptive light/dark drawer, focus-loss dismissal, full keyboard model, onboarding,
  thumbnail prewarm, universal DMG pipeline, first green CI. Public releases repo deleted;
  Other private project repos set to private. Remaining gap: notarization (see Open goals).

## Current state (summary)

- Version **1.4.5** (build 18) on `main`, tag `v1.4.5`, private release **Latest**.
- Baseline: 134 unit tests, E2E 52/52, extended 11/11, benchmark p95 ≈ 45 ms, CI green.
  PR #5 strengthens tests/CI; local Arch static/pure tests pass, macOS runtime is unverified.
- Exact git/verification facts: `docs/HANDOFF.md` (auto-generated block).

## Open goals / backlog

1. **Notarization (blocked, needs user action):** Apple Developer ID Application `.p12` +
   App Store Connect notary API key as the six secrets (`SIGN_IDENTITY`,
   `CERTIFICATE_P12_BASE64`, `CERTIFICATE_PASSWORD`, `NOTARY_KEY_BASE64`, `NOTARY_KEY_ID`,
   `NOTARY_ISSUER`) and the `private-release` environment. Then dispatch **Prepare private
   draft release** with the current tag and replace the ad-hoc release.
2. **Launch at login:** not enabled; the app does not survive a reboot until the user
   toggles Settings → "Beim Anmelden öffnen" (`SMAppService`).
3. **Cleanup (optional):** retire legacy ad-hoc releases `v1.0.0`–`v1.0.6`; binaries for
   1.0.0–1.0.4 no longer exist anywhere.
4. **Polish (optional audit items):** peak memory ~396 MB → lazy-load large image payloads;
   tabbed Settings; tag rename/recolor/delete UI; search-match highlighting; Cmd+1–9 card
   hints; regenerate corrupted `Localizable.xcstrings` (mojibake, 240 vs 250 keys).
5. **Issue #2 macOS verification:** GitHub Actions will not be activated per Jens
   (2026-12-25). A real Mac is still required for the remaining runtime checks.

Historical platform-specific results are recorded in
[../CHANGELOG.md](../CHANGELOG.md). Do not treat historical measurements as a
fresh verification result.
