#!/bin/zsh
# Build Mac 守护精灵.app into dist/ with swiftc (Command Line Tools only).
set -euo pipefail
cd "$(dirname "$0")"

ROOT="$PWD"
APP="$ROOT/dist/Mac 守护精灵.app"
BIN="$APP/Contents/MacOS/MacGuardian"

mkdir -p "$ROOT/dist" "$APP/Contents/MacOS" "$APP/Contents/Resources" "$ROOT/.build/obj"

SOURCES=()
for f in "$ROOT"/Sources/*.swift "$ROOT"/Sources/*/*.swift; do
  SOURCES+=("$f")
done

# Universal binary (Apple Silicon + Intel), minimum macOS 14.
SLICES=()
for arch in arm64 x86_64; do
  out="$ROOT/.build/obj/MacGuardian-$arch"
  /usr/bin/swiftc -target "${arch}-apple-macos14.0" -O -swift-version 5 \
    -framework AppKit -framework SwiftUI -framework Combine \
    -framework CoreAudio -framework CoreGraphics -framework ServiceManagement \
    -o "$out" "${SOURCES[@]}"
  SLICES+=("$out")
done
/usr/bin/lipo -create "${SLICES[@]}" -output "$BIN"

cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
if [[ -f "$ROOT/Resources/AppIcon.icns" ]]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

/usr/bin/codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "built: $APP"
