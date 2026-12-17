#!/bin/bash
# Installs WordHippo Lookup into ~/Applications, signs it ad-hoc, registers the Services entry, launches it.
#
#   ./install.sh                       build + install + launch
#   ./install.sh --login-item          also open it at login
#   ./install.sh --identity "My Cert"  sign with a local code-signing certificate instead of ad-hoc
#                                      (keeps the Accessibility permission across re-installs)
#   ./install.sh --no-open             don't launch afterwards
#
# Never writes to ~/Desktop. Everything lives in ~/Applications and ~/Library/{Preferences,Caches}.
set -euo pipefail
# Prefer the Command Line Tools if the full Xcode license hasn't been agreed to.
if [ -d /Library/Developer/CommandLineTools ]; then
  if ! swiftc --version >/dev/null 2>&1; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
  fi
fi
HERE="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="WordHippo Lookup"
BUNDLE_ID="com.jeffchilders.wordhippolookup"
DEST_DIR="$HOME/Applications"
DEST="$DEST_DIR/$APP_NAME.app"
IDENTITY="-"
LOGIN_ITEM=0
OPEN_AFTER=1

while [ $# -gt 0 ]; do
  case "$1" in
    --login-item) LOGIN_ITEM=1 ;;
    --no-open) OPEN_AFTER=0 ;;
    --identity) shift; IDENTITY="${1:?--identity needs a certificate name}" ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

[ "$(uname)" = "Darwin" ] || { echo "This installer is for macOS." >&2; exit 1; }
command -v swiftc >/dev/null || { echo "Need the Command Line Tools:  xcode-select --install   (then re-run)" >&2; exit 1; }

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/wordhippo-build.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

echo "▸ building…"
BUILT="$("$HERE/build.sh" "$STAGE")"

echo "▸ stopping any running copy…"
pkill -x WordHippoLookup 2>/dev/null || true
sleep 0.5

echo "▸ installing to $DEST"
mkdir -p "$DEST_DIR"
rm -rf "$DEST"
ditto "$BUILT" "$DEST"
xattr -cr "$DEST" 2>/dev/null || true

echo "▸ code-signing (identity: ${IDENTITY/#-/ad-hoc})"
codesign --force --deep --sign "$IDENTITY" --identifier "$BUNDLE_ID" "$DEST"
codesign --verify --deep --strict "$DEST" && echo "  signature OK"

echo "▸ registering with Launch Services and the Services menu"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" || true
# Enable the item in the Services / context menus without wiping other apps' flags.
# Key format: "<bundle id> - <NSMenuItem> - <NSMessage>"
SERVICE_KEY="${BUNDLE_ID} - WordHippo - lookupWord"
defaults write pbs NSServicesStatus -dict-add "$SERVICE_KEY" '{ enabled_context_menu = 1; enabled_services_menu = 1; presentation_modes = { ContextMenu = 1; ServicesMenu = 1; TouchBar = 1; }; }' || true
/System/Library/CoreServices/pbs -update || true

if [ "$LOGIN_ITEM" = 1 ]; then
  echo "▸ adding login item"
  osascript <<OSA || echo "  (could not add login item automatically — use the menu-bar item ▸ Open at Login)"
tell application "System Events"
  if not (exists login item "$APP_NAME") then
    make login item at end with properties {path:"$DEST", hidden:true, name:"$APP_NAME"}
  end if
end tell
OSA
fi

if [ "$OPEN_AFTER" = 1 ]; then
  echo "▸ launching"
  open "$DEST"
fi

cat <<'MSG'

Done.  WordHippo Lookup is now in your menu bar (book icon).

 1. Select a word in Bear (or any Cocoa editor) ▸ right-click ▸ Services ▸ WordHippo
    (or press ⌃⌥H anywhere).
 2. First run: allow it in System Settings ▸ Privacy & Security ▸ Accessibility
    (needed only for the paste-over-selection step).
 3. If "WordHippo" is missing from the Services submenu:
      System Settings ▸ Keyboard ▸ Keyboard Shortcuts ▸ Services ▸ Text ▸ tick "WordHippo",
    then (once) log out and back in so every app refreshes its Services list.
MSG
