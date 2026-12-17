#!/bin/bash
# Removes WordHippo Lookup, its cache and its preferences.
set -euo pipefail
pkill -x WordHippoLookup 2>/dev/null || true
osascript -e 'tell application "System Events" to delete (every login item whose name is "WordHippo Lookup")' 2>/dev/null || true
rm -rf "$HOME/Applications/WordHippo Lookup.app" \
       "$HOME/Library/Caches/com.jeffchilders.wordhippolookup"
defaults delete com.jeffchilders.wordhippolookup 2>/dev/null || true
/System/Library/CoreServices/pbs -update || true
echo "Removed. (Also remove it under Privacy & Security ▸ Accessibility if you like.)"
