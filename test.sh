#!/bin/zsh
# Runs the unit tests. Swift Testing ships with the Command Line Tools but off their search
# paths, and `swift test` only runs it when told where it is; with Xcode, `swift test` alone works.
set -e
cd "$(dirname "$0")"
CLT=/Library/Developer/CommandLineTools/Library/Developer
if [[ -d "$CLT/Frameworks/Testing.framework" ]]; then
  exec swift test -Xswiftc -F -Xswiftc "$CLT/Frameworks" \
    -Xlinker -F -Xlinker "$CLT/Frameworks" \
    -Xlinker -rpath -Xlinker "$CLT/Frameworks" -Xlinker -rpath -Xlinker "$CLT/usr/lib" "$@"
fi
exec swift test "$@"
