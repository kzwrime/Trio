#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
developer=$(xcode-select -p)
if [[ $developer == */CommandLineTools ]]; then
    frameworks="$developer/Library/Developer/Frameworks"
    libraries="$developer/Library/Developer/usr/lib"
    swift test -Xswiftc -F -Xswiftc "$frameworks" \
        -Xlinker -F -Xlinker "$frameworks" \
        -Xlinker -rpath -Xlinker "$frameworks" \
        -Xlinker -rpath -Xlinker "$libraries" "$@"
else
    swift test "$@"
fi
