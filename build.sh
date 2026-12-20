#!/bin/zsh
# Build Mac 守护精灵.app into dist/ with swiftc (Command Line Tools only).
set -euo pipefail
cd "$(dirname "$0")"

ROOT="$PWD"
APP="$ROOT/dist/Mac 守护精灵.app"
BIN="$APP/Contents/MacOS/MacGuardian"

mkdir -p "$ROOT/dist" "$APP/Contents/MacOS" "$APP/Contents/Resources"

SOURCES=()
for f in "$ROOT"/Sources/*.swift "$ROOT"/Sources/*/*.swift; do
  SOURCES+=("$f")
done

/usr/bin/swiftc -O -swift-version 5 \
  -framework AppKit -framework SwiftUI -framework Combine \
  -framework CoreAudio -framework CoreGraphics -framework ServiceManagement \
  -o "$BIN" "${SOURCES[@]}"

cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
if [[ -f "$ROOT/Resources/AppIcon.icns" ]]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

/usr/bin/codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "built: $APP"
