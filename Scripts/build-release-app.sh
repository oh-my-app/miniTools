#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:?Usage: build-release-app.sh <version>}"
EXECUTABLE_NAME="MiniTools"
HELPER_EXECUTABLE_NAME="MiniToolsPowerHelper"
APP_DIR="${APP_OUTPUT_PATH:-"$ROOT/dist/miniTools.app"}"
BUILD_DIR="$ROOT/.build/release-arm64"
DEBUG_SYMBOLS_DIR="${DEBUG_SYMBOLS_DIR:-"$ROOT/dist/symbols"}"
if [[ "${2:-}" == --compile-only ]]; then
    APP_BUILD="20$VERSION.${GITHUB_RUN_NUMBER:?Missing run number.}"
else
    SIGN_IDENTITY="${CODE_SIGN_IDENTITY:?Set CODE_SIGN_IDENTITY to a code-signing identity.}"
fi

python3 "$ROOT/Scripts/release_version.py" "$VERSION" "${APP_BUILD:?Set APP_BUILD to the Sparkle build number.}"

cd "$ROOT"
BUILD_ARGUMENTS=(
    -c release
    --triple arm64-apple-macosx26.0
    --scratch-path "$BUILD_DIR"
    -Xswiftc
    -g
)
if [[ "${MINITOOLS_USE_COMPILED_IMAGES:-}" == 1 ]]; then
    BIN_DIR="${MINITOOLS_COMPILED_BIN_DIR:?Missing precompiled release images.}"
    [[ "$BIN_DIR" == "$BUILD_DIR/"* ]] || exit 1
else
    swift build "${BUILD_ARGUMENTS[@]}" --force-resolved-versions
    BIN_DIR="$(swift build "${BUILD_ARGUMENTS[@]}" --show-bin-path)"
    if [[ "${2:-}" == --compile-only ]]; then
        [[ "$BIN_DIR" == "$BUILD_DIR/"* && "$BIN_DIR" != *$'\n'* ]] || exit 1
        printf 'MINITOOLS_COMPILED_BIN_DIR=%s\n' "$BIN_DIR" >> "${GITHUB_ENV:?Missing Actions environment file.}"
        exit 0
    fi
fi

EXECUTABLE_PATH="$BIN_DIR/$EXECUTABLE_NAME"
HELPER_EXECUTABLE_PATH="$BIN_DIR/$HELPER_EXECUTABLE_NAME"
SPARKLE_FRAMEWORK_PATH="$BIN_DIR/Sparkle.framework"

mkdir -p "$DEBUG_SYMBOLS_DIR"
for name in MiniTools MiniToolsPowerHelper omcli; do
    archs="$(lipo -archs "$BIN_DIR/$name")"
    if [[ "$archs" != arm64 ]]; then
        echo "$name is not arm64-only: $archs" >&2
        exit 1
    fi
    echo "$name architectures: $archs"
    rm -rf "$DEBUG_SYMBOLS_DIR/$name.dSYM"
    dsymutil "$BIN_DIR/$name" -o "$DEBUG_SYMBOLS_DIR/$name.dSYM"
done

APP_VERSION="$VERSION.0" \
APP_BUILD="$APP_BUILD" \
CODE_SIGN_IDENTITY="$SIGN_IDENTITY" \
MINITOOLS_POWER_HELPER_PATH="$HELPER_EXECUTABLE_PATH" \
MINITOOLS_OMCLI_PATH="$BIN_DIR/omcli" \
MINITOOLS_SPARKLE_FRAMEWORK_PATH="$SPARKLE_FRAMEWORK_PATH" \
    "$ROOT/Scripts/assemble-app.sh" "$EXECUTABLE_PATH" "$APP_DIR"

echo "Debug symbols: $DEBUG_SYMBOLS_DIR"
