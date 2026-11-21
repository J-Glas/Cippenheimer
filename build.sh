#!/usr/bin/env bash
# Builds, packages, signs and optionally end-to-end tests Cippenheimer.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

APP_NAME="Cippenheimer"
BUNDLE_DIR="$ROOT/dist/$APP_NAME.app"
CONTENTS_DIR="$BUNDLE_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

# Ad-hoc signing works without a developer certificate. Set SIGN_IDENTITY to a
# Developer ID to produce a distributable, notarizable build.
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

echo "==> Building Swift package (release)"
binaries=()
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
    for arch in arm64 x86_64; do
        args=(-c release --arch "$arch" --scratch-path "$ROOT/.build/universal/$arch")
        swift build "${args[@]}" --product "$APP_NAME"
        binary_dir="$(swift build "${args[@]}" --show-bin-path)"
        binaries+=("$binary_dir/$APP_NAME")
    done
else
    swift build -c release --product "$APP_NAME"
    binary_dir="$(swift build -c release --show-bin-path)"
    binaries+=("$binary_dir/$APP_NAME")
fi

echo "==> Packaging $BUNDLE_DIR"
rm -rf "$BUNDLE_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
if [[ "${#binaries[@]}" == "2" ]]; then
    lipo -create "${binaries[@]}" -output "$MACOS_DIR/$APP_NAME"
    # `-verify_arch` syntax differs between the Command Line Tools lipo (one arch
    # per call) and the Xcode lipo (all arches, then the file), so inspect the
    # architecture list instead; `-archs` behaves the same everywhere.
    built_archs="$(lipo -archs "$MACOS_DIR/$APP_NAME")"
    for arch in arm64 x86_64; do
        if [[ " $built_archs " != *" $arch "* ]]; then
            echo "error: $MACOS_DIR/$APP_NAME is missing $arch (found: $built_archs)" >&2
            exit 1
        fi
    done
else
    cp "${binaries[0]}" "$MACOS_DIR/$APP_NAME"
fi
chmod +x "$MACOS_DIR/$APP_NAME"

# Localized resources are shipped directly in Contents/Resources so that
# Bundle.main picks up de.lproj/en.lproj without an extra SwiftPM bundle.
if [[ -d "$ROOT/Sources/Cippenheimer/Resources" ]]; then
    find "$ROOT/Sources/Cippenheimer/Resources" -maxdepth 1 -type d -name '*.lproj' -print0 \
        | while IFS= read -r -d '' localized_dir; do
            cp -R "$localized_dir" "$RESOURCES_DIR/"
        done
fi

cp "$ROOT/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"

cp "$ROOT/Resources/PrivacyInfo.xcprivacy" "$RESOURCES_DIR/PrivacyInfo.xcprivacy"

cp "$ROOT/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
plutil -lint "$CONTENTS_DIR/Info.plist" "$RESOURCES_DIR/PrivacyInfo.xcprivacy"
echo "==> Signing with identity '$SIGN_IDENTITY'"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --deep --sign - "$BUNDLE_DIR"
else
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$BUNDLE_DIR"
fi
codesign --verify --deep --strict "$BUNDLE_DIR"

if [[ "${SKIP_E2E:-0}" == "1" ]]; then
    echo "==> SKIP_E2E=1, skipping end-to-end test"
    exit 0
fi

exec "$ROOT/scripts/test-app.sh" "$BUNDLE_DIR"
