#!/bin/bash
# Build a SwiftPM executable into a native app bundle, updated in place.
# Usage: GOATLING_BUILD_DIR=build-dev ./build.sh [--debug|--release] [--clean] [--run]
# Signing: explicit SIGN_ID, then Goatling Local Signing, then ad-hoc.
# Stable signing preserves folder access grants between builds.

set -euo pipefail

cd "$(dirname "$0")"

export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"

CONFIG="release"
RUN=0
CLEAN=0
for arg in "$@"; do
    case "$arg" in
        --debug) CONFIG="debug" ;;
        --release) CONFIG="release" ;;
        --run) RUN=1 ;;
        --clean) CLEAN=1 ;;
        *) echo "unknown option: $arg" >&2; exit 2 ;;
    esac
done

APP_NAME="Goatling"
BUNDLE_ID="com.goatling.app"
LOCAL_IDENTITY="Goatling Local Signing"
GOATLING_BUILD_DIR="${GOATLING_BUILD_DIR:-build}"
mkdir -p "$GOATLING_BUILD_DIR"
GOATLING_OUTPUT_ROOT="$(cd "$GOATLING_BUILD_DIR" && pwd -P)"
DEST="${GOATLING_OUTPUT_ROOT}/${APP_NAME}.app"

# Prefer an explicit SIGN_ID, then the local stable identity, then ad-hoc.
if [[ -z "${SIGN_ID:-}" ]]; then
    hash="$(security find-identity 2>/dev/null | grep -F "$LOCAL_IDENTITY" | head -1 | awk '{print $2}' || true)"
    if [[ -n "$hash" ]]; then
        SIGN_ID="$hash"
        SIGN_LABEL="$LOCAL_IDENTITY"
    else
        SIGN_ID="-"
        SIGN_LABEL="ad-hoc"
    fi
else
    SIGN_LABEL="$SIGN_ID"
fi

echo "==> Compiling (${CONFIG})"
swift build -c "$CONFIG" --disable-sandbox --config-path "$PWD/.build/swiftpm-config" --security-path "$PWD/.build/swiftpm-security"

BIN="$(swift build -c "$CONFIG" --show-bin-path --config-path "$PWD/.build/swiftpm-config" --security-path "$PWD/.build/swiftpm-security")/${APP_NAME}"
if [[ ! -x "$BIN" ]]; then
    echo "build produced no executable at ${BIN}" >&2
    exit 1
fi

echo "==> Assembling ${DEST}"
# Updated in place rather than deleted and recreated: TCC keys its grants partly on
# the bundle itself, and replacing the directory wholesale orphans them.
[[ "$CLEAN" == "1" ]] && rm -rf "$DEST"
mkdir -p "${DEST}/Contents/MacOS" "${DEST}/Contents/Resources"
rm -rf "${DEST}/Contents/_CodeSignature"
cp "$BIN" "${DEST}/Contents/MacOS/${APP_NAME}"
cp Resources/Info.plist "${DEST}/Contents/Info.plist"
printf 'APPL????' > "${DEST}/Contents/PkgInfo"

echo "==> Signing (identity: ${SIGN_LABEL})"
# A running copy holds its bundle open; replacing the signature under it fails.
if [[ "$GOATLING_OUTPUT_ROOT" == "$PWD/build" ]]; then
    pkill -x "$APP_NAME" 2>/dev/null || true
fi
codesign --force --sign "$SIGN_ID" \
    --identifier "$BUNDLE_ID" \
    --entitlements Resources/Goatling.entitlements \
    --timestamp=none \
    "$DEST" >/dev/null

codesign --verify --verbose=1 "$DEST" 2>&1 | sed 's/^/    /'

if [[ "$SIGN_ID" == "-" ]]; then
    echo
    echo "    Signed ad-hoc, so macOS may forget folder access grants on the next"
    echo "    rebuild. Run tools/make-signing-cert.sh once to stop that happening."
    echo
fi

echo "==> Built $(cd "$(dirname "$DEST")" && pwd)/$(basename "$DEST")"

if [[ "$RUN" == "1" ]]; then
    echo "==> Launching"
    open "$DEST"
fi
