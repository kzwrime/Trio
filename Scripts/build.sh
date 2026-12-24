#!/bin/zsh
set -euo pipefail
root="${0:A:h:h}"
work="${TRIO_WORK_DIR:-$root/.build-work}"
mkdir -p "$work"
work="${work:A}"
source "$root/Scripts/signing.sh"

bundle="${1:-$root/dist/Trio.app}"
staging=$(mktemp -d)
trap 'rm -r "$staging"' EXIT
app="$staging/Trio.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

cd "$root"
slices=()
for architecture in arm64 x86_64; do
    flags=(-c release --triple "$architecture-apple-macosx14.0" --scratch-path "$work/build-$architecture")
    swift build $flags
    slices+=("$(swift build $flags --show-bin-path)/Trio")
done
lipo -create $slices -output "$app/Contents/MacOS/Trio"

cp Resources/Info.plist "$app/Contents/Info.plist"
if [[ -n "${VERSION:-}" ]]; then
    plutil -replace CFBundleShortVersionString -string "$VERSION" "$app/Contents/Info.plist"
    plutil -replace CFBundleVersion -string "$(date +%Y%m%d%H%M)" "$app/Contents/Info.plist"
fi
swift Scripts/icon.swift "$staging/AppIcon.iconset"
iconutil -c icns "$staging/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
sign_app "$app"
codesign --verify --strict --all-architectures "$app"

mkdir -p "${bundle:h}"
[[ -e "$bundle" ]] && rm -r "$bundle"
ditto "$app" "$bundle"
print "Built ${bundle:A} ($(lipo -archs "$bundle/Contents/MacOS/Trio"))"
