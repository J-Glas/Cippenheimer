# NEXT — Cippenheimer

Current version: **1.4.1** (security remediation release). The pre-publication
security audit is complete; all implementable findings are fixed and shipped.
The repository is **PRIVATE** and must stay private until the owner explicitly
authorizes publication (exact repo + the word "public").

## Done (recent)

- Full local pre-publication security audit (see `security-audit/`).
- All MEDIUM + most LOW findings fixed and regression-tested (125 tests).
- Security fixes merged to `main` and shipped as **1.4.1** (private release).

## Blockers — require the owner (cannot be completed autonomously)

1. **Notarization.** Needs an Apple Developer ID Application certificate (.p12) and
   an App Store Connect notary API key, configured as the six `private-release`
   secrets (`SIGN_IDENTITY`, `CERTIFICATE_P12_BASE64`, `CERTIFICATE_PASSWORD`,
   `NOTARY_KEY_BASE64`, `NOTARY_KEY_ID`, `NOTARY_ISSUER`). Until then, releases are
   ad-hoc signed (Gatekeeper warnings on other Macs).
2. **Keychain device-binding decision (CIP-10).** Decide whether *new* installs use
   `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. Do NOT change existing items
   (would orphan current history). Product/security trade-off for the owner.
3. **Legal / provenance review.** Confirm `AppIcon` artwork ownership/license;
   review MIT + bundled assets; note the historical URL-fetching code if publishing
   history. Requires human legal judgment.
4. **Release-asset policy (F7).** Decide what happens to existing private release
   DMGs and the private-only release gate if the repo ever goes public.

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

Follow `security-audit/PUBLICATION-CHECKLIST.md`. Re-run gitleaks + tests/E2E,
resolve the blockers above, and obtain explicit owner authorization. Publication
readiness is currently **REVIEW REQUIRED**.