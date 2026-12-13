#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../app"
# The native CLI backend only looks for resource bundles in the .app root,
# which codesign rejects. Use the app-aware resource accessor instead.
backend=swiftbuild
if ! swift build --help | grep 'swiftbuild' >/dev/null; then
  backend=xcode
fi
# Xcode 26.3 can strongly import the 26-only screenshot classes even
# inside an availability check, preventing dyld from launching on macOS 15.
export MACOSX_DEPLOYMENT_TARGET=15.0
swift build --build-system "$backend" -c "$1" --product Liuli \
  -Xlinker -weak_framework -Xlinker ScreenCaptureKit
