#!/bin/bash
# Builds EventKit MCP from this checkout and installs it for the logged-in user, without the .pkg:
# the app in ~/Library/Application Support/eventkit-mcp, then the same steps as `eventkit-mcp install`. Needs Swift
# (Xcode or the Command Line Tools; 6.4 is the lowest version tested); the .pkg from a release needs neither.
#
#   ./install.sh        build, install, ask for access, start; safe to run again
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
command -v swift >/dev/null || { echo "Needs Swift (6.4 is the lowest version tested): xcode-select --install, or use the .pkg from a release."; exit 1; }

printf '\n\033[1m%s\033[0m\n' "Build"
(cd "$HERE" && swift build -c release --product eventkit-mcp)
SUPPORT="$HOME/Library/Application Support/eventkit-mcp"
mkdir -p "$SUPPORT" && chmod 700 "$SUPPORT"
"$HERE/support/make-app.sh" "$HERE/.build/release/eventkit-mcp" "$SUPPORT"

EVENTKIT_MCP_APP="$SUPPORT/EventKit MCP.app" exec "$HERE/support/eventkit-mcp" install
