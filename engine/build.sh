#!/bin/bash
# Builds the Defense engine: sing-box 1.14.10 plus defense-mark.patch (see the comment inside it).
#   engine/build.sh SOURCE   SOURCE is an unpacked, unchanged sing-box 1.14.10
# https://github.com/SagerNet/sing-box/archive/refs/tags/v1.14.10.tar.gz
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
src=$(cd "$1" && pwd)
[ -e "$src/common/dialer/defense_mark.go" ] || patch -s -d "$src" -p1 <"$here/defense-mark.patch"
tags=with_gvisor,http2legacy,badlinkname,tfogo_checklinkname0
flags="-X github.com/sagernet/sing-box/constant.Version=1.14.10-defense1 -X runtime.godebugDefault=multipathtcp=0,tlssha1=1 -checklinkname=0 -s -w -buildid="
for os in darwin linux; do
  cgo=0; [ "$os" = linux ] || cgo=1
  CGO_ENABLED=$cgo GOOS=$os GOARCH=amd64 MACOSX_DEPLOYMENT_TARGET=14.0 \
    go build -C "$src" -trimpath -buildvcs=false -tags "$tags" -ldflags "$flags" -o "$here/sing-box-$os-amd64" ./cmd/sing-box
done
