#!/usr/bin/env bash
# Build ScreenDimmer.app with only the Command Line Tools (no Xcode needed).
#   ./build.sh            build, install to ~/Applications and (re)launch
#   ./build.sh --build    build only                        → build/ScreenDimmer.app
#   ./build.sh --zip      universal (arm64 + x86_64) build  → build/ScreenDimmer.zip
set -euo pipefail
cd "$(dirname "$0")"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc not found. Install the Command Line Tools first:  xcode-select --install" >&2
  exit 1
fi

NAME=ScreenDimmer
APP="build/$NAME.app"
BIN="$APP/Contents/MacOS/$NAME"
MODE="${1:-}"

if [[ "$MODE" == "--zip" ]]; then ARCHS=(arm64 x86_64); else ARCHS=("$(uname -m)"); fi

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

SLICES=()
for ARCH in "${ARCHS[@]}"; do
  echo "→ Compiling ${ARCH}…"
  swiftc -O -swift-version 5 \
    -target "${ARCH}-apple-macos13.0" \
    -framework AppKit -framework ServiceManagement \
    Sources/*.swift -o "build/$NAME-$ARCH"
  SLICES+=("build/$NAME-$ARCH")
done
lipo -create "${SLICES[@]}" -output "$BIN"
rm "${SLICES[@]}"

cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null 2>&1   # ad-hoc signature
echo "✓ Built $APP ($(lipo -archs "$BIN"))"

case "$MODE" in
  --build) exit 0 ;;
  --zip)
    ditto -c -k --keepParent "$APP" "build/$NAME.zip"
    echo "✓ Zipped build/$NAME.zip"
    exit 0 ;;
esac

DEST="$HOME/Applications/$NAME.app"
if pkill -x "$NAME" 2>/dev/null; then
  for _ in {1..50}; do pgrep -x "$NAME" >/dev/null || break; sleep 0.1; done
fi
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
open "$DEST"
echo "✓ Installed & launched $DEST (look for the moon icon in the menu bar)"
