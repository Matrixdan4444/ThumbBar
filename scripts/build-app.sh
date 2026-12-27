#!/bin/zsh
# Builds build/ThumbBar.app.
# Uses the local "ThumbBar Dev" certificate if present (preserves macOS Accessibility
# permission across rebuilds), otherwise falls back to ad-hoc ("-") signing.
set -euo pipefail
cd "${0:A:h}/.."

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    if security find-identity -v -p codesigning 2>/dev/null | grep -q '"ThumbBar Dev"'; then
        SIGN_IDENTITY="ThumbBar Dev"
    else
        SIGN_IDENTITY="-"
    fi
fi
CONFIG=${CONFIG:-release}
swift build -c "$CONFIG" --disable-sandbox
BIN_DIR=$(swift build -c "$CONFIG" --disable-sandbox --show-bin-path)

APP=build/ThumbBar.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/ThumbBar" "$APP/Contents/MacOS/ThumbBar"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

codesign --force --sign "$SIGN_IDENTITY" --identifier com.daniil.thumbbar "$APP"
codesign --verify --strict "$APP"
echo "Done: $APP (identity: $SIGN_IDENTITY)"
