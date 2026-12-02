#!/bin/bash
# Builds the installer: "EventKit MCP.app" in /Library/Application Support/eventkit-mcp (out of
# sight, not in Applications) and the command in /usr/local/bin/eventkit-mcp. Needs Swift; 6.4 is the lowest version tested (CI uses the newest Xcode on the runner).
#
#   support/make-pkg.sh <output folder>    writes eventkit-mcp-<version>-macos.pkg
#
# Without the variables below, the app is signed ad hoc and the package is not signed. For a
# release that macOS opens without a warning, set all three steps:
#   CODESIGN_IDENTITY    signs the app, for example "Developer ID Application" (see make-app.sh)
#   INSTALLER_IDENTITY   signs the package, for example "Developer ID Installer"
#   notarization, one of:
#     NOTARY_PROFILE     a keychain profile made with `xcrun notarytool store-credentials`
#     NOTARY_KEY         path of an App Store Connect API key (.p8), with NOTARY_KEY_ID and, for
#                        a team key, NOTARY_ISSUER_ID
set -euo pipefail

CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
INSTALLER_IDENTITY="${INSTALLER_IDENTITY:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
NOTARY_KEY="${NOTARY_KEY:-}"
# Half a configuration stops here, before the build, instead of giving a package that looks
# signed and still gets the warning.
if [ -n "$INSTALLER_IDENTITY" ] && [ "$CODESIGN_IDENTITY" = "-" ]; then
  echo "make-pkg: INSTALLER_IDENTITY is set but CODESIGN_IDENTITY is not: the app would be ad hoc in a signed package" >&2
  exit 1
fi
if [ "$CODESIGN_IDENTITY" != "-" ] && [ -z "$INSTALLER_IDENTITY" ]; then
  echo "make-pkg: CODESIGN_IDENTITY is set but INSTALLER_IDENTITY is not: the package would not be signed" >&2
  exit 1
fi
if [ -n "$NOTARY_PROFILE$NOTARY_KEY" ] && [ -z "$INSTALLER_IDENTITY" ]; then
  echo "make-pkg: notarization needs a signed package: set CODESIGN_IDENTITY and INSTALLER_IDENTITY" >&2
  exit 1
fi
if [ -n "$NOTARY_KEY" ] && [ -z "${NOTARY_KEY_ID:-}" ]; then
  echo "make-pkg: NOTARY_KEY needs NOTARY_KEY_ID" >&2
  exit 1
fi
export CODESIGN_IDENTITY

HERE="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mkdir -p "$1" && cd "$1" && pwd)"
VERSION="$(tr -d '[:space:]' < "$HERE/VERSION")"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

(cd "$HERE" && swift build -c release --product eventkit-mcp --arch arm64)
BIN="$(cd "$HERE" && swift build -c release --product eventkit-mcp --arch arm64 --show-bin-path)/eventkit-mcp"

mkdir -p "$WORK/root/Library/Application Support/eventkit-mcp" "$WORK/root/usr/local/bin"
"$HERE/support/make-app.sh" "$BIN" "$WORK/root/Library/Application Support/eventkit-mcp"
cp "$HERE/support/eventkit-mcp" "$WORK/root/usr/local/bin/eventkit-mcp"
chmod 755 "$WORK/root/usr/local/bin/eventkit-mcp"
# No extended attributes in the payload: they turn into "._" files in the package.
xattr -cr "$WORK/root"
codesign --verify --strict "$WORK/root/Library/Application Support/eventkit-mcp/EventKit MCP.app"
export COPYFILE_DISABLE=1

# Without this, Installer may "relocate" the app to wherever another copy with the same
# identifier lives instead of where this package puts it.
pkgbuild --analyze --root "$WORK/root" "$WORK/components.plist" >/dev/null
plutil -replace 0.BundleIsRelocatable -bool NO "$WORK/components.plist"
# Without this, Installer skips the app when a newer one is installed, while the command in
# /usr/local/bin is still replaced: installing an older .pkg to roll back would mix versions.
plutil -replace 0.BundleIsVersionChecked -bool NO "$WORK/components.plist"

PKG="$OUT/eventkit-mcp-$VERSION-macos.pkg"
pkgbuild --root "$WORK/root" --component-plist "$WORK/components.plist" \
  --identifier nl.de-assistent.eventkit-mcp.pkg --version "$VERSION" --install-location / \
  "$WORK/unsigned.pkg"
if [ -n "$INSTALLER_IDENTITY" ]; then
  productsign --sign "$INSTALLER_IDENTITY" --timestamp "$WORK/unsigned.pkg" "$PKG"
  pkgutil --check-signature "$PKG"
else
  cp "$WORK/unsigned.pkg" "$PKG"
fi

if [ -n "$NOTARY_PROFILE$NOTARY_KEY" ]; then
  # Apple checks the package and the app in it. --wait returns when Apple has an answer.
  if [ -n "$NOTARY_PROFILE" ]; then
    xcrun notarytool submit "$PKG" --keychain-profile "$NOTARY_PROFILE" --wait
  elif [ -n "${NOTARY_ISSUER_ID:-}" ]; then
    xcrun notarytool submit "$PKG" --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" --wait
  else
    xcrun notarytool submit "$PKG" --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --wait
  fi
  # Attaches Apple's ticket, so the package also opens on a Mac that is offline. This fails when
  # Apple rejected the package, whatever notarytool's exit status was.
  xcrun stapler staple "$PKG"
  # What Gatekeeper will say on the Mac that installs it.
  spctl --assess --type install -v "$PKG"
fi

# The same files without an installer. The app in it is signed like the one in the package; a
# ticket cannot be attached to a .tar.gz, so a Mac checks a notarized app in it with Apple online.
(cd "$WORK/root" && tar -czf "$OUT/eventkit-mcp-$VERSION-macos.tar.gz" Library usr)
echo "$PKG"
