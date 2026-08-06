#!/bin/bash
# Build Mosaic and assemble a signed .app bundle.
#
# Xcode is not installed on this machine, so SwiftPM builds the binary and this
# script hand-assembles the bundle around it. Two things make PhotoKit work:
#   1. A real Info.plist with NSPhotoLibraryUsageDescription (no plist, no prompt).
#   2. A STABLE code signature. TCC keys its grant to the code signing identity;
#      ad-hoc signing changes the cdhash on every build, so the Photos permission
#      would be forgotten and re-prompted every single rebuild.
#
# Usage: Scripts/bundle.sh [debug|release]

set -euo pipefail

CONFIG="${1:-debug}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Mosaic"
IDENTITY_NAME="Mosaic Dev"

cd "$ROOT"

echo "==> Building ($CONFIG)"
swift build -c "$CONFIG"

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
APP="$ROOT/build/$APP_NAME.app"

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"

# SwiftPM emits resource bundles next to the binary; carry them across if present.
for bundle in "$BIN_DIR"/*.bundle; do
    [ -e "$bundle" ] && cp -R "$bundle" "$APP/Contents/Resources/"
done

# --- Signing ---------------------------------------------------------------
# Prefer the stable self-signed identity so the TCC grant survives rebuilds.
if security find-identity -v -p codesigning 2>/dev/null | grep -q "$IDENTITY_NAME"; then
    echo "==> Signing with stable identity: $IDENTITY_NAME"
    codesign --force --sign "$IDENTITY_NAME" --timestamp=none "$APP"
    SIGNED_STABLY=1
else
    echo "==> WARNING: no '$IDENTITY_NAME' identity found; falling back to ad-hoc."
    echo "    The Photos permission will be re-requested on EVERY rebuild."
    echo "    Run Scripts/make-signing-identity.sh once to fix this."
    codesign --force --sign - "$APP"
    SIGNED_STABLY=0
fi

echo "==> Verifying signature"
codesign --verify --verbose=2 "$APP" 2>&1 | sed 's/^/    /'
echo "    designated requirement:"
codesign -d -r- "$APP" 2>&1 | grep -E '^designated' | sed 's/^/    /' || true

echo
echo "Built: $APP"
[ "$SIGNED_STABLY" -eq 1 ] && echo "Signed stably — TCC grant will persist." || true
