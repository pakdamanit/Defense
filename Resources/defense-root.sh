#!/bin/bash -p
# Privileged half of Defense. One call performs one complete change:
#   on PORT [ENTRY...] | off | forget     PORT is a local proxy port, or "system" for ExpressVPN
#   setup USER FOLDER   (needs the Mac password; the others do not after this)
# "on" blocks first and stays on even when the VPN is down.
# "on" while Defense is already on applies new settings without opening the firewall.
# "watch" is started by "on" and repairs the tunnel after a crash, network change or VPN change.
#
# Any program of the user can call "on" and "off", so every value is checked here.
set -u
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH LC_ALL=C
umask 022
P=/Library/PrivilegedHelperTools/com.hamed.Defense
SUDOERS=/etc/sudoers.d/defense
S="/Library/Application Support/Defense"
M=/var/run/com.hamed.Defense.mode
B=/var/run/com.hamed.Defense.busy
A=com.apple/000.Defense
TUN=utun233
TUN_DNS=172.30.90.2
# The engine marks its own direct traffic: a source port from this range and one TOS bit
# (engine/defense-mark.patch). Never use "group" or "user" in the firewall instead: PF then looks up
# the owner of the socket while it holds its own lock, and that can lock up the whole Mac.
MARK_PORTS=24576:32767
MARK_TOS=0x10
# The whole Internet except 0.0.0.0/8. That part must stay out: macOS looks up "0.0.0.0" to find the
# default gateway for traffic tied to the real network, and a route covering it makes everything
# the engine sends directly fail with "network is unreachable" (rt_lookup_common in xnu).
# Never 128.0.0.0/1 as one piece: ExpressVPN owns that route, and we would replace and later delete it.
NETS='1.0.0.0/8 2.0.0.0/7 4.0.0.0/6 8.0.0.0/5 16.0.0.0/4 32.0.0.0/3 64.0.0.0/2 128.0.0.0/2 192.0.0.0/2'
VPNIF='' SERVERS='' # only used with ExpressVPN, see find_system
committed=1
protected=0

why=''
fail() { why=$1; echo "DEFENSE-ERROR $1"; exit 1; }

# When two VPN apps change the network all the time, these macOS tools can wait for minutes.
# A tool that runs out of time ends with status 142.
limit() { perl -e 'alarm shift; exec @ARGV; exit 127' "$@"; }
for tool in networksetup scutil dscacheutil ipconfig lsof killall; do eval "$tool() { limit 5 $tool \"\$@\"; }"; done
timer=''
deadline() { # seconds for the whole change. Then "finish" cleans up.
  perl -e 'sleep shift; my $top = shift; kill "TERM", $top; my %kids;
    for (`ps -axo pid=,ppid=`) { my ($p, $q) = split; push @{$kids{$q}}, $p }
    my @all = @{$kids{$top} || []}; for (my $i = 0; $i < @all; $i++) { push @all, @{$kids{$all[$i]} || []} if $all[$i] != $$ }
    kill "TERM", grep { $_ != $$ } @all' "$1" $$ >/dev/null 2>&1 </dev/null &
  timer=$!
}

unlock() { rm -rf "$B"; }
lock_run() {
  local n=0 owner
  until mkdir "$B" 2>/dev/null; do
    owner=$(cat "$B/pid" 2>/dev/null)
    if [ -z "$owner" ] && [ "$n" -gt 6 ]; then rm -rf "$B"; continue; fi
    if [ -n "$owner" ] && ! kill -0 "$owner" 2>/dev/null; then rm -rf "$B"; continue; fi
    n=$((n+1)); [ "$n" -lt 40 ] || fail busy
    sleep 0.5
  done
  echo $$ >"$B/pid"
}

ours() { # pid-file, text that must be in the command line
  local p; p=$(cat "$S/$1" 2>/dev/null)
  case "$p" in ''|*[!0-9]*) return 1;; esac
  ps -p "$p" -o command= 2>/dev/null | grep -Fq "$2"
}
stop_ours() {
  local p n=0
  if ours "$1" "$2"; then
    p=$(cat "$S/$1"); kill "$p" 2>/dev/null
    while ours "$1" "$2" && [ "$n" -lt 20 ]; do sleep 0.1; n=$((n+1)); done
    ours "$1" "$2" && kill -9 "$p" 2>/dev/null
  fi
  rm -f "$S/$1"
}

read_network() { # "quick" asks the slow tools only after a change
  local before="${GW:-}|${IFACE:-}" order
  # Skip interface-scoped entries (flag I). Our half routes are not "default".
  set -- $(netstat -rnf inet 2>/dev/null | awk '$1=="default" && $3 !~ /I/ {print $2, $4; exit}')
  GW=${1:-}; IFACE=${2:-}
  case "$IFACE" in ''|utun*|ppp*|ipsec*) return 1;; esac
  [ "${quick:-0}" = 0 ] || [ "$before" != "$GW|$IFACE" ] || [ -z "${SERVICE:-}" ] || return 0
  UPDNS=$(ipconfig getoption "$IFACE" domain_name_server 2>/dev/null | awk 'NR==1{print $1}')
  case "$UPDNS" in ''|127.*|*[!0-9.]*) UPDNS=$GW;; esac
  case "$UPDNS" in ''|*[!0-9.]*) UPDNS=1.1.1.1;; esac
  SERVICE=''
  order=$(networksetup -listnetworkserviceorder 2>/dev/null); [ $? != 142 ] || return 2
  SERVICE=$(awk -v d="Device: $IFACE)" '
    /^\([0-9*]+\) /{name=substr($0,index($0,") ")+2)} index($0,d){print name; exit}' <<<"$order")
}

socks_hello() { # port -> the two answer bytes in hex
  perl -MIO::Socket::INET -e 'alarm 1; $s = IO::Socket::INET->new(PeerAddr => "127.0.0.1:$ARGV[0]", Timeout => 1) or exit;
    syswrite $s, "\5\1\0"; sysread $s, $b, 2; print unpack "H*", $b' "$1" 2>/dev/null
}
pid_path() { lsof -a -p "$1" -d txt -Fn 2>/dev/null | sed -n 's/^n//p' | head -1; }
# A VPN app may hand its traffic to a second local proxy app, and that one to a third.
# Each of them needs its own way out, so follow the local connections from app to app.
vpn_chain() { # pid of the first app -> paths, first app first
  local listeners queue=$1 seen=" $1 " pid port next
  pid_path "$1"
  listeners=$(lsof -nP -iTCP -sTCP:LISTEN -Fpn 2>/dev/null | awk '/^p/{p=substr($0,2)} /^n/{sub(/.*:/,""); print $0, p}')
  while [ -n "$queue" ]; do
    pid=${queue%% *}; case "$queue" in *' '*) queue=${queue#* };; *) queue='';; esac
    while read -r port next; do
      case "$seen" in *" $next "*) continue;; esac
      # Only real proxies count. A web server on this Mac must not get a way around the VPN.
      case "$(socks_hello "$port")" in 05??) ;; *) continue;; esac
      seen="$seen$next "; queue="${queue:+$queue }$next"
      pid_path "$next"
    done < <(lsof -nP -a -p "$pid" -iTCP -Fn 2>/dev/null | sed -nE 's/^n.*->(127\.0\.0\.1|\[::1\]):([0-9]+)$/\2/p' | sort -u |
      awk 'NR==FNR{want[$1]=1; next} ($1 in want)' - <(printf '%s\n' "$listeners") | sort -u)
  done
}
# ExpressVPN has no local port. It makes its own tunnel and sends the whole Internet there with two routes,
# 0/1 and 128/1. Ours are more specific, so traffic enters the Defense tunnel first and leaves through theirs.
# Its encrypted link goes to one server, for which it adds a host route. Only root can add such a route.
find_system() { # sets UP, KIND, CORES, VPNIF (empty while disconnected) and SERVERS
  local table
  KIND=system; UP=0
  CORES=$(printf '/Applications/ExpressVPN.app/Contents/MacOS/%s\n' ExpressVPN expressvpn-daemon expressvpn-lightway \
    expressvpn-lightway-rs expressvpn-openvpn expressvpn-amneziawg-go expressvpn-ss-local)
  table=$(netstat -rnf inet 2>/dev/null)
  VPNIF=$(awk -v own="$TUN" '$1=="0/1" && $4 ~ /^utun[0-9]+$/ && $4!=own {print $4; exit}' <<<"$table")
  SERVERS=$(awk -v gw="$GW" -v dev="$IFACE" '$2==gw && $4==dev && $3 ~ /H/ && $3 ~ /S/ && $1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ {print $1}' <<<"$table" |
    sort -u | head -20 | paste -sd' ' -)
  [ -z "$VPNIF" ] || UP=1
}
find_vpn() { # sets UP, KIND and CORES (one path per line). Apps seen before stay known while they are closed.
  local p known=''
  [ "$PORT" != system ] || { find_system; return 0; }
  KIND=$(sed -n 1p "$S/vpn" 2>/dev/null)
  case "$KIND" in socks|http) known=$(sed 1d "$S/vpn");; *) KIND=socks;; esac
  p=$(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | head -1)
  UP=0; CORES=${known:-/no-vpn-seen-yet}
  [ -n "$p" ] || return 0
  p=$(vpn_chain "$p" | grep -v '["\\]')
  [ -n "$p" ] || return 0
  UP=1; CORES=$p
  if [ "$(socks_hello "$PORT")" = 0500 ]; then KIND=socks; else KIND=http; fi
  if [ "$(head -1 <<<"$known")" = "$(head -1 <<<"$p")" ]; then CORES=$(printf '%s\n%s\n' "$known" "$p" | awk 'NF && !seen[$0]++'); fi
}

entry_ok() {
  local v=${1#*:} name='^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$' net='^[0-9a-f:.]+/[1-9][0-9]{0,2}$'
  case "$1" in
    suffix:*|exact:*) [ "${#v}" -le 253 ] && [[ $v =~ $name ]];;
    network:*) [ "${#v}" -le 49 ] && [[ $v =~ $net ]];;
    country:IR|local:private) return 0;;
    *) return 1;;
  esac
}
strings() { sed -n "$1" "$LIST" | sed 's/.*/"&"/' | paste -sd, -; } # sed program -> JSON strings
make_config() { # uses LIST PORT KIND CORES IFACE UPDNS VPNIF
  local suffixes names networks core dns='' rules='' sets='' version='' vpn
  core="\"process_path\":[$(sed 's/.*/"&"/' <<<"$CORES" | paste -sd, -)]"
  # ".ir" matches every subdomain and "ir" the name itself, never "example-ir".
  suffixes=$(strings 's/^suffix:/./p'); names=$(strings 's/^suffix://p;s/^exact://p'); networks=$(strings 's/^network://p')
  if [ -n "$names" ]; then
    names="\"domain_suffix\":[$suffixes],\"domain\":[$names]"
    dns=",{$names,\"server\":\"local\"}"; rules="{$names,\"outbound\":\"direct\"},"
  fi
  [ -z "$networks" ] || rules="$rules{\"ip_cidr\":[$networks],\"outbound\":\"direct\"},"
  if grep -q '^local:' "$LIST"; then rules="$rules{\"ip_is_private\":true,\"outbound\":\"direct\"},"; fi
  if grep -q '^country:IR' "$LIST"; then
    rules="$rules{\"rule_set\":[\"iran\"],\"outbound\":\"direct\"},"
    sets=",\"rule_set\":[{\"type\":\"local\",\"tag\":\"iran\",\"format\":\"binary\",\"path\":\"$P/geoip-ir.srs\"}]"
  fi
  [ "$KIND" != socks ] || version=',"version":"5"'
  vpn="\"type\":\"$KIND\",\"tag\":\"vpn\",\"server\":\"127.0.0.1\",\"server_port\":$PORT$version"
  # While ExpressVPN is disconnected the name fits no interface, so nothing can leave.
  [ "$KIND" != system ] || vpn="\"type\":\"direct\",\"tag\":\"vpn\",\"bind_interface\":\"${VPNIF:-no-vpn}\""
  # The VPN app's own connection leaves directly. Otherwise it would loop back into itself.
  # Browsers fall back from QUIC to HTTPS at once. Local HTTP proxies cannot carry UDP.
  cat <<J
{"log":{"level":"warn","timestamp":true},
"dns":{"servers":[{"type":"https","tag":"remote","server":"1.1.1.1","detour":"vpn"},{"type":"udp","tag":"local","server":"$UPDNS","detour":"direct"}],
 "rules":[{$core,"server":"local"}$dns],"final":"remote","strategy":"ipv4_only"},
"inbounds":[{"type":"tun","tag":"tun","interface_name":"$TUN","address":["172.30.90.1/30"],"mtu":4064,"auto_route":false,"stack":"gvisor"}],
"outbounds":[{$vpn},{"type":"direct","tag":"direct","bind_interface":"$IFACE"}],
"route":{"rules":[
 {$core,"ip_cidr":["172.30.90.0/30"],"port":53,"action":"hijack-dns"},
 {$core,"outbound":"direct"},
 {"port":53,"action":"hijack-dns"},
 {"action":"sniff"},
 $rules
 {"network":"udp","port":443,"action":"reject"}],
 "final":"vpn","default_domain_resolver":"local"$sets}}
J
}
render() { # LIST
  local LIST=$1
  make_config >"$S/config.new" && "$P/engine" check -c "$S/config.new" >>"$S/engine.log" 2>&1 && mv "$S/config.new" "$S/config.json"
}

tunnel_up() { ifconfig "$TUN" 2>/dev/null | grep -q 'inet 172\.30\.90\.1'; }
start_engine() {
  local n=0
  : >"$S/engine.log"
  perl -MPOSIX -e 'POSIX::setsid(); $SIG{HUP} = "IGNORE"; exec @ARGV; exit 127' \
    "$P/engine" run -c "$S/config.json" >>"$S/engine.log" 2>&1 </dev/null &
  echo $! >"$S/engine.pid"
  until tunnel_up; do
    n=$((n+1)); [ "$n" -lt 60 ] || return 1
    ours engine.pid "$P/engine" || [ "$n" -lt 5 ] || return 1
    sleep 0.1
  done
}
way_to() { route -n get "$@" 2>/dev/null | awk '$1=="interface:"{print $2}'; }
drop_scoped() {
  local dev net
  dev=$(cat "$S/scoped" 2>/dev/null)
  [ -n "$dev" ] || return 0
  for net in 0.0.0.0/1 128.0.0.0/1; do route -n delete -ifscope "$dev" -inet -net "$net" >/dev/null 2>&1; done
  rm -f "$S/scoped"
}
add_routes() {
  # These routes leave the original default route untouched.
  # macOS drops them with the interface if the engine dies.
  local net
  for net in $NETS; do
    route -n add -inet -net "$net" -interface "$TUN" >/dev/null 2>&1 ||
      route -n change -inet -net "$net" -interface "$TUN" >/dev/null 2>&1
  done
  # ExpressVPN's 0/1 covers 0.0.0.0 (see NETS). These two only count for traffic tied to the real network.
  drop_scoped
  if [ "$KIND" = system ]; then
    echo "$IFACE" >"$S/scoped"
    for net in 0.0.0.0/1 128.0.0.0/1; do route -n add -ifscope "$IFACE" -inet -net "$net" "$GW" >/dev/null 2>&1; done
  fi
  # Normal traffic must enter the tunnel, and the engine must still reach the real network.
  [ "$(way_to 1.1.1.1)" = "$TUN" ] && [ "$(way_to -ifscope "$IFACE" 1.1.1.1)" = "$IFACE" ]
}

flush_dns() { dscacheutil -flushcache 2>/dev/null; killall -HUP mDNSResponder 2>/dev/null; return 0; }
set_dns() {
  local old
  [ -n "$SERVICE" ] || return 1
  if [ -f "$S/dns.saved" ] && [ "$(head -1 "$S/dns.saved")" != "$SERVICE" ]; then restore_dns || return 1; fi
  if [ ! -f "$S/dns.saved" ]; then
    old=$(networksetup -getdnsservers "$SERVICE" 2>/dev/null); [ $? != 142 ] || return 1 # never save a guess
    old=$(grep -E '^[0-9A-Fa-f:.]+$' <<<"$old" | grep -Fxv "$TUN_DNS")
    { echo "$SERVICE"; echo "${old:-empty}"; } >"$S/dns.saved.new" && mv "$S/dns.saved.new" "$S/dns.saved" || return 1
  fi
  # The original servers stay as fallback, so a reboot cannot leave the Mac without DNS.
  old=$(sed 1d "$S/dns.saved" | grep -v '^empty$')
  networksetup -setdnsservers "$SERVICE" "$TUN_DNS" ${old:-$UPDNS} >/dev/null 2>&1 || return 1
  flush_dns
}
restore_dns() {
  local svc now
  [ -f "$S/dns.saved" ] || return 0
  svc=$(head -1 "$S/dns.saved")
  # Leave DNS alone if somebody replaced our setting in the meantime.
  now=$(networksetup -getdnsservers "$svc" 2>/dev/null); [ $? != 142 ] || return 1
  if grep -Fxq "$TUN_DNS" <<<"$now"; then
    networksetup -setdnsservers "$svc" $(sed 1d "$S/dns.saved") >/dev/null 2>&1 || return 1
  fi
  rm -f "$S/dns.saved"
  flush_dns
}

policy() {
  echo 'pass out quick on lo0 all no state'
    # Stateless on purpose: connections that already exist keep working after a reload.
    echo "pass out quick on $TUN all no state"
    [ -z "$VPNIF" ] || echo "pass out quick on $VPNIF inet all no state"
    [ -z "$SERVERS" ] || echo "pass out quick on $IFACE inet from any to { $SERVERS } no state"
    echo "pass out quick on $IFACE inet proto udp from any port $MARK_PORTS to any tos $MARK_TOS no state"
    echo "pass out quick on $IFACE inet proto tcp from any port $MARK_PORTS to any flags any tos $MARK_TOS no state"
    # macOS sends keepalives without the TOS bit. A new connection (SYN) always needs it.
    echo "pass out quick on $IFACE inet proto tcp from any port $MARK_PORTS to any flags /S no state"
    echo "pass out quick on $IFACE inet proto udp from any port 68 to any port 67 no state"
    if grep -q '^local:' "$S/list"; then
      echo "block drop out quick on $IFACE proto { tcp udp } from any to any port { 53 853 }"
      echo "pass out quick on $IFACE inet from any to { 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 224.0.0.0/4 } no state"
      echo "pass out quick on { awdl0 llw0 } all no state"
    fi
  # An instant refusal lets apps fall back from IPv6 to IPv4 without waiting.
  echo 'block return out quick inet6 all'
  echo 'block drop out quick all label "Defense"'
}
pf_check() {
  pfctl -si 2>/dev/null | grep -q '^Status: Enabled' || return 1
  pfctl -sr 2>/dev/null | grep -Eq '^anchor "com\.apple/\*" all' || return 1
  pfctl -a com.apple -s Anchors 2>/dev/null | awk 'NF{print $1; exit}' | grep -Eq '^(com\.apple/)?000\.Defense$' || return 1
  pfctl -a "$A" -sr 2>/dev/null | grep -Eq '^block drop out quick all label "Defense"'
}
pf_on() {
  local ref
  policy >"$S/policy.pf"
  pfctl -n -a "$A" -f "$S/policy.pf" >/dev/null 2>&1 || return 1
  # Another tool may have switched the whole firewall off. Our old token is worth nothing then.
  pfctl -si 2>/dev/null | grep -q '^Status: Enabled' || rm -f "$S/pf.token"
  if [ ! -f "$S/pf.token" ]; then
    ref=$(pfctl -E 2>&1 | awk '/Token/{print $NF; exit}')
    case "$ref" in ''|*[!0-9]*) return 1;; esac
    echo "$ref" >"$S/pf.token"
  fi
  pfctl -a "$A" -f "$S/policy.pf" >/dev/null 2>&1 && pf_check || return 1
  pfctl -F states >/dev/null 2>&1
  return 0
}
pf_off() {
  local ref
  pfctl -a "$A" -F rules >/dev/null 2>&1
  [ -z "$(pfctl -a "$A" -sr 2>/dev/null)" ] || return 1
  if [ -f "$S/pf.token" ]; then
    ref=$(cat "$S/pf.token")
    # A token does not survive a reboot. A failed release is harmless here.
    pfctl -X "$ref" >/dev/null 2>&1
    rm -f "$S/pf.token"
  fi
  return 0
}

note() { # keeps the last changes and which program asked, to explain a surprise later
  local p=$PPID name=''
  while [ "${p:-0}" -gt 1 ]; do
    name=$(ps -p "$p" -o comm= 2>/dev/null)
    case "${name##*/}" in sudo|sh|bash) p=$(ps -p "$p" -o ppid= 2>/dev/null | tr -d ' ');; *) break;; esac
  done
  { tail -199 "$S/history" 2>/dev/null; echo "$(date '+%Y-%m-%d %H:%M:%S') $1 (${name##*/})"; } >"$S/history.new" && mv "$S/history.new" "$S/history"
}
mark() { echo "$1" >"$M.new" && chmod 644 "$M.new" && mv "$M.new" "$M"; }
teardown() {
  local bad=0 net
  pf_off || bad=1
  restore_dns || bad=1
  stop_ours engine.pid "$P/engine"
  for net in $NETS; do route -n delete -inet -net "$net" -interface "$TUN" >/dev/null 2>&1; done
  drop_scoped
  if [ "$bad" = 0 ]; then rm -f "$M" "$S/active"; else mark Check; fi
  return "$bad"
}
bring_up() {
  render "$S/list" || return 1
  stop_ours engine.pid "$P/engine"
  start_engine && add_routes && use_dns
}
start_watch() {
  perl -MPOSIX -e 'POSIX::setsid(); $SIG{HUP} = "IGNORE"; exec @ARGV' /bin/bash -p "$P/defense-root.sh" watch >/dev/null 2>&1 </dev/null &
  echo $! >"$S/watch.pid"
}
finish() {
  local code=$?
  trap - EXIT; trap '' INT TERM HUP
  [ -z "$timer" ] || kill "$timer" 2>/dev/null
  [ "$code" = 0 ] || note "failed: ${why:-stopped}"
  if [ "$committed" = 0 ]; then teardown
  elif [ "$protected" = 1 ]; then start_watch; fi # also after a failed change
  unlock
  exit "$code"
}

save_active() {
  printf '%s\n%s\n%s\n%s\n' "$PORT" "$IFACE|$SERVICE" "$KIND" "$CORES" >"$S/active"
  save_link
  [ "$UP" = 0 ] || [ "$KIND" = system ] || printf '%s\n%s\n' "$KIND" "$CORES" >"$S/vpn"
}
save_link() { echo "$VPNIF|$SERVERS" >"$S/link"; }
# ExpressVPN connects again when it sees a change of the network settings. So with it, change them only
# when the name server in use is on the local network. Every other one is reached through our tunnel,
# and the engine answers in its place.
use_dns() {
  local first
  [ "$KIND" = system ] || { set_dns; return; }
  first=$(scutil --dns 2>/dev/null | awk '$1=="nameserver[0]" {print $3; exit}')
  if [ -n "$first" ]; then case "$(way_to "$first")" in "$TUN"|"${VPNIF:-$TUN}") return 0;; esac; fi
  # ExpressVPN may have put back an older setting than ours. The same value again would change nothing.
  [ ! -f "$S/dns.saved" ] || networksetup -setdnsservers "$SERVICE" empty >/dev/null 2>&1
  set_dns
}

# Prints a line when a route was added or removed, at most four per second. Ends together with "watch".
route_changes() {
  exec perl -e '$| = 1; my $w = shift; my $p = open(my $f, "-|", "route", "-n", "monitor") or exit;
    $SIG{PIPE} = $SIG{TERM} = sub { kill 15, $p; exit };
    while (kill 0, $w) {
      my $r = ""; vec($r, fileno $f, 1) = 1; next unless select($r, undef, undef, 2) > 0;
      sysread($f, my $b, 65536) or last;
      if ($b =~ /^RTM_(ADD|DELETE)/m) { print "x\n"; select(undef, undef, undef, 0.25) }
    } kill 15, $p' $$
}
link_changed() { [ "$VPNIF|$SERVERS" != "$(cat "$S/link" 2>/dev/null)" ]; }
# The engine finds the same name again by itself. Only another name needs a restart of our tunnel,
# which is one more network change that ExpressVPN notices.
new_tunnel() { [ -n "$VPNIF" ] && ! grep -q "\"bind_interface\":\"$VPNIF\"" "$S/config.json"; }
update_link() { # disconnected, or a new server: only the firewall changes
  lock_run
  if [ -f "$S/active" ] && pf_on; then save_link; fi
  unlock
}

watch() {
  local tick=0 dead old was=0 away=0 quick last=$SECONDS began event
  PORT=$(sed -n 1p "$S/active" 2>/dev/null)
  [ "$PORT" != system ] || exec 3< <(route_changes)
  while :; do
    began=$SECONDS; event=0
    if [ "$PORT" != system ]; then sleep 2
    elif read -r -t 2 <&3; then event=1
    elif [ "$SECONDS" = "$began" ]; then sleep 2; fi # nobody reports changes any more
    [ -f "$S/active" ] || exit 0
    # ExpressVPN gives up soon when it cannot reach a new server, so open the firewall for it at once.
    if [ "$event" = 1 ] && [ -n "${GW:-}" ] && [ $((SECONDS-last)) -lt 3 ]; then
      find_system
      link_changed || continue
      new_tunnel || { update_link; continue; }
    fi
    last=$SECONDS
    PORT=$(sed -n 1p "$S/active"); old=$(sed -n '3,$p' "$S/active")
    tick=$((tick+1)); dead=0
    quick=1; [ $((tick%5)) != 0 ] || quick=0
    read_network || continue
    if ! ours engine.pid "$P/engine" || ! tunnel_up; then dead=1; fi
    # Look often at the start and while the VPN app is closed, and rarely while it runs.
    if [ "$PORT" = system ] || [ "$was" = 0 ] || [ "$tick" -le 10 ] || [ $((tick%5)) = 0 ]; then
      find_vpn; was=$UP
      [ "$UP" = 0 ] || [ "$KIND"$'\n'"$CORES" = "$old" ] || dead=1
    fi
    if [ $((tick%5)) = 0 ]; then
      pf_check >/dev/null || dead=1 # another tool may have changed the firewall
      [ "$(wc -c <"$S/engine.log")" -lt 5000000 ] || : >"$S/engine.log"
    fi
    [ -f "$M" ] || mark On
    if [ "$PORT" = system ] && [ "$dead" = 0 ]; then
      if new_tunnel; then dead=1 # connected again, maybe under another name
      elif link_changed; then update_link; fi
      # Leave the network settings alone for a while, so ExpressVPN can connect again undisturbed.
      if [ -n "$VPNIF" ]; then away=0; else away=$((away+1)); [ $((away%5)) != 0 ] || use_dns; fi
    fi
    [ "$dead" = 1 ] || [ "$IFACE|$SERVICE" != "$(sed -n 2p "$S/active")" ] || continue
    lock_run
    # PF keeps blocking direct traffic during the repair.
    if [ -f "$S/active" ]; then
      find_vpn
      # The firewall comes first, so a tunnel that cannot start never leaves the way open.
      pf_on; if bring_up; then save_active; fi
      if pf_check; then mark On; note repaired; else mark Check; note 'repair failed'; fi
    fi
    unlock
  done
}

setup() { # USER FOLDER
  local user=$1 from=$2 f
  # Through sudo this would let any program install its own engine as root.
  [ -z "${SUDO_USER:-}" ] || fail usage
  [[ $user =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] && id -u "$user" >/dev/null 2>&1 || fail setup
  grep -Eq '^[#@]includedir (/private)?/etc/sudoers\.d' /etc/sudoers || fail setup
  mkdir -p "$P" && chown root:0 "$P" && chmod 755 "$P" || fail setup
  for f in sing-box:engine geoip-ir.srs:geoip-ir.srs defense-root.sh:defense-root.sh; do
    cp "$from/${f%%:*}" "$P/new" && chown root:0 "$P/new" && chmod 755 "$P/new" && mv -f "$P/new" "$P/${f#*:}" || fail setup
  done
  # Only these three commands, only for this user. Checked before use, because a bad file breaks sudo.
  f="$P/defense-root.sh"
  echo "$user ALL=(root) NOPASSWD: $f on *, $f off, $f forget" >"$P/sudoers"
  chmod 440 "$P/sudoers" && visudo -cf "$P/sudoers" >/dev/null 2>&1 || fail setup
  mkdir -p "${SUDOERS%/*}" && mv -f "$P/sudoers" "$SUDOERS" || fail setup
  # Written last: the app takes this file as proof that everything above is in place.
  cp "$from/version" "$P/new" && chmod 644 "$P/new" && mv -f "$P/new" "$P/version" || fail setup
}

case "${1:-}" in
on)
  PORT=${2:-}
  [ "$PORT" = system ] || { [[ $PORT =~ ^[1-9][0-9]{0,4}$ ]] && [ "$PORT" -le 65535 ]; } || fail port
  shift 2
  for entry in "$@"; do entry_ok "$entry" || fail list; done
  [ -x "$P/engine" ] || fail setup
  mkdir -p "$S"; chown root:0 "$S"; chmod 755 "$S"
  stop_ours watch.pid defense-root.sh
  lock_run; trap finish EXIT; trap 'fail timeout' TERM; trap 'exit 1' INT HUP
  deadline 30
  if [ -f "$S/active" ] && [ -f "$M" ]; then
    # Already on, so only "off" may open the firewall, even if another tool damaged it. Repair it below.
    protected=1
  else
    teardown || fail cleanup
    committed=0
  fi
  read_network; case "$?$SERVICE" in 2*) fail timeout;; 0?*) ;; *) fail network;; esac
  find_vpn
  if [ "$#" = 0 ]; then : >"$S/list.new"; else printf '%s\n' "$@" >"$S/list.new"; fi
  render "$S/list.new" || fail config
  mv "$S/list.new" "$S/list"
  # Block first, then build the tunnel. A closed VPN is not an error: traffic just waits for it.
  pf_on || fail firewall
  stop_ours engine.pid "$P/engine"
  ifconfig "$TUN" >/dev/null 2>&1 && fail interface
  start_engine || fail engine
  add_routes || fail route
  use_dns || fail dns
  save_active; mark On; committed=1; protected=1; note on
  echo On
  ;;
off)
  stop_ours watch.pid defense-root.sh
  lock_run; trap finish EXIT
  [ ! -d "$S" ] || note off
  teardown || fail cleanup
  echo Off
  ;;
setup) setup "${2:-}" "${3:-}"; echo Ready;;
forget) # take the permission back
  [ ! -f "$S/active" ] && [ ! -f "$M" ] || fail on
  rm -f "$SUDOERS"; rm -rf "$P" "$S"
  echo Forgotten
  ;;
watch) watch;;
*) fail usage;;
esac
