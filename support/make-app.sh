#!/bin/bash
# Assembles "EventKit MCP.app" from a release build and signs it. Used by install.sh and by CI
# for the .pkg.
#
#   support/make-app.sh <eventkit-mcp binary> <folder to put the app in>
#
# CODESIGN_IDENTITY names the certificate to sign with, for example "Developer ID Application"
# (codesign takes any part of the certificate's name that matches one certificate in the
# keychain). Not set, or "-": signed ad hoc.
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$1"
APP="$2/EventKit MCP.app"
VERSION="$(tr -d '[:space:]' < "$HERE/VERSION")"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
sed "s/__VERSION__/$VERSION/g" "$HERE/support/Info.plist" > "$APP/Contents/Info.plist"
cp "$BIN" "$APP/Contents/MacOS/eventkit-mcp"
# What `eventkit-mcp install` needs, so the command works with only the app present.
cp "$HERE/support/config.example.json" "$HERE/support/nl.de-assistent.eventkit-mcp.plist" "$HERE/support/eventkit-mcp" "$APP/Contents/Resources/"
# The window's texts in English and Dutch, and the Dutch reasons in the access dialogs. Copied
# before signing: the signature seals Resources.
cp -R "$HERE/support/en.lproj" "$HERE/support/nl.lproj" "$APP/Contents/Resources/"
IDENTITY="${CODESIGN_IDENTITY:--}"
if [ "$IDENTITY" = "-" ]; then
  # Ad hoc: the signature has no stable identity. macOS ties Calendar and Reminders access to
  # the build, not to this identifier, so an update can ask again.
  codesign --force --sign - --identifier nl.de-assistent.eventkit-mcp "$APP"
else
  # A certificate: macOS ties Calendar and Reminders access to the identifier and the team, so
  # an update keeps it. The hardened runtime and a timestamp are what notarization requires.
  codesign --force --sign "$IDENTITY" --identifier nl.de-assistent.eventkit-mcp \
    --options runtime --timestamp --entitlements "$HERE/support/entitlements.plist" "$APP"
  codesign --verify --strict "$APP"
fi
echo "$APP ($VERSION)"
