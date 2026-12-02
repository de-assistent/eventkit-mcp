#!/bin/bash
# Selects the newest release Xcode on a CI runner. Betas and release candidates are skipped, so a
# runner image that carries one does not decide which compiler builds the installer. Fails when
# its Swift is older than the lowest version tested, and tells the later steps of the job what
# was chosen (BUILT_WITH), so that a release can say what built it. Needs sudo.
set -euo pipefail
minimum=6.4
xcode="$(for x in /Applications/Xcode*.app; do [ ! -d "$x" ] || echo "$x"; done | grep -viE 'beta|_rc|release_candidate' | sort -V | tail -1 || true)"
[ -n "$xcode" ] || { echo "select-xcode: no release Xcode in /Applications" >&2; exit 1; }
sudo xcode-select -s "$xcode"
echo "Using $xcode"
swift --version
swift_version="$(swift --version 2>&1 | sed -n 's/.*Swift version \([0-9][0-9.]*\).*/\1/p' | sed -n 1p)"
[ -n "$swift_version" ] || { echo "select-xcode: cannot read the Swift version" >&2; exit 1; }
if [ "$(printf '%s\n%s\n' "$minimum" "$swift_version" | sort -V | sed -n 1p)" != "$minimum" ]; then
  echo "select-xcode: Swift $swift_version is older than $minimum, the lowest version tested" >&2
  exit 1
fi
# sed reads all of the output, so xcodebuild never writes to a closed pipe (which pipefail would fail on).
xcode_version="$(xcodebuild -version | sed -n 1p)"
[ -z "${GITHUB_ENV:-}" ] || echo "BUILT_WITH=$xcode_version, Swift $swift_version" >> "$GITHUB_ENV"
