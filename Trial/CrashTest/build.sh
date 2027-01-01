#!/bin/sh
# Builds CrashTest.app and the window lister into Trial/build, which git ignores.
set -e
cd "$(dirname "$0")"
app=../build/CrashTest.app/Contents
mkdir -p $app/MacOS
xcrun swiftc -swift-version 5 main.swift -o $app/MacOS/CrashTest
xcrun swiftc -swift-version 5 windows.swift -o ../build/windows
cat > $app/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.raafay.hallkeeper.crashtest</string>
<key>CFBundleName</key><string>CrashTest</string>
<key>CFBundleExecutable</key><string>CrashTest</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
P
