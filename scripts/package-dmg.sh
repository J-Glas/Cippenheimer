#!/usr/bin/env bash
# Build and verify a local drag-to-install image. Nothing is published by this script.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
APP="$ROOT/dist/Cippenheimer.app"
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "error: invalid bundle version '$version'" >&2
    exit 1
fi
if [[ "${GITHUB_REF_TYPE:-}" == tag && "${GITHUB_REF_NAME:-}" != "v$version" ]]; then
    echo "error: version tag must match v$version" >&2
    exit 1
fi
if [[ -n "${NOTARY_PROFILE:-}" && "${SIGN_IDENTITY:--}" == "-" ]]; then
    echo "error: notarization requires a Developer ID Application signing identity" >&2
    exit 1
fi

SKIP_E2E=1 UNIVERSAL=1 ./build.sh
work="$(mktemp -d "$ROOT/dist/.package.XXXXXXXX")"
stage="$work/volume"
mount="$work/mount"
mounted=0
cleanup() {
    if [[ "$mounted" == 1 ]]; then
        hdiutil detach "$mount" -quiet || return
    fi
    rm -rf "$work"
}
trap cleanup EXIT

name="Cippenheimer-$version-universal.dmg"
notarize() {
    local args=(--keychain-profile "$NOTARY_PROFILE")
    if [[ -n "${NOTARY_KEYCHAIN:-}" ]]; then
        args+=(--keychain "$NOTARY_KEYCHAIN")
    fi
    # Keep the submission output so a rejection can be explained with the Apple log.
    local log
    log="$(mktemp "$work/notary.XXXXXX.log")"
    if xcrun notarytool submit "$1" "${args[@]}" --wait 2>&1 | tee "$log"; then
        rm -f "$log"
        return 0
    fi
    local submission
    submission="$(sed -n 's/^[[:space:]]*id: \([0-9a-f-]*\).*/\1/p' "$log" | head -1)"
    if [[ -n "$submission" ]]; then
        echo "==> Notarization log for $submission" >&2
        xcrun notarytool log "$submission" "${args[@]}" >&2 || true
    fi
    rm -f "$log"
    return 1
}
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    ditto -c -k --keepParent "$APP" "$work/Cippenheimer.zip"
    notarize "$work/Cippenheimer.zip"
    xcrun stapler staple "$APP"
    xcrun stapler validate "$APP"
fi
mkdir "$stage" "$mount"
ditto "$APP" "$stage/Cippenheimer.app"
ln -s /Applications "$stage/Applications"
hdiutil create -volname Cippenheimer -srcfolder "$stage" -fs HFS+ -format UDZO "$work/$name"
if [[ "${SIGN_IDENTITY:--}" != "-" ]]; then
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$work/$name"
fi
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    notarize "$work/$name"
    xcrun stapler staple "$work/$name"
    xcrun stapler validate "$work/$name"
    spctl --assess --type open --context context:primary-signature "$work/$name"
fi

hdiutil verify "$work/$name"
hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$work/$name"
mounted=1
[[ "$(readlink "$mount/Applications")" == /Applications ]]
# Test the same Finder-style app copy that a user would install.
installed="$work/installed/Cippenheimer.app"
mkdir "$work/installed"
ditto "$mount/Cippenheimer.app" "$installed"
codesign --verify --deep --strict "$installed"
# See build.sh: `-verify_arch` argument order differs between lipo builds.
installed_archs="$(lipo -archs "$installed/Contents/MacOS/Cippenheimer")"
for arch in arm64 x86_64; do
    if [[ " $installed_archs " != *" $arch "* ]]; then
        echo "error: installed binary is missing $arch (found: $installed_archs)" >&2
        exit 1
    fi
done
for language in de en; do
    plutil -lint "$installed/Contents/Resources/$language.lproj/Localizable.strings"
done
[[ "$(plutil -extract CFBundleShortVersionString raw "$installed/Contents/Info.plist")" == "$version" ]]
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    spctl --assess --type execute "$installed"
fi
if [[ "${SKIP_E2E:-0}" != 1 ]]; then
    "$ROOT/scripts/test-app.sh" "$installed"
    "$installed/Contents/MacOS/Cippenheimer" --benchmark-drawer
fi
hdiutil detach "$mount" -quiet
mounted=0

(cd "$work" && shasum -a 256 "$name" > "$name.sha256")
mv -f "$work/$name" "$work/$name.sha256" "$ROOT/dist/"
echo "==> Verified dist/$name and dist/$name.sha256"
