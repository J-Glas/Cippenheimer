# Handoff — Cippenheimer

This file is a short orientation aid for maintainers. The authoritative
contributor workflow is [../CONTRIBUTING.md](../CONTRIBUTING.md); architecture is
in [../AGENTS.md](../AGENTS.md), privacy in [../PRIVACY.md](../PRIVACY.md), and
design rationale in [DECISIONS.md](DECISIONS.md).

<!-- AI-HANDOFF:AUTO:START -->
Current maintained version: **1.4.5**. Branch: `main`. Minimum macOS: **14**.
Toolchain: Swift 6.1 / Xcode 16.4 in CI. Package: SwiftPM with no external
package dependencies.
<!-- AI-HANDOFF:AUTO:END -->

## Verification

```sh
swift test
SKIP_E2E=1 ./build.sh
./build.sh
./scripts/package-dmg.sh
```

E2E and packaging require macOS and a graphical session. Do not run them on
Linux or claim macOS validation from another platform.

## Current state

- Version 1.4.5, build 18; source version is in `Resources/Info.plist`.
- Local AES-GCM per-record storage with a macOS Keychain master key.
- No network, analytics or remote crash reporting.
- Drawer, pinboards, tags, smart filters, export and password-protected backup.
- English and German localization.
- CI runs tests, universal packaging, E2E and the synthetic 10,000-item benchmark.

## Known limitations

- Auto-paste falls back to copy-only unless Accessibility was already granted.
- Ad-hoc source builds are not notarized and may be blocked by Gatekeeper.
- Password-manager filtering is heuristic and cannot recognize every secret.
- Exports and unencrypted backups contain readable clipboard data.

See [../CHANGELOG.md](../CHANGELOG.md) for release history and
[RELEASE_DECISION.md](RELEASE_DECISION.md) for the owner release decision
pack. Never commit user clipboard data, credentials or signing material.
