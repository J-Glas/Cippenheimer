# Contributing to Cippenheimer

Thanks for helping improve Cippenheimer. This guide covers local development,
tests and the project constraints that keep the app predictable and private.

## Development setup

- Use a Mac running **macOS 14 or later**.
- Install Xcode 16 or later, or matching Swift 6.1 Command Line Tools.
- Use Apple frameworks only. Do not add external package dependencies.
- Keep source comments, log messages and test descriptions in **English**.
  User-facing strings may be localized; update both shipped `.strings` files
  when adding or changing a translatable string.

Clone the repository and run the fast checks from its root:

```sh
swift test
SKIP_E2E=1 ./build.sh
```

The build produces the host-architecture, ad-hoc-signed
`dist/Cippenheimer.app`. `SKIP_E2E=1` skips the end-to-end runner; without it,
`./build.sh` runs the non-interactive E2E suite. Run E2E in a dedicated graphical
macOS session: it exercises and restores the system pasteboard.

For the packaged universal build and benchmark:

```sh
./scripts/package-dmg.sh
dist/Cippenheimer.app/Contents/MacOS/Cippenheimer --benchmark-drawer
```

Packaging requires the Apple toolchain and produces local artifacts under
`dist/`. Never commit those artifacts, signing material or clipboard data.

## Project constraints

- Keep the global shortcut on Carbon `RegisterEventHotKey`; do not add Input
  Monitoring, event taps or global event monitors.
- Poll `NSPasteboard.general` for capture. Do not use Accessibility to read the
  clipboard.
- Auto-paste may use Accessibility only when permission has already been
  granted. Never trigger a permission prompt; fall back to copy-only.
- Keep the app an accessory (`LSUIElement = true`).
- Do not add network requests, analytics, favicon fetching or remote crash
  reporting.
- Preserve encryption, Keychain handling, sensitive-content filtering and the
  fail-closed storage behavior.
- Keep changes focused. Do not rewrite unrelated code or generated files.

## Pull requests

1. Open an issue for substantial changes or security-sensitive design work.
2. Create a topic branch from `main`.
3. Add or update tests for behavior changes and documentation for user-visible
   changes. Update `CHANGELOG.md` under `Unreleased` where appropriate.
4. Run `swift test` and `SKIP_E2E=1 ./build.sh`. Run E2E and packaging when the
   change affects app integration or distribution.
5. Describe the change, verification and any privacy/security implications in
   the PR. Do not include clipboard contents, credentials or personal paths.

For UI/event bugs, follow [the debugging playbook](docs/DEBUGGING.md). For
architecture context, see [AGENTS.md](AGENTS.md) and
[docs/DECISIONS.md](docs/DECISIONS.md).

## Security reports

Do not open a public issue for a suspected vulnerability. Follow
[SECURITY.md](SECURITY.md).

## License

By contributing, you agree that your contributions are licensed under the
[MIT License](LICENSE).
