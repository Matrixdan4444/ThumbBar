#!/bin/zsh
# Builds a Universal Binary (Apple Silicon + Intel) release ThumbBar.app
# and packages it into a compressed drag-and-drop .dmg with SHA-256 checksum.
#
# Default signing is ad-hoc ("-") for open-source distribution.
# If you have a Developer ID certificate, pass:
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./scripts/release-dmg.sh
set -euo pipefail
cd "${0:A:h}/.."

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
SIGN_IDENTITY=${SIGN_IDENTITY:--}
SKIP_TESTS=${SKIP_TESTS:-0}

if [[ "$SKIP_TESTS" != "1" ]]; then
    echo "==> Running unit tests..."
    if swift test --help 2>/dev/null | grep -q -- "--build-system"; then
        swift test --disable-sandbox --build-system native
    else
        swift test --disable-sandbox
    fi
fi

echo "==> Building Universal Binary (arm64 + x86_64)..."
swift build -c release --arch arm64 --arch x86_64 --disable-sandbox
BIN_DIR=$(swift build -c release --arch arm64 --arch x86_64 --disable-sandbox --show-bin-path)
BIN_PATH="$BIN_DIR/ThumbBar"

if [[ ! -f "$BIN_PATH" ]]; then
    # Fallback for SwiftPM apple/universal layout
    BIN_PATH=".build/apple/Products/Release/ThumbBar"
fi

echo "==> Verifying architectures..."
lipo -info "$BIN_PATH"

STAGING="build/dmg-staging"
APP="$STAGING/ThumbBar.app"
DMG_OUT="build/ThumbBar-${VERSION}-universal.dmg"

rm -rf "$STAGING" "$DMG_OUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_PATH" "$APP/Contents/MacOS/ThumbBar"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

echo "==> Signing ThumbBar.app (identity: $SIGN_IDENTITY)..."
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --deep --sign - --identifier com.daniil.thumbbar "$APP"
else
    codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" --identifier com.daniil.thumbbar "$APP"
fi
codesign --verify --strict --verbose=2 "$APP"

ln -s /Applications "$STAGING/Applications"

echo "==> Creating $DMG_OUT..."
hdiutil create \
    -volname "ThumbBar ${VERSION}" \
    -srcfolder "$STAGING" \
    -ov \
    -format UDZO \
    "$DMG_OUT"

rm -rf "$STAGING"

echo "==> Done:"
ls -lh "$DMG_OUT"
shasum -a 256 "$DMG_OUT"
