#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../app"
# The native CLI backend only looks for resource bundles in the .app root,
# which codesign rejects. Use the app-aware resource accessor instead.
backend=swiftbuild
if ! swift build --help | grep 'swiftbuild' >/dev/null; then
  backend=xcode
fi
export MACOSX_DEPLOYMENT_TARGET=15.0
case "$1" in
  release) config=Release ;;
  debug) config=Debug ;;
  *) exit 2 ;;
esac
# Xcode 26 uses a different Products directory than newer SwiftPM. Keep
# native swift test outputs out of this tree, including its debug symlink.
build="$PWD/.build/packaging"
swift build --build-system "$backend" --scratch-path "$build" -c "$1" --product Liuli
binary="$(find "$build" -type f -path "*/Products/$config/Liuli" -print)"
if [[ ! -x "$binary" ]]; then
  echo "Expected exactly one $config executable in $build, found: $binary" >&2
  find "$build" -name Liuli -type f -print >&2
  exit 1
fi
printf '%s\n' "$binary" > "$build/$1-binary"
