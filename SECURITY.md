# Security policy

## Supported versions

Cippenheimer is currently distributed for private testing. Security fixes target
the latest version on `main`; older tagged versions may not receive fixes.

| Version | Security support |
| --- | --- |
| Latest `main` | Yes |
| Older releases/tags | Best effort |

## Reporting a vulnerability

**Do not report suspected vulnerabilities in a public issue or pull request.**

Use GitHub's private vulnerability reporting for this repository when it is
available:

https://github.com/J-Glas/Cippenheimer/security/advisories/new

If that option is unavailable, contact the repository owner privately through
the contact route on their GitHub profile. Do not post credentials, clipboard
contents, private history files or exploit details in a public discussion.

Include, where possible:

- Cippenheimer version and commit;
- macOS version and Mac architecture;
- a concise description and reproduction steps using synthetic data;
- expected versus actual behavior;
- any relevant sanitized logs.

The owner should acknowledge a report, assess impact, coordinate a fix and
credit the reporter if desired. Do not test against other people's data or
systems.

## Security and privacy model

Cippenheimer stores history locally with AES-256-GCM and a 256-bit master key in
the macOS Keychain. The app has no network, analytics or remote crash-reporting
code. Clipboard capture is polling-based and uses Carbon for the global shortcut;
it does not request Input Monitoring or Accessibility merely to read history.

These controls are not a guarantee that every clipboard item is safe to retain.
Users can exclude applications, pause capture, clear history and filter common
password-manager sources. Exports may be readable, and backups can optionally be
unencrypted; see [PRIVACY.md](PRIVACY.md).

## Scope

Helpful reports include issues involving storage encryption, Keychain access,
backup/export handling, sensitive-content filtering, clipboard capture, local
file permissions, supply-chain risks in the build/release workflow, or privacy
claims that do not match behavior.
