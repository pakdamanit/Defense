#!/bin/bash
# Safe on the Mac: no tunnel, route, DNS or firewall change happens here.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
swiftc -DTEST_GUARD -swift-version 5 -parse-as-library ./*.swift Tests/Checks.swift -o .build/Checks
.build/Checks
bash -n Resources/defense-root.sh
engine=$PWD/engine/sing-box-darwin-amd64
out=$PWD/.build/test-output
(
  # Load only the functions, not the commands at the end.
  eval "$(sed -n '/^entry_ok() {/,/^render() {/p' Resources/defense-root.sh | sed '$d')"
  eval "$(sed -n '/^policy() {/,/^}/p' Resources/defense-root.sh)"
  for bad in 'suffix:a"b' 'suffix:a b' 'suffix:' 'suffix:-a' $'suffix:a\nb' 'exact:a/b' 'network:0.0.0.0/0' 'network:1.1.1.1' 'country:US' 'local:x' 'x' 'suffix:$(id)'; do
    if entry_ok "$bad"; then echo "FAIL accepts bad entry $bad"; exit 1; fi
  done
  echo 'PASS root part refuses bad entries'
  P=$PWD/Resources S=$out LIST=$out/list PORT=1080 IFACE=en0 UPDNS=192.0.2.53 TUN=utun233 VPNIF='' SERVERS=''
  eval "$(grep '^MARK_' Resources/defense-root.sh)"
  n=0
  for list in '' 'suffix:ir exact:example.com network:198.51.100.0/24 network:2001:db8::/32 country:IR local:private' 'exact:example.com' 'suffix:ir' 'country:IR'; do
    for KIND in socks http system; do
      if [ $KIND = system ]; then VPNIF=utun4 SERVERS='192.0.2.8 192.0.2.9'; else VPNIF='' SERVERS=''; fi
      for CORES in /no-vpn-seen-yet $'/Applications/My VPN.app/core\n/Users/x/second'; do
        : >"$LIST"; for e in $list; do entry_ok "$e"; echo "$e" >>"$LIST"; done
        make_config >"$out/config.json"; "$engine" check -c "$out/config.json"; n=$((n+1))
      done
    done
    policy >"$out/policy.pf"; /sbin/pfctl -n -a com.apple/000.Defense -f "$out/policy.pf" 2>/dev/null
    if grep -Ew 'group|user' "$out/policy.pf"; then echo 'FAIL a rule that can lock up the Mac'; exit 1; fi
  done
  echo "PASS engine accepts $n settings, macOS accepts the firewall rules"
)
