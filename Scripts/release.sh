#!/bin/zsh
# Builds a signed and notarized disk image that passes Gatekeeper on other Macs.
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=trio Scripts/release.sh 1.1
# Create the profile once with: xcrun notarytool store-credentials trio
set -euo pipefail
root="${0:A:h:h}"
version="${1:?usage: release.sh <version>}"
: "${SIGN_IDENTITY:?set SIGN_IDENTITY to a Developer ID Application certificate}"
: "${NOTARY_PROFILE:?set NOTARY_PROFILE to a notarytool keychain profile}"
[[ $SIGN_IDENTITY == "Developer ID Application:"* ]] || { print -u2 "SIGN_IDENTITY must be a Developer ID Application certificate"; exit 1 }

staging=$(mktemp -d)
trap 'rm -r "$staging"' EXIT
mkdir "$staging/content"
app="$staging/content/Trio.app"
VERSION="$version" "$root/Scripts/build.sh" "$app"

ditto -c -k --keepParent "$app" "$staging/Trio.zip"
xcrun notarytool submit "$staging/Trio.zip" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$app"

ln -s /Applications "$staging/content/Applications"
mkdir -p "$root/dist"
image="$root/dist/Trio-$version.dmg"
hdiutil create -volname Trio -srcfolder "$staging/content" -format UDZO -ov "$image"
codesign --force --timestamp --sign "$SIGN_IDENTITY" "$image"
xcrun notarytool submit "$image" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$image"
spctl --assess --type open --context context:primary-signature --verbose "$image"
print "Released ${image:A}"
