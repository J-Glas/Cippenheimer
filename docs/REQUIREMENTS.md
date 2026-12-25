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

Historical platform-specific results are recorded in
[../CHANGELOG.md](../CHANGELOG.md). Do not treat historical measurements as a
fresh verification result.
