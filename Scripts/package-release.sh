#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:?Usage: package-release.sh <release-version>}"
python3 "$ROOT/Scripts/release_version.py" "$VERSION" "${APP_BUILD:?Set APP_BUILD to the Sparkle build number.}"

APP_DIR="$ROOT/dist/release/miniTools.app"
ARCHIVE_NAME="miniTools-$VERSION.zip"
ARCHIVE_PATH="$ROOT/dist/$ARCHIVE_NAME"
CHECKSUM_PATH="$ARCHIVE_PATH.sha256"
SIGN_IDENTITY="${CODE_SIGN_IDENTITY:?Set CODE_SIGN_IDENTITY to a Developer ID Application identity.}"

if [[ "$SIGN_IDENTITY" != "Developer ID Application:"* ]]; then
    echo "Release packages must use a Developer ID Application identity." >&2
    exit 1
fi

CODE_SIGN_IDENTITY="$SIGN_IDENTITY" \
APP_BUILD="$APP_BUILD" \
APP_OUTPUT_PATH="$APP_DIR" \
    "$ROOT/Scripts/build-release-app.sh" "$VERSION"

codesign --verify --deep --strict --verbose=2 "$APP_DIR"
codesign --verify --strict --verbose=2 \
    "$APP_DIR/Contents/MacOS/MiniToolsPowerHelper"
codesign --verify --strict --verbose=2 "$APP_DIR/Contents/Helpers/omcli"

rm -f "$ARCHIVE_PATH" "$CHECKSUM_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ARCHIVE_PATH"
(
    cd "$ROOT/dist"
    shasum -a 256 "$ARCHIVE_NAME" > "$ARCHIVE_NAME.sha256"
)

SHA256="$(awk '{ print $1 }' "$CHECKSUM_PATH")"

echo "Release archive: $ARCHIVE_PATH"
echo "App version: $VERSION"
echo "SHA-256: $SHA256"
