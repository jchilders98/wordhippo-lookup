#!/bin/bash
# Builds "WordHippo Lookup.app" from source with plain swiftc (no Xcode project needed).
# Usage: ./build.sh [output-dir]      (default: ./staging)   -> prints the .app path
set -euo pipefail
# Prefer the Command Line Tools if the full Xcode license hasn't been agreed to.
if [ -d /Library/Developer/CommandLineTools ]; then
  if ! swiftc --version >/dev/null 2>&1; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
  fi
fi
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$HERE/staging}"
APP_NAME="WordHippo Lookup"
APP="$OUT/$APP_NAME.app"
ARCH="$(uname -m)"
MIN_OS="12.0"

command -v swiftc >/dev/null || { echo "swiftc not found. Install the Command Line Tools:  xcode-select --install" >&2; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "▸ compiling ($ARCH, macOS $MIN_OS+)…" >&2
swiftc -O -swift-version 5 \
  -module-name WordHippoLookup \
  -target "${ARCH}-apple-macos${MIN_OS}" \
  -framework Cocoa -framework WebKit -framework Carbon -framework ServiceManagement -framework ApplicationServices -framework NaturalLanguage \
  "$HERE"/Sources/Core/*.swift "$HERE"/Sources/App/*.swift \
  -o "$APP/Contents/MacOS/WordHippoLookup"

VERSION="1.3.2"
BUILD="$(date +%Y%m%d%H%M%S)"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" "$HERE/Resources/Info.plist.in" > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
plutil -lint "$APP/Contents/Info.plist" >&2

echo "$APP"
