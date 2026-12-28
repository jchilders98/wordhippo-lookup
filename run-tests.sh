#!/bin/bash
# Compiles the Foundation-only core (stream parser, helpers, cache) with the tests and runs them
# against the saved wordhippo.com pages in fixtures/. Works on macOS and Linux.
set -euo pipefail
# Prefer the Command Line Tools if the full Xcode license hasn't been agreed to.
if [ -d /Library/Developer/CommandLineTools ]; then
  if ! swiftc --version >/dev/null 2>&1; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
  fi
fi
HERE="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
SQLITE_FLAGS=(-lsqlite3)
if [ "$(uname)" != "Darwin" ]; then
  SQLITE_FLAGS+=(-Xcc -fmodule-map-file="$HERE/Sources/Core/CSQLite/module.modulemap")
fi
swiftc -O -swift-version 5 "${SQLITE_FLAGS[@]}" "$HERE"/Sources/Core/*.swift "$HERE"/Tests/CoreTests/main.swift -o "$TMP/coretests"
WORDHIPPO_REFERENCE_DB="$HERE/Resources/reference.sqlite" "$TMP/coretests" "$HERE/fixtures"
python3 "$HERE/Tests/test_build_reference.py"
