#!/bin/bash
# Builds a Universal "WordHippo Lookup.app" (Apple Silicon arm64 + Intel x86_64, macOS 12+).
# Usage: ./build-universal.sh [output-dir]      (default: ./staging-universal)   -> prints the .app path
set -euo pipefail
if [ -d /Library/Developer/CommandLineTools ]; then
  if ! swiftc --version >/dev/null 2>&1; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
  fi
fi
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$HERE/staging-universal}"
APP="$OUT/WordHippo Lookup.app"
MIN_OS="12.0"
command -v swiftc >/dev/null || { echo "swiftc not found. Install the Command Line Tools:  xcode-select --install" >&2; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$OUT"
FW="-framework Cocoa -framework WebKit -framework Carbon -framework ServiceManagement -framework ApplicationServices -framework NaturalLanguage -lsqlite3"
for ARCH in arm64 x86_64; do
  echo "▸ compiling ($ARCH, macOS $MIN_OS+)…" >&2
  # shellcheck disable=SC2086
  swiftc -O -swift-version 5 -module-name WordHippoLookup \
    -target "${ARCH}-apple-macos${MIN_OS}" $FW \
    "$HERE"/Sources/Core/*.swift "$HERE"/Sources/App/*.swift \
    -o "$OUT/WordHippoLookup-$ARCH"
done
lipo -create "$OUT/WordHippoLookup-arm64" "$OUT/WordHippoLookup-x86_64" -output "$APP/Contents/MacOS/WordHippoLookup"
lipo -archs "$APP/Contents/MacOS/WordHippoLookup" >&2

# Offline Quotes / Lore library. Not stored in git (≈25 MB). Built on demand.
if [ ! -f "$HERE/Resources/reference.sqlite" ]; then
  echo "▸ building Resources/reference.sqlite (first run downloads public-domain texts)…" >&2
  python3 "$HERE/tools/build_reference.py" --out "$HERE/Resources/reference.sqlite"
fi
cp "$HERE/Resources/reference.sqlite" "$APP/Contents/Resources/reference.sqlite"

VERSION="1.4.0"
BUILD="$(date +%Y%m%d%H%M%S)"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" "$HERE/Resources/Info.plist.in" > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
plutil -lint "$APP/Contents/Info.plist" >&2
codesign --force --deep --sign - --identifier com.jeffchilders.wordhippolookup "$APP" >&2
echo "$APP"
