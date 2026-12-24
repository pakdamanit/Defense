#!/bin/bash
# Runs the real defense-root.sh against stand-ins for the macOS commands.
# The fake Internet lives in its own network space, joined to this one by a virtual cable.
unshare -n bash /lab/world.sh & W=$!
sleep 1; ip link add eth0 type veth peer name w0 netns $W || exit 1
ip addr add 45.90.0.3/24 dev eth0; ip link set eth0 up; ip link set lo up
until [ -e /run/world.ready ]; do sleep 0.2; done
cp /run/cert.pem /usr/local/share/ca-certificates/lab.crt; update-ca-certificates >/dev/null 2>&1
ip route replace default via 45.90.0.2; echo 'nameserver 45.90.0.2' >/etc/resolv.conf
leaks() { nsenter -t $W -n nft list table inet seen | awk '{for(i=1;i<NF;i++) if($i=="packets") n+=$(i+1)} END{print n+0}'; }
for x in /lab/stubs/*; do rm -f /usr/bin/${x##*/} /sbin/${x##*/} /usr/sbin/${x##*/}; cp $x /usr/bin/; done
cp /engine /usr/bin/vpnapp
cat >/run/vpn.json <<'J'
{"log":{"level":"warn"},"dns":{"servers":[{"type":"local","tag":"l"}]},"inbounds":[{"type":"mixed","listen":"127.0.0.1","listen_port":1080}],
"outbounds":[{"type":"shadowsocks","server":"vpn.example.com","server_port":8388,"method":"aes-128-gcm","password":"lab","domain_resolver":"l"}]}
J
vpn() { nohup vpnapp run -c /run/vpn.json >>/run/vpn.log 2>&1 & sleep 1; }
S="/Library/Application Support/Defense"; ME=45.90.0.3
P=/Library/PrivilegedHelperTools/com.hamed.Defense
# An ordinary user without a password, exactly like the app after the first permission.
useradd -m ali; useradd -m eve
R() { (cd /; runuser -u ali -- sudo -n $P/defense-root.sh "$@"); }
LIST='suffix:ir country:IR local:private'
on() { R on 1080 $LIST; }
mkdir /run/bundle; cp /engine /run/bundle/sing-box; cp /res/* /run/bundle/; echo lab1 >/run/bundle/version
site() { curl -s -m 5 "http://$1/"; }
bad=0
t() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; bad=1; fi; }
clean() { ! ip link show utun233 >/dev/null 2>&1 && [ "$(cat /etc/resolv.conf)" = 'nameserver 45.90.0.2' ] && ! nft list ruleset | grep -q drop &&
  [ ! -e "$S/active" ] && [ ! -e /var/run/com.hamed.Defense.mode ] && ! pgrep -f 'Defense/engine' >/dev/null && ! pgrep -f 'sh watch' >/dev/null; }
until_ok() { for i in $(seq 25); do eval "$1" && return 0; sleep 1; done; return 1; }
via_vpn() { a=$(site www.example.com); [ -n "$a" ] && [ "$a" != $ME ]; }
mkdir -p /var/run
for i in $(seq 40); do site 45.90.9.9 >/dev/null && break; sleep 0.5; done
t 'start: Mac is visible without Defense' '[ "$(site www.example.com)" = $ME ]'
t 'before permission: refused' '! on 2>/dev/null | grep -q On'
t 'permission once' '[ "$(bash -p /res/defense-root.sh setup ali /run/bundle | tail -1)" = Ready ]'
t 'permission file is valid and private' 'visudo -c >/dev/null && [ "$(stat -c "%U %a" /etc/sudoers.d/defense)" = "root 440" ]'
t 'user cannot change the root part' '! runuser -u ali -- test -w $P/engine && ! runuser -u ali -- test -w $P/defense-root.sh && ! runuser -u ali -- test -w $P'
t 'no password for setup, watch or a shell' '! R setup ali /run/bundle 2>/dev/null && ! R watch 2>/dev/null && ! runuser -u ali -- sudo -n id 2>/dev/null'
t 'other users get nothing' '! (cd /; runuser -u eve -- sudo -n $P/defense-root.sh off 2>/dev/null)'
t 'bad values are refused' '[ "$(R on 1080 "suffix:a\"b")$(R on 99999)$(R on "1;id")" = "DEFENSE-ERROR listDEFENSE-ERROR portDEFENSE-ERROR port" ]'
t 'refusal leaves nothing behind' clean

# The VPN app was never open.
o=$(on); echo "  output: $o"; t 'VPN app closed: turn on works' '[ "$(tail -1 <<<"$o")" = On ]'
[ "$(tail -1 <<<"$o")" = On ] || { cat "$S/engine.log" "$S/config.new"; exit 1; }
before=$(leaks); sleep 5
t 'VPN app closed: stays on' '[ "$(cat /var/run/com.hamed.Defense.mode)" = On ] && nft list ruleset | grep -q drop'
t 'VPN app closed: sites blocked' '! site www.example.com >/dev/null && ! site 45.90.9.9 >/dev/null'
ping -c1 -W1 45.90.9.9 >/dev/null 2>&1
t 'VPN app closed: no packet left the Mac' '[ "$before" = "$(leaks)" ]'
t 'VPN app closed: direct list works' '[ "$(site shop.ir)" = $ME ]'
vpn; t 'VPN opened later: works by itself' 'until_ok via_vpn'
t 'turn off, no password' '[ "$(R off | tail -1)" = Off ] && clean'

# The app is open and listens, but its server does not answer. This is what happened on the real Mac.
pkill vpnapp; sleep 1; cp /run/vpn.json /run/vpn.good; sed -i 's/8388/8399/' /run/vpn.json; vpn
t 'VPN open but not connected: turn on works' '[ "$(on | tail -1)" = On ]'
before=$(leaks); t 'VPN open but not connected: blocked and still on' '! site www.example.com >/dev/null && sleep 4 && ! site 45.90.9.9 >/dev/null && [ "$(cat /var/run/com.hamed.Defense.mode)" = On ]'
pkill vpnapp; cp /run/vpn.good /run/vpn.json; vpn
t 'VPN connects later: works by itself' 'until_ok via_vpn'
# Another kind of VPN app on the same port, HTTP only.
pkill vpnapp; sleep 3; sed 's/"mixed"/"http"/' /run/vpn.good >/run/vpn.json; cp /engine /usr/bin/vpnapp2
nohup vpnapp2 run -c /run/vpn.json >>/run/vpn.log 2>&1 &
sleep 1; t 'another VPN app on the port: noticed' 'until_ok via_vpn'
pkill vpnapp2; sleep 3; cp /run/vpn.good /run/vpn.json; vpn; t 'first VPN app again: noticed' 'until_ok via_vpn'
R off >/dev/null

# Like the real Mac: the VPN app gives its traffic to a second local proxy app, and that one to a third.
pkill vpnapp; sleep 1; cp /engine /usr/bin/second; cp /engine /usr/bin/third; cp /usr/bin/python3 /usr/bin/localweb
link() { echo '{"log":{"level":"warn"},"inbounds":[{"type":"mixed","listen":"127.0.0.1","listen_port":'$1'}],"outbounds":[{"type":"socks","server":"127.0.0.1","server_port":'$2'}]}'; }
link 1080 1821 >/run/vpn.json; link 1821 1819 >/run/second.json; sed 's/1080/1819/' /run/vpn.good >/run/third.json
start() { nohup $1 run -c /run/$1.json >>/run/vpn.log 2>&1 & }
t 'chain: turn on while all are closed' '[ "$(on | tail -1)" = On ]'
start third; start second; vpn; t 'chain of three local proxy apps works' 'until_ok via_vpn'
echo "  way out: $(sed '1,3d' "$S/active" | tr '\n' ' ')"
(cd /run; localweb -m http.server 8099 --bind 127.0.0.1 >/dev/null 2>&1 &); sleep 1
exec 7<>/dev/tcp/127.0.0.1/8099; sleep 12; exec 7>&-
t 'a local web server gets no way out' '! grep -q localweb "$S/active"'
pkill third; before=$(leaks); t 'chain: last app stopped: blocked' '! site www.example.com >/dev/null && [ "$before" = "$(leaks)" ]'
start third; t 'chain: works again by itself' 'until_ok via_vpn'
R off >/dev/null; t 'chain: turn on while connected' '(for i in 1 2 3; do curl -s -m 5 -x socks5h://127.0.0.1:1080 http://www.example.com/ >/dev/null; done); [ "$(on | tail -1)" = On ] && until_ok via_vpn'
R off >/dev/null; pkill second; pkill third; pkill localweb; pkill vpnapp; sleep 1; cp /run/vpn.good /run/vpn.json; vpn
ip link add t9 type dummy; ip link set t9 up; ip route add 0.0.0.0/1 dev t9
t 'route that hides the gateway: refused, not a dead Internet' '[ "$(on | tail -1)" = "DEFENSE-ERROR route" ]'; ip link del t9
t 'route failure rolls back' clean

# ExpressVPN: no local port, but its own tunnel, two half routes and a host route to its server.
pkill vpnapp; X=/Applications/ExpressVPN.app/Contents/MacOS; mkdir -p $X; cp /engine $X/expressvpn-lightway-rs
xon() { R on system $LIST; }
express() { # interface name
  sed -E 's/"inbounds":\[[^]]*\]/"inbounds":[{"type":"tun","interface_name":"'$1'","address":["100.64.0.6\/30"],"auto_route":false,"stack":"gvisor"}]/; s/vpn.example.com/45.90.9.10/' /run/vpn.good >/run/x.json
  ip route replace 45.90.9.10 via 45.90.0.2 dev eth0
  nohup $X/expressvpn-lightway-rs run -c /run/x.json >>/run/vpn.log 2>&1 &
  for i in $(seq 30); do ip link show $1 >/dev/null 2>&1 && break; sleep 0.1; done
  ip route add 0.0.0.0/1 dev $1; ip route add 128.0.0.0/1 dev $1
}
unexpress() { pkill -f expressvpn-lightway; sleep 1; ip route del 45.90.9.10 2>/dev/null; }
express utun4; t 'ExpressVPN: the test itself works' 'until_ok via_vpn'
t 'ExpressVPN connected: turn on works' '[ "$(xon | tail -1)" = On ]'
t 'ExpressVPN: sites go through it' 'until_ok via_vpn && ip route get 45.90.9.9 | grep -q utun233 && ip route get 200.1.1.1 | grep -q utun233'
t 'ExpressVPN: direct list works' '[ "$(site shop.ir)" = $ME ] && [ "$(site iran-hosted.com)" = $ME ]'
t 'ExpressVPN: app bound to Wi-Fi cannot bypass' '! curl -s -m 3 --interface eth0 http://45.90.9.9/ >/dev/null'
before=$(leaks); unexpress
t 'ExpressVPN dropped: blocked' '! site www.example.com >/dev/null && ! site 45.90.9.9 >/dev/null && sleep 5 && ! site 45.90.9.9 >/dev/null'
t 'ExpressVPN dropped: no packet left the Mac' '[ "$before" = "$(leaks)" ]'
t 'ExpressVPN dropped: its way out is closed again' '! grep -q "utun4 \|45.90.9.10" "$S/policy.pf"'
echo 'nameserver 45.90.0.2' >/etc/resolv.conf; t 'ExpressVPN dropped: old DNS setting is replaced' 'until_ok "grep -q 172.30.90.2 /etc/resolv.conf"'
express utun7; t 'ExpressVPN back under another name: works by itself' 'until_ok via_vpn'
t 'ExpressVPN: turn off keeps its routes' '[ "$(R off | tail -1)" = Off ] && clean && ip route | grep -q "^0.0.0.0/1 dev utun7" && ip route | grep -q "^128.0.0.0/1 dev utun7" && [ ! -s /run/scoped.eth0 ] && via_vpn'
unexpress; t 'ExpressVPN closed: turn on works' '[ "$(xon | tail -1)" = On ] && ! site 45.90.9.9 >/dev/null'
express utun4; t 'ExpressVPN connects later: works by itself' 'until_ok via_vpn'
unexpress; vpn; t 'change from ExpressVPN to a port' '[ "$(on | tail -1)" = On ] && until_ok via_vpn && [ ! -e "$S/scoped" ] && ! grep -q utun4 "$S/policy.pf"'
R off >/dev/null; t 'ExpressVPN: nothing is left behind' clean
pkill vpnapp; echo 'nameserver 100.64.100.1' >/etc/resolv.conf; : >/run/setdns.log
express utun4; t 'ExpressVPN with its own DNS: turn on works' '[ "$(xon | tail -1)" = On ] && until_ok via_vpn'
sleep 5; engine=$(cat "$S/engine.pid")
at=$(date +%s%N); ip route add 45.90.9.11 via 45.90.0.2 dev eth0
for i in $(seq 100); do grep -q '45.90.9.11' "$S/policy.pf" && break; sleep 0.02; done; ms=$(( ($(date +%s%N)-at)/1000000 ))
t "ExpressVPN: a new server is allowed at once ($ms ms)" '[ $ms -lt 1000 ]'; ip route del 45.90.9.11
unexpress; sleep 3; express utun4
t 'ExpressVPN connects again: works, the tunnel did not restart' 'until_ok via_vpn && [ "$engine" = "$(cat "$S/engine.pid")" ]'
t 'ExpressVPN: network settings never changed' '[ ! -s /run/setdns.log ] && [ ! -e "$S/dns.saved" ]'
for i in $(seq 60); do ip route add 45.90.8.$i via 45.90.0.2 dev eth0; ip route del 45.90.8.$i; sleep 0.1; done
t 'ExpressVPN: many network changes do no harm' 'until_ok via_vpn && [ "$engine" = "$(cat "$S/engine.pid")" ] && [ "$(cat /var/run/com.hamed.Defense.mode)" = On ]'
R off >/dev/null; unexpress; echo 'nameserver 45.90.0.2' >/etc/resolv.conf; sleep 3
t 'ExpressVPN: listener ends with Defense' 'clean && ! pgrep -f RTM_ADD.DELETE >/dev/null && ! pgrep -f "route_changes" >/dev/null'

# macOS tools that hang. Turning on must end by itself, clean up, and work the next time.
vpn; touch /run/slow; at=$SECONDS; o=$(on | tail -1); rm /run/slow
t "network settings hang: ends in time ($((SECONDS-at)) s), says so" '[ "$o" = "DEFENSE-ERROR timeout" ] && [ $((SECONDS-at)) -lt 20 ] && clean'
touch /run/pf.hang; at=$SECONDS; o=$(on | tail -1); rm /run/pf.hang
t "something else hangs: ends in time ($((SECONDS-at)) s), says so" '[ "$o" = "DEFENSE-ERROR timeout" ] && [ $((SECONDS-at)) -lt 45 ] && clean'
t 'the next try works' '[ "$(on | tail -1)" = On ] && until_ok via_vpn'
touch /run/slow; sleep 25; t 'network settings hang while on: stays on and works' '[ "$(cat /var/run/com.hamed.Defense.mode)" = On ] && via_vpn'
at=$SECONDS; o=$(on | tail -1); t "hang while already on: reported, still protected" '[ "$o" = "DEFENSE-ERROR timeout" ] && [ -e "$S/active" ] && nft list ruleset | grep -q drop'
o=$(R off | tail -1); t 'hang while turning off: tells it is not complete' '[ "$o" = "DEFENSE-ERROR cleanup" ] && [ -e "$S/dns.saved" ]'
rm /run/slow; t 'turn off again: everything restored' '[ "$(R off | tail -1)" = Off ] && clean'

o=$(on); t 'turn on with VPN connected' '[ "$(tail -1 <<<"$o")" = On ]'
t 'normal site goes through VPN' 'until_ok via_vpn'
t 'HTTPS works' '[ "$(curl -s -m 6 -o /dev/null -w "%{http_code}" https://www.gstatic.com/generate_204)" = 204 ]'
t '.ir site goes direct' '[ "$(site shop.ir)" = $ME ]'
t 'lookalike example-ir.com uses VPN' '[ "$(site example-ir.com)" != $ME ]'
t 'site hosted in Iran goes direct' '[ "$(site iran-hosted.com)" = $ME ]'
t 'ping cannot bypass' '! ping -c1 -W1 -I eth0 45.90.9.9 >/dev/null 2>&1'
t 'app bound to Wi-Fi cannot bypass' '! curl -s -m 3 --interface eth0 http://45.90.9.9/ >/dev/null'
t 'firewall never looks up the owner of a socket' '! grep -Ew "group|user" "$S/policy.pf"'
cat >/run/try.py <<'J'
import socket,sys
port,tos,kind=int(sys.argv[1]),int(sys.argv[2],0),sys.argv[3]
s=socket.socket(socket.AF_INET,socket.SOCK_STREAM if kind=='tcp' else socket.SOCK_DGRAM); s.settimeout(3)
s.setsockopt(socket.SOL_SOCKET,socket.SO_BINDTODEVICE,b'eth0'); s.setsockopt(0,socket.IP_TOS,tos); s.bind(('',port))
s.connect(('45.90.9.9',80)); s.send(b'x'*40)
J
before=$(leaks)
t 'only the port of the engine: blocked' '! python3 -I /run/try.py 25001 0 tcp 2>/dev/null; ! python3 -I /run/try.py 25002 0 udp 2>/dev/null'
t 'only the TOS of the engine: blocked' '! python3 -I /run/try.py 40001 0x10 tcp 2>/dev/null; ! python3 -I /run/try.py 40002 0x10 udp 2>/dev/null'
t 'half of the mark: no packet left the Mac' '[ "$before" = "$(leaks)" ]'
python3 -I /run/try.py 25003 0x10 tcp 2>/dev/null; t 'the full mark is what opens the way' '[ "$(leaks)" -gt "$before" ]'
t 'DNS to a chosen server cannot bypass' '! dig +time=1 +tries=1 -b $ME @45.90.0.2 leaktest.com >/dev/null'
t 'leak counter works (saw the first direct visit)' '[ "$(leaks)" -gt 0 ]' 
pkill vpnapp; sleep 1; before=$(leaks)
t 'VPN stopped: normal site blocked' '! site www.example.com >/dev/null'
t 'VPN stopped: raw IP blocked' '! site 45.90.9.9 >/dev/null'
ping -c2 -W1 45.90.9.9 >/dev/null 2>&1; dig +time=1 +tries=1 other.com >/dev/null
after=$(leaks); t "VPN stopped: no packet left the Mac (counter $before -> $after)" '[ "$before" = "$after" ]'
t 'plain DNS showed only direct names' '! grep ^udp /run/dns.log | grep -Ev "(vpn.example.com|shop.ir)$" | grep -q "leaktest\|example-ir\|iran-hosted\|other.com"' 
vpn; t 'VPN back: works again by itself' 'until_ok via_vpn'
kill -9 "$(cat "$S/engine.pid")"
t 'engine crash: no direct access' '! site 45.90.9.9 | grep -q $ME'
t 'engine crash: repaired by itself' 'until_ok via_vpn'
pfctl -a com.apple/000.Defense -F rules; t 'firewall wiped by another tool: repaired' 'until_ok "nft list ruleset | grep -q drop"'
pfctl -d; t 'firewall switched off by another tool: repaired' 'until_ok "nft list ruleset | grep -q drop"'
until_ok via_vpn; rm /var/run/com.hamed.Defense.mode; t 'state file deleted: still on' 'until_ok "[ -e /var/run/com.hamed.Defense.mode ]"'
for n in 1 2 3; do pkill vpnapp; sleep 2; vpn; sleep 1; done
t 'VPN app closed three times: never turned off' '[ "$(cat /var/run/com.hamed.Defense.mode)" = On ] && nft list ruleset | grep -q drop && until_ok via_vpn'
# Damaged firewall and a failing change together. This used to turn Defense off.
pkill -f 'sh watch'; pfctl -a com.apple/000.Defense -F rules; touch /run/pf.fail
t 'damaged firewall, failed change: reported, still on' '[ "$(on | tail -1)" = "DEFENSE-ERROR firewall" ] && [ -e "$S/active" ] && [ -e /var/run/com.hamed.Defense.mode ]'
t 'damaged firewall: the app is told' 'until_ok "grep -q Check /var/run/com.hamed.Defense.mode"'; rm /run/pf.fail
t 'damaged firewall: repaired' 'until_ok "grep -q On /var/run/com.hamed.Defense.mode && nft list ruleset | grep -q drop" && until_ok via_vpn'
sleep 1; t 'apply new list while on' '[ "$(LIST=; on | tail -1)" = On ]'
t 'new list is active (.ir now uses VPN)' '[ "$(site shop.ir)" != $ME ]'
t 'only one watcher' '[ "$(pgrep -fc "sh watch")" = 1 ]'
touch /run/pf.fail; t 'failed change while on is reported' '[ "$(on | tail -1)" = "DEFENSE-ERROR firewall" ]'; rm /run/pf.fail
t 'failed change: still no direct access' '! site 45.90.9.9 | grep -q $ME'
kill -9 "$(cat "$S/engine.pid")"; t 'failed change: self-repair still runs' 'until_ok via_vpn'
t 'turn off' '[ "$(R off | tail -1)" = Off ]'
t 'history says what happened' 'grep -q " on (" "$S/history" && grep -q " repaired (" "$S/history" && tail -1 "$S/history" | grep -q " off ("'; tail -3 "$S/history"
t 'off restores everything' clean
t 'normal Internet is back' '[ "$(site www.example.com)" = $ME ]'
touch /run/pf.fail; t 'firewall failure is reported' '[ "$(on | tail -1)" = "DEFENSE-ERROR firewall" ]'; rm /run/pf.fail
t 'firewall failure rolls back' clean
on >/dev/null; pkill -f 'sh watch'; pkill -f Defense/engine; rm -f /var/run/com.hamed.Defense.mode; nft flush table inet pf
t 'after a restart: turn on works' '[ "$(on | tail -1)" = On ]'
pkill -f 'sh watch'; pkill -f Defense/engine; rm -f /var/run/com.hamed.Defense.mode; nft flush table inet pf
t 'after a restart: keep off cleans up' '[ "$(R off | tail -1)" = Off ] && clean'
on >/dev/null; t 'permission cannot be removed while on' '[ "$(R forget | tail -1)" = "DEFENSE-ERROR on" ]'
echo lab2 >/run/bundle/version; bash -p /res/defense-root.sh setup ali /run/bundle >/dev/null
t 'app update while on' '[ "$(cat $P/version)" = lab2 ] && [ "$(on | tail -1)" = On ] && until_ok via_vpn'
R off >/dev/null; t 'remove permission' '[ "$(R forget | tail -1)" = Forgotten ] && [ ! -e $P ] && [ ! -e /etc/sudoers.d/defense ] && ! on 2>/dev/null | grep -q On'
exit $bad
