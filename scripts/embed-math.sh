#!/usr/bin/env bash
set -euo pipefail
app="$1"
bundle=SwiftMath_SwiftMath.bundle
source="$(dirname "$2")/$bundle"
[[ -d "$source" ]] || { echo "Missing $source" >&2; exit 1; }
ditto "$source" "$app/Contents/Resources/$bundle"
