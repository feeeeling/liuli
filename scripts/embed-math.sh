#!/usr/bin/env bash
set -euo pipefail
app="$1"
bundle=SwiftMath_SwiftMath.bundle
source="$(dirname "$2")/$bundle"
[[ -d "$source" ]] || { echo "Missing $source" >&2; exit 1; }
dest="$app/Contents/Resources/$bundle"
rm -rf "$dest"
ditto "$source" "$dest"

# Keep only Latin Modern Math (SwiftMath's default font used by Liuli) + license files,
# pruning ~6.3 MB of unused secondary math font families from every release & delta archive.
fonts_dir="$dest/Contents/Resources/mathFonts.bundle"
if [[ -d "$fonts_dir" && -s "$fonts_dir/latinmodern-math.otf" ]]; then
  find "$fonts_dir" -maxdepth 1 -type f \
    ! -name 'latinmodern-math.otf' \
    ! -name 'latinmodern-math.plist' \
    ! -name 'Info.plist' \
    ! -name 'LICENSE*' \
    ! -name '*LICENSE*' \
    ! -name 'OFL*' \
    -delete
fi
