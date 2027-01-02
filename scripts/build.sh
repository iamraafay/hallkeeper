#!/bin/bash
# Builds Hallkeeper.app into build/. Add --test-build for the version that can load
# made-up simulators and a test clock ("Hallkeeper Test.app").
set -euo pipefail
cd "$(dirname "$0")/.."

# The release tag is this with a v in front.
version=0.2.0

name="Hallkeeper" configuration=release id=com.raafay.hallkeeper
case "${1:-}" in
  "") ;;
  --test-build) name="Hallkeeper Test" configuration=debug id=com.raafay.hallkeeper.test ;;
  *) echo "Use: scripts/build.sh [--test-build]" >&2; exit 2 ;;
esac

commit=$(git rev-parse --short=7 HEAD)
# A build with changes that aren't committed says so.
[ -z "$(git status --porcelain)" ] || commit="$commit+changes"

swift build -c "$configuration" --product Hallkeeper
swift build -c "$configuration" --product hallkeeper-command
app="build/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
built=$(swift build -c "$configuration" --show-bin-path)
cp "$built/Hallkeeper" "$app/Contents/MacOS/Hallkeeper"
# The command agents use.
cp "$built/hallkeeper-command" "$app/Contents/Helpers/hallkeeper"
cp Resources/Hallkeeper.icns "$app/Contents/Resources/Hallkeeper.icns"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundleExecutable</key><string>Hallkeeper</string>
  <key>CFBundleIconFile</key><string>Hallkeeper</string>
  <key>CFBundleIdentifier</key><string>$id</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>HallkeeperCommit</key><string>$commit</string>
  <key>LSMinimumSystemVersion</key><string>27.0</string>
  <key>LSUIElement</key><true/>
  <key>NSDesktopFolderUsageDescription</key><string>Screenshots you take are saved to the Desktop.</string>
</dict></plist>
PLIST
codesign --force --sign - "$app/Contents/Helpers/hallkeeper"
codesign --force --sign - "$app"
echo "Built $app ($commit)"
