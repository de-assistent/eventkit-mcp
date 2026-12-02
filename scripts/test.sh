#!/bin/bash
# Runs the Swift tests. With only the Command Line Tools installed (no Xcode), SwiftPM does
# not find the Testing framework and its macros by itself; these flags point it there.
set -euo pipefail
cd "$(dirname "$0")/.." || exit 1
CLT=/Library/Developer/CommandLineTools
if [ -d "$CLT/Library/Developer/Frameworks/Testing.framework" ] && ! xcode-select -p | grep -q "\.app/Contents/Developer"; then
  exec swift test \
    -Xswiftc -plugin-path -Xswiftc "$CLT/usr/lib/swift/host/plugins/testing" \
    -Xswiftc -F -Xswiftc "$CLT/Library/Developer/Frameworks" \
    -Xlinker -F -Xlinker "$CLT/Library/Developer/Frameworks" \
    -Xlinker -rpath -Xlinker "$CLT/Library/Developer/Frameworks" "$@"
fi
exec swift test "$@"
