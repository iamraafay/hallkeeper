#!/bin/bash
# Publishes the version in scripts/build.sh: builds it, signs it, lets Apple check it, and puts it on GitHub.
# Runs on a Mac, so that no certificate or key is ever on GitHub. It needs:
# - the pushed tag of this version, checked out, with nothing changed
# - a "Developer ID Application" certificate in the keychain
# - a way to send the app to Apple: a profile saved with "xcrun notarytool store-credentials", named in
#   HALLKEEPER_NOTARY_PROFILE, or else the asc command, signed in
# - the gh command, signed in
# Add --dry-run to do everything except publishing. It doesn't need the tag.
# It doesn't run the tests. scripts/check.sh does.
set -euo pipefail
cd "$(dirname "$0")/.."

stop() { echo "$1" >&2; exit 1; }
publish=yes
case "${1:-}" in
  "") ;;
  --dry-run) publish= ;;
  *) echo "Use: scripts/release.sh [--dry-run]" >&2; exit 2 ;;
esac

version=$(sed -n 's/^version=//p' scripts/build.sh); tag=v$version
[ -z "$(git status --porcelain)" ] || stop "Something isn't committed."
if [ -n "$publish" ]; then
  commit=$(git rev-parse HEAD)
  [ "$(git rev-parse -q --verify "refs/tags/$tag^{commit}")" = "$commit" ] || stop "This commit isn't $tag."
  [ "$(git ls-remote origin "refs/tags/$tag^{}" | cut -f1)" = "$commit" ] || stop "$tag isn't on GitHub yet, or is another commit there."
  ! gh release view "$tag" > /dev/null 2>&1 || stop "$tag is already released."
fi

identities=$(security find-identity -v -p codesigning | awk '/"Developer ID Application: / { print $2 }')
[ "$(wc -w <<< "$identities")" -eq 1 ] || stop "The keychain must hold exactly one Developer ID Application certificate."
HALLKEEPER_SIGN=$identities scripts/build.sh

app=build/Hallkeeper.app zip=build/Hallkeeper.zip
codesign --verify --deep --strict "$app"
rm -f "$zip" "$zip.sha256"
ditto -c -k --keepParent "$app" "$zip"
echo "Apple is checking it. This usually takes a few minutes."
if [ -n "${HALLKEEPER_NOTARY_PROFILE:-}" ]; then
  xcrun notarytool submit "$zip" --keychain-profile "$HALLKEEPER_NOTARY_PROFILE" --wait
else
  asc notarization submit --file "$zip" --wait --output table
fi
# Puts Apple's answer into the app, so it also opens without a connection. Fails if Apple refused it.
xcrun stapler staple "$app"

rm "$zip"
ditto -c -k --keepParent "$app" "$zip"
(cd build && shasum -a 256 Hallkeeper.zip > Hallkeeper.zip.sha256)

# What people get is the zip, so that is what is checked.
check=$(mktemp -d)
trap 'rm -rf "$check"' EXIT
ditto -x -k "$zip" "$check"
codesign --verify --deep --strict "$check/Hallkeeper.app"
xcrun stapler validate "$check/Hallkeeper.app"
# What macOS decides when someone opens it. Only the verdict, not whose certificate it is.
verdict=$(spctl --assess --type execute --verbose=2 "$check/Hallkeeper.app" 2>&1) || stop "macOS would block it."
grep -qx "source=Notarized Developer ID" <<< "$verdict" || stop "macOS doesn't see Apple's check in it."
echo "macOS accepts it: checked by Apple."
[ "$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$check/Hallkeeper.app/Contents/Info.plist")" = "$version" ] || stop "The app isn't $version."

if [ -z "$publish" ]; then echo "Ready, and not published: $zip"; exit; fi
gh release create "$tag" "$zip" "$zip.sha256" --verify-tag --prerelease --title "Hallkeeper $version" --notes-file process/release-notes.md
