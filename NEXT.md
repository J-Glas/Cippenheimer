# NEXT — Cippenheimer

Current version: **1.4.2** (security remediation + independent-review fixes). The pre-publication
security audit is complete; all implementable findings are fixed and shipped.
The repository is **PRIVATE** and must stay private until the owner explicitly
authorizes publication (exact repo + the word "public").

## Done (recent)

- Full local pre-publication security audit (see `security-audit/`).
- All MEDIUM + most LOW findings fixed and regression-tested (125 tests).
- Security fixes merged to `main`, shipped as **1.4.1**; independent-review fixes
  shipped as **1.4.2** (private releases).

## Cancelled by owner (2026-11-21) — do NOT pursue

- **Notarization** (Developer ID + notary secrets): dropped. Releases stay ad-hoc
  signed for the owner's own Macs; no public binary distribution.
- **Keychain device-binding decision**: dropped. Keep `AfterFirstUnlock` as-is.
- **Legal / provenance review** (AppIcon, MIT, historical URL code): dropped.

## Release-asset policy (recommended, adopted)

**Binaries stay private even if the source ever becomes public.** Because
notarization is cancelled, public DMGs would be ad-hoc signed (Gatekeeper warnings)
and old artifacts may contain stale code. Therefore:

1. Before any public visibility flip, **remove/unpublish all GitHub release assets**
   (delete the releases or strip their assets). Source may be public; builds may not.
2. Keep the private release pipeline (`publish-release.sh`, `private-release.yml`)
   as the only distribution channel; both already refuse to run on a public repo.
3. Legacy `v1.0.0`–`v1.0.6` ad-hoc releases **deleted** (2026-11-21); tags kept as
   git history. Remaining releases: v1.1.0–v1.4.1.
4. This policy is recorded in `security-audit/PUBLICATION-CHECKLIST.md` and must be
   applied before flipping visibility.

## Optional enhancements (LOW / INFO, not blocking)

- CIP-01: move within-limit TIFF/RTF decode off the main thread (concurrency change).
- CIP-04: authenticate tags/smart-filters; remove plaintext fallback after a safe
  migration design (avoid tag loss).
- CIP-06: Argon2id (needs a vendored impl; no external deps allowed) + password hint.
- CIP-08: monotonic generation counter for rollback detection.
- CIP-12: XPC decode helper for untrusted RTF/images.
- CIP-18: existence/regular-file checks + full-path preview.
- F11: generate `.icns` from the PNG at build time.
- F1/F2: optional doc/handle scrubbing if anonymity is desired.

## Before any publication

Follow `security-audit/PUBLICATION-CHECKLIST.md`. Re-run gitleaks + tests/E2E, apply
the release-asset policy (remove/unpublish all release assets), and obtain explicit
owner authorization (exact repo + "public"). For private use the project is
technically ready; public readiness is **REVIEW REQUIRED** until the asset cleanup
and authorization are done.