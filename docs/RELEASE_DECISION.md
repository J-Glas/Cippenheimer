# Owner release decision pack

**Audit date:** 2026-12-25

**Repository:** `J-Glas/Cippenheimer`

**Audited baseline:** `f490391` (`main`); locally integrated audit branch:
`release/final-cleanup` (PRs #4, #5 and #6)

**Current visibility:** PRIVATE

## Verdict: NO-GO

Do **not** flip this repository public yet. The source is close to ready, but a
visibility flip would expose 11 published binary releases, 22 assets, all 18 tags
and the complete commit/issue/PR history at once. Asset provenance and the
absence of secrets in history still require owner confirmation/verification.
The repository's private reporting channel is not confirmed as enabled.

This document is a decision aid only. **No visibility, tag, release, asset,
merge or publication action was executed by this audit.** Any asset/release
deletion or public flip requires Jens' explicit GO for this exact repository.

## What a visibility flip would expose

- The full default-branch source tree, including historical commits reachable
  from all tags, not just current `main`.
- Commit metadata (currently one noreply author identity), branches that are
  pushed, issues, issue comments, PRs and PR review history.
- All tags, including tags without releases. Tags are not hidden by deleting a
  GitHub Release.
- Every published release, its notes and downloadable assets.
- GitHub metadata such as stars/forks, Actions runs and workflow definitions.
  Actions log/artifact retention and any separately configured integrations need
  an owner review before publication.
- The DMGs themselves: executable code, bundle metadata, icon and signature/
  notarization state. Removing an asset later cannot recall downloaded copies.
- Existing release notes and historical documentation. This branch cleans the
  current tree; it does not rewrite history.

## Inventory: tags and releases

There are **18 tags**. Seven have no GitHub Release and would remain browsable
source snapshots after a flip: `v1.0.0` through `v1.0.6`.

- `v1.0.0` — `7cd054d`
- `v1.0.1` — `a2944ca`
- `v1.0.2` — `4d774fa`
- `v1.0.3` — `580362d`
- `v1.0.4` — `729aa50`
- `v1.0.5` — `810ef34`
- `v1.0.6` — `12ec5b5`
- `v1.1.0` through `v1.4.5` all have releases; the complete list is below.

| Release | Tag commit | Assets | Signing evidence |
| --- | --- | --- | --- |
| v1.1.0 | `a889ed2` | DMG + SHA-256 | Release assets present; no notarization evidence in repository records |
| v1.2.0 | `b3dee0c` | DMG + SHA-256 | Same |
| v1.3.0 | `d875071` | DMG + SHA-256 | Same |
| v1.3.1 | `3799d68` | DMG + SHA-256 | Same |
| v1.3.2 | `89c9837` | DMG + SHA-256 | Same |
| v1.4.0 | `b25a17d` | DMG + SHA-256 | Same |
| v1.4.1 | `571d6e5` | DMG + SHA-256 | Same |
| v1.4.2 | `6889533` | DMG + SHA-256 | Same |
| v1.4.3 | `3a96da2` | DMG + SHA-256 | Same |
| v1.4.4 | `b9aba9a` | DMG + SHA-256 | Same |
| v1.4.5 (Latest) | `246ab77` | DMG + SHA-256 | Release notes explicitly say ad-hoc signed, not notarized |

The current bundle version is 1.4.5 at `f490391`; the v1.4.5 tag points to the
preceding commit that introduced the 0700 records-directory change, while the
docs-only follow-up commit is on `main`. No tag was moved by this audit.

## Inventory: assets and size

All 11 releases contain one `Cippenheimer-<version>-universal.dmg` and one
adjacent `.dmg.sha256`. The combined asset size returned by the GitHub API is
**30,465,880 bytes** (about **29.1 MiB**). Reported download counts were zero for
every asset at audit time.

The repository API reported a working-tree size of **2,498 KiB**. The local
checkout reported a 1.47 MiB pack and 1.6 MiB `.git` directory. Current largest
tracked files are:

| File | Bytes |
| --- | ---: |
| `Resources/AppIcon.icns` | 1,015,176 |
| `Resources/AppIcon-1024.png` | 608,197 |
| `Sources/Cippenheimer/Resources/Localizable.xcstrings` | 137,950 |
| `Sources/Cippenheimer/UI/SearchTagsAndSmartFilters.swift` | 85,676 |
| `docs/drawer-preview.png` | 68,515 |

The largest historical blobs are the same icon assets followed by previous
versions of the localization catalog and UI source. No large data dump, DMG,
signing file or credential file is tracked on `main`. This is not a substitute
for a full-history secret scan.

## Hygiene findings

- **License:** `LICENSE` is the standard MIT license. `Resources/Info.plist`
  still says “All rights reserved.”, which conflicts with the MIT grant and
  should be corrected in a separate owner/legal-approved change.
- **Asset provenance:** the icon has no source/license record; see
  [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md). The README screenshot is
  synthetic and contains sample text only. Provenance confirmation remains an
  owner/legal task; this audit did not invent attribution.
- **Ignore rules:** build output, DMGs, ZIPs, local data, backups, exports,
  signing/notarization files and OS cruft are now ignored. `.gitattributes`
  normalizes text and marks binary formats.
- **Internal material:** agent branch-ownership tables, personal local paths,
  raw session prompts and obsolete private-release instructions were removed or
  condensed. `NEXT.md` was removed after reference checks. The handoff script
  remains because this issue is docs/metadata/templates-only; its presence is a
  residual cleanup candidate, not an app dependency.
- **Stale claims:** old docs referenced an untracked `security-audit/` directory
  and claimed provenance/legal review had been completed. Those claims are no
  longer presented as maintained documentation. No audit reports were found in
  the tree or current history inventory.
- **Commit identities:** final cleanup found eight PR #6 commits whose author and
  committer fields use a private non-noreply identity domain (value intentionally
  not repeated here). The local integration squashes that content into a
  noreply-identity commit, but the remote PR commits remain unchanged and would still
  be exposed by a public visibility flip, including through GitHub pull refs. Branch
  deletion alone is not a reliable purge; use an owner-approved GitHub cleanup that
  removes the relevant pull refs or publish from a fresh public source repository.
  No remote history was rewritten by this cleanup.
- **Changelog:** an `Unreleased` documentation/hygiene entry was added; app
  version and release history were not rewritten.

## Security/privacy flags for the security agent

1. The Keychain master key uses `kSecAttrAccessibleAfterFirstUnlock`, has no
   user-presence access control and is non-synchronizable. Device binding was
   previously owner-cancelled; re-evaluate only if the owner changes scope.
2. Password-manager/sensitive-content detection is a marker/type-name heuristic,
   not comprehensive secret detection. The README and privacy policy now say so.
3. Export formats are readable by design; unencrypted backups are explicitly
   allowed after a warning. Public documentation must not imply these are
   ciphertext merely because normal history is encrypted.
4. Resolved during local integration: the `HistoryBackupCodec` comment now
   describes 600,000 rounds for new backups and compatibility with legacy
   210,000-round files. No backup format or behavior changed.
5. GitHub private vulnerability reporting was not confirmed as enabled. The
   security policy provides a private advisory URL with a fallback, but the
   owner should enable/verify the reporting channel before public release.
6. A basic tracked-tree pattern scan found no credential-like values. Run a
   dedicated full-history scanner (for example gitleaks) and review Actions
   logs/artifacts before any public flip.

## Owner options

### Option A — Keep this repository private

**Effect:** No exposure; current private binary releases remain available to
existing collaborators. Source stays private too.

**Consequences:** No OSS release, no public issue tracker/community contribution,
and private release scripts continue to work. This is the safest immediate
option and requires no deletion.

### Option B — Publish source from this repository, strip binaries first

**Effect:** Make this repository public only after explicitly approved removal
of all DMG/SHA-256 assets (or releases). Tags and source history remain public.

**Consequences:** Deleting Release assets is irreversible from the owner's view
and cannot recall prior downloads. Release pages/notes may remain unless the
releases themselves are deleted. The private release workflow and
`publish-release.sh` deliberately refuse public repositories, so future private
binary publishing from this repo stops. Tags without releases still expose old
source snapshots. Public DMGs would need a new signing/notarization decision;
the current assets are ad-hoc signed and not notarized.

### Option C — Fresh public source repository

**Effect:** Export a reviewed source snapshot into a new public repository while
leaving this repository and its releases private.

**Consequences:** Best separation between private binaries and public source,
without deleting existing assets. Requires owner-approved creation and manual
history/tag/issue decisions. A snapshot loses upstream history unless imported;
importing history re-exposes it. The public copy needs its own reporting,
Actions and release policy.

## Recommended sequence (not executed)

1. Owner confirms Option B or C; this audit recommends **Option C** if keeping
   the existing private releases unchanged is important.
2. Confirm icon provenance and resolve the MIT/copyright inconsistency.
3. Enable private vulnerability reporting and assign a security review owner.
4. Run a full-history secret scan and inspect pushed branches, issues, PRs,
   Actions artifacts/log retention and integrations.
5. For Option B only: obtain explicit GO to remove all 22 release assets or all
   11 releases; preserve any required private copies first. Do not delete tags
   unless separately approved.
6. Re-run `swift test`, `SKIP_E2E=1 ./build.sh`, E2E/package checks and link
   validation on macOS. This Linux cleanup did not execute macOS builds; GitHub
   macOS jobs also did not start because of account billing/spending limits.
7. Owner gives explicit GO for the exact public repository and visibility flip.
8. Verify the public view anonymously, including old tags, issues and downloads.

## Audit limitations

- Executed on CachyOS/Linux: no Swift/macOS build, E2E, Gatekeeper or
  notarization validation was performed.
- Release DMGs were inventoried through GitHub metadata, not downloaded,
  executed, signature-verified or scanned.
- No existing remote file, tag, release or asset was deleted or moved. No
  repository setting was changed. The repository remained private throughout
  the audit.
