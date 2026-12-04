#!/bin/bash
# Render the scene to PNGs on a machine without a Mac (Linux with a Swift
# toolchain): Tools/preview/preview.sh [--times 5,14.5] [--seed 7] [--grid 189x62]
set -e
here=$(cd "$(dirname "$0")" && pwd); root=$here/../..
SWIFTC=${SWIFTC:-swiftc}
b=$root/build/preview; mkdir -p "$b/src"
for f in Core CellBuffer Fish Anemone Scene; do
  sed 's/^import simd$//' "$root/Sources/AsciiReef/$f.swift" > "$b/src/$f.swift"
done
"$SWIFTC" -O -module-name Preview "$b"/src/*.swift "$here/simd_shim.swift" "$here/main.swift" -o "$b/preview"
"$b/preview" --out "$b/frames.bin" "$@"
python3 "$here/render.py" "$b/frames.bin" "$b/frame"
