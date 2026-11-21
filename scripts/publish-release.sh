#!/usr/bin/env bash
# Create or refresh the private GitHub release for a built version.
#
# Run scripts/package-dmg.sh first: this script only publishes artifacts that
# already passed signature, E2E and benchmark verification. It refuses to run
# against a public repository. Without an argument it uses the bundle version;
# pass an older version to backfill its release.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

repo="${GITHUB_REPOSITORY:-J-Glas/Cippenheimer}"
current="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
version="${1:-$current}"
tag="v$version"

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "error: invalid version '$version'" >&2
    exit 1
fi

# Hard rule: nothing is ever published from a public repository.
visibility="$(gh repo view "$repo" --json visibility --jq .visibility)"
if [[ "$visibility" != "PRIVATE" ]]; then
    echo "error: repository $repo is $visibility; releases stay private" >&2
    exit 1
fi

git rev-parse -q --verify "refs/tags/$tag" >/dev/null || {
    echo "error: local tag $tag is missing" >&2
    exit 1
}
git ls-remote --exit-code --tags origin "refs/tags/$tag" >/dev/null || {
    echo "error: tag $tag is not on origin" >&2
    exit 1
}

dmg="dist/Cippenheimer-$version-universal.dmg"
checksum="$dmg.sha256"
if [[ ! -f "$dmg" || ! -f "$checksum" ]]; then
    echo "error: $dmg missing; run scripts/package-dmg.sh first" >&2
    exit 1
fi
(cd dist && shasum -a 256 -c "$(basename "$checksum")")

# Describe the actual signing state of the artifact instead of assuming one.
if xcrun stapler validate dist/Cippenheimer.app >/dev/null 2>&1; then
    signing="Developer ID signed and notarized; Gatekeeper accepts the app directly."
else
    signing="Ad-hoc signed (not notarized). On first launch right-click the app and choose Open, or run: \`xattr -dr com.apple.quarantine /Applications/Cippenheimer.app\`"
fi

# Release notes: the matching changelog section plus install guidance.
notes="$(mktemp)"
trap 'rm -f "$notes"' EXIT
awk -v ver="$version" '
    index($0, "## " ver " ") == 1 { found = 1; next }
    found && /^## / { exit }
    found { print }
' CHANGELOG.md > "$notes"
cat >> "$notes" <<EOF

---

### Install

1. Download \`Cippenheimer-$version-universal.dmg\` and its \`.sha256\` file below.
2. Verify the download: \`shasum -a 256 -c Cippenheimer-$version-universal.dmg.sha256\`
3. Open the DMG and drag **Cippenheimer** into **Applications**.

**Signing status:** $signing
EOF

# Only the current bundle version becomes the "Latest" release.
latest=()
if [[ "$version" == "$current" ]]; then
    latest=(--latest)
fi

if gh release view "$tag" -R "$repo" >/dev/null 2>&1; then
    gh release upload "$tag" "$dmg" "$checksum" --clobber -R "$repo"
    gh release edit "$tag" -R "$repo" \
        --title "Cippenheimer $version" --notes-file "$notes" --draft=false \
        ${latest[@]+"${latest[@]}"}
else
    gh release create "$tag" -R "$repo" --verify-tag \
        --title "Cippenheimer $version" --notes-file "$notes" \
        ${latest[@]+"${latest[@]}"} "$dmg" "$checksum"
fi
echo "==> Release $tag is up to date in $repo (private)"