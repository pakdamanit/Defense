#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift_args=(-swift-version 5 -parse-as-library -target "$(uname -m)-apple-macosx14.0")
app=Defense.app
stage=$(mktemp -d .build-stage.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
contents="$stage/$app/Contents"
mkdir -p "$contents/MacOS"
swiftc "${swift_args[@]}" ./*.swift -o "$contents/MacOS/Defense"
cp Info.plist "$contents/"
iconset="$stage/Defense.iconset"
mkdir -p "$iconset" "$contents/Resources"
sips -s format png Artwork/Defense.svg --out "$stage/Defense.png" >/dev/null
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$stage/Defense.png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size*2))" "$((size*2))" "$stage/Defense.png" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$contents/Resources/Defense.icns"
engine=engine # sing-box 1.14.10 with our small patch, made by engine/build.sh
mkdir -p "$contents/Resources"
cp "$engine/sing-box-darwin-amd64" "$contents/Resources/sing-box"
cp "$engine/LICENSE" "$contents/Resources/sing-box-LICENSE"
cp "$engine/COPYING" "$contents/Resources/sing-box-COPYING"
test -x "$contents/Resources/sing-box"
cp Resources/defense-root.sh Resources/geoip-ir.srs "$contents/Resources/"
# The app compares this with the installed copy to know if it already has permission.
(cd "$contents/Resources" && cat sing-box geoip-ir.srs defense-root.sh | shasum -a 256 | cut -c1-64 >version)
codesign --force --sign - "$stage/$app"
codesign --verify --strict "$stage/$app"
mkdir -p .build
for dest in ".build/$app" "$app"; do
    rm -rf "$dest"
    ditto "$stage/$app" "$dest"
    codesign --verify --strict "$dest"
done
