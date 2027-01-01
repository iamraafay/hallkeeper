#!/bin/sh
# Builds LiveScreen into Trial/build, which git ignores.
set -e
cd "$(dirname "$0")"
mkdir -p ../build
xcrun swiftc -swift-version 5 -O -import-objc-header PrivateAPI.h \
  Simulator.swift ScreenView.swift main.swift -o ../build/LiveScreen
