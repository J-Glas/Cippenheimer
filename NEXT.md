# NEXT — Cippenheimer

Current version: **1.4.5** (audit remediation + review fixes + hardening + CI build fix
+ records-directory 0700). All audit findings verified fixed. The pre-publication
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

## Optional enhancements — final disposition

Done in 1.4.3:
- CIP-08: monotonic generation counter + encrypted high-water mark (rollback rejected).
- CIP-04: tags/smart-filters reject plaintext downgrade after migration (marker).
- CIP-07: import recomputes `byteSize`; fingerprint flags favicon presence.
- F5: pinned CI action SHAs verified against upstream tags.

Deliberately NOT done (engineering judgment — disproportionate risk for LOW/INFO
residuals; would add more attack surface / failure modes than they remove):
- CIP-12 XPC decode helper: a new XPC service + entitlements/signing is a large
  architecture change; capture/preview decode is already bounded and off-main for
  thumbnails. Residual = Apple parser CVEs (keep macOS current).
- CIP-06 Argon2id: no external deps allowed; vendoring a crypto implementation is
  high-risk. PBKDF2-HMAC-SHA256 at 600k is sound and parameterized.
- CIP-01 off-main capture decode: a concurrency refactor of the core capture path;
  payloads are already byte/pixel-capped, bounding the residual hang risk.
- F11 `.icns` build-time generation: removing the tracked icon does not shrink
  existing history and adds a build failure mode; marginal benefit.
- CIP-18 existence checks / full-path preview: existence checks would drop legit
  moved files; paths are already sanitized and never read for content.

## Before any publication

Follow `security-audit/PUBLICATION-CHECKLIST.md`. Re-run gitleaks + tests/E2E, apply
the release-asset policy (remove/unpublish all release assets), and obtain explicit
owner authorization (exact repo + "public"). For private use the project is
technically ready; public readiness is **REVIEW REQUIRED** until the asset cleanup
and authorization are done.