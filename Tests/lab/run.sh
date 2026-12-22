#!/bin/bash
# End-to-end test in one container that has no network. The Mac itself is not touched.
set -euo pipefail
export DOCKER_CONTEXT=${DOCKER_CONTEXT:-desktop-linux}
cd "$(dirname "$0")/../.."
root=$PWD; img=defense-lab:3
docker image inspect $img >/dev/null 2>&1 || docker build -q -t $img Tests/lab
# SYS_ADMIN creates the second network space. SYS_PTRACE lets Linux tell which app owns a connection.
# rp_filter is a Linux-only filter that macOS does not have.
docker run --rm --name defense-lab --network none --cap-add NET_ADMIN --cap-add SYS_ADMIN --cap-add SYS_PTRACE \
  --security-opt seccomp=unconfined --ulimit nofile=4096 \
  --sysctl net.ipv4.conf.all.rp_filter=0 --sysctl net.ipv4.conf.default.rp_filter=0 --device /dev/net/tun \
  -v "$root/Tests/lab:/lab:ro" -v "$root/Resources:/res:ro" \
  -v "$root/engine/sing-box-linux-amd64:/engine:ro" $img bash /lab/mac.sh
