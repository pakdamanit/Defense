#!/bin/bash
until ip link show w0 >/dev/null 2>&1; do sleep 0.1; done
ip link set lo up; ip addr add 45.90.0.2/24 dev w0; ip link set w0 up
for ip in 1.1.1.1 45.90.9.10 45.90.9.9 109.162.249.212 142.250.1.1; do ip addr add $ip/32 dev lo; done
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -keyout /run/key.pem -out /run/cert.pem -subj /CN=lab \
  -addext 'subjectAltName=DNS:www.gstatic.com,IP:1.1.1.1' 2>/dev/null
touch /run/world.ready
# Everything the Mac sends that is not the VPN link itself is counted here.
nft -f - <<'N' || exit 1
table inet seen {
 chain in { type filter hook input priority 0; ip saddr 45.90.0.3 tcp dport != 8388 counter
  ip saddr 45.90.0.3 meta l4proto != tcp counter
 }
}
N
cat >/run/server.json <<'J'
{"log":{"level":"warn"},"inbounds":[{"type":"shadowsocks","listen":"0.0.0.0","listen_port":8388,"method":"aes-128-gcm","password":"lab"}],"outbounds":[{"type":"direct"}]}
J
/engine run -c /run/server.json &
exec python3 -I /lab/world.py
