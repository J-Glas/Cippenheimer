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
swift build -c release --product "$APP_NAME"
BIN_PATH="$(swift build -c release --show-bin-path)/$APP_NAME"

if [[ ! -x "$BIN_PATH" ]]; then
    echo "error: built binary not found at $BIN_PATH" >&2
    exit 1
fi

echo "==> Packaging $BUNDLE_DIR"
rm -rf "$BUNDLE_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

# Localized resources are shipped directly in Contents/Resources so that
# Bundle.main picks up de.lproj/en.lproj without an extra SwiftPM bundle.
if [[ -d "$ROOT/Sources/Cippenheimer/Resources" ]]; then
    find "$ROOT/Sources/Cippenheimer/Resources" -maxdepth 1 -type d -name '*.lproj' -print0 \
        | while IFS= read -r -d '' localized_dir; do
            cp -R "$localized_dir" "$RESOURCES_DIR/"
        done
fi

if [[ -f "$ROOT/Resources/AppIcon.icns" ]]; then
    cp "$ROOT/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

if [[ -f "$ROOT/Resources/PrivacyInfo.xcprivacy" ]]; then
    cp "$ROOT/Resources/PrivacyInfo.xcprivacy" "$RESOURCES_DIR/PrivacyInfo.xcprivacy"
fi

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Cippenheimer</string>
    <key>CFBundleIdentifier</key>
    <string>io.github.cippenheimer.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Cippenheimer</string>
    <key>CFBundleDisplayName</key>
    <string>Cippenheimer</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.2</string>
    <key>CFBundleVersion</key>
    <string>3</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>de</string>
    </array>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
</dict>
</plist>
PLIST

echo "==> Signing with identity '$SIGN_IDENTITY'"
codesign --force --deep --sign "$SIGN_IDENTITY" "$BUNDLE_DIR"

if [[ "${SKIP_E2E:-0}" == "1" ]]; then
    echo "==> SKIP_E2E=1, skipping end-to-end test"
    exit 0
fi

echo "==> Running end-to-end test suite (20s watchdog)"
set +e
"$MACOS_DIR/$APP_NAME" --e2e-test &
APP_PID=$!

(
    sleep 20
    if kill -0 "$APP_PID" 2>/dev/null; then
        echo "error: E2E test timed out after 20 seconds" >&2
        kill -9 "$APP_PID" 2>/dev/null
    fi
) &
WATCHDOG_PID=$!

wait "$APP_PID"
STATUS=$?

kill "$WATCHDOG_PID" 2>/dev/null || true
wait "$WATCHDOG_PID" 2>/dev/null || true

echo "==> E2E exit status: $STATUS"
exit "$STATUS"
