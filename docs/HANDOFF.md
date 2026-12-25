# Handoff — Cippenheimer

Maintainer orientation. Authoritative contributor rules are in
[../CONTRIBUTING.md](../CONTRIBUTING.md); architecture is in [../AGENTS.md](../AGENTS.md),
privacy in [../PRIVACY.md](../PRIVACY.md), and design rationale in
[DECISIONS.md](DECISIONS.md). Product requirements are in [REQUIREMENTS.md](REQUIREMENTS.md).

<!-- AI-HANDOFF:AUTO:START -->
Local integration snapshot. Refresh with `node scripts/handoff.mjs update`.

| Field | Value |
| --- | --- |
| Project | Cippenheimer |
| Branch | `release/final-cleanup` |
| Default branch | `main` |
| Toolchain | Swift 6.1 / Xcode 16.4, macOS 14+ |
| Stack | Swift Package, build.sh; no external package dependencies |
| Verification | macOS runtime pending; Linux static checks are not macOS verification |
<!-- AI-HANDOFF:AUTO:END -->

## Current state

- Version 1.4.5, build 18; minimum macOS 14; source version in `Resources/Info.plist`.
- SwiftPM / Swift 6.1 / Xcode 16.4; no external package dependencies.
- Encrypted AES-GCM per-record history with a macOS Keychain master key.
- No network, analytics or remote crash reporting; thumbnails remain in memory.
- Drawer, pinboards, tags, smart filters, export and password-protected backup.
- CI runs tests, universal packaging, E2E and the synthetic 10,000-item benchmark.
- Local integration branch: `release/final-cleanup`; repository remains private.

## Verification

```sh
swift test
SKIP_E2E=1 ./build.sh
./build.sh
./scripts/package-dmg.sh
```

E2E and packaging require macOS and a graphical session. Linux cannot compile
AppKit and does not verify macOS runtime behavior. See
[RELEASE_DECISION.md](RELEASE_DECISION.md) for the public-release gate and owner
decisions. The integrated audit changes include stronger backup-import bounds,
owner-only exports, additional privacy/settings tests, static CI policy checks
and full-history Gitleaks scanning.

## Known limitations

- Auto-paste falls back to copy-only unless Accessibility was already granted.
- Ad-hoc source builds are not notarized and may be blocked by Gatekeeper.
- Password-manager filtering is heuristic and cannot recognize every secret.
- Exports and unencrypted backups contain readable clipboard data.

## Release gates

- Do not publish the repository or change releases without explicit owner GO.
- Existing private DMG/SHA-256 assets must remain private until the owner selects
  a distribution option. No release/asset mutation is part of local integration.
- A real Mac is required for AppKit tests, Keychain, Accessibility, hotkey,
  Gatekeeper and launch-at-login verification.
- Never commit user clipboard data, credentials or signing material.
