#!/bin/bash
PKG="${PKG:-$(cd "$(dirname "$0")/../package" && pwd)}"
# Tests: the other Baytaar routers of a network (node.sh place_routers): recorded on join / "here", never in the
# sign-in list or the device list sent to the website, always let through the sign-in.
T=$(cd "$(dirname "$0")" && pwd)
W=$T/peers_work; [ -d "$W" ] && find "$W" -mindepth 1 -delete; mkdir -p "$W/bin" "$W/ifaces" "$W/run"
export W
pass=0; fail=0
ok() { if [ "$1" = "$2" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: $3 (got '$1', want '$2')"; fi; }

cat > "$W/bin/uci" <<'EOF'
#!/bin/bash
[ "$1" = "-q" ] && shift
case "$1" in get) v=$(awk -v k="$2=" 'index($0,k)==1' "$W/uci.txt" 2>/dev/null | tail -n1); [ -n "$v" ] || exit 1; echo "${v#*=}" ;; esac
EOF
cat > "$W/bin/ubus" <<'EOF'
#!/bin/bash
i=${2#network.interface.}; [ -f "$W/ifaces/$i.json" ] && cat "$W/ifaces/$i.json" || exit 4
EOF
# ip neigh show <addr>: the MAC from $W/neigh ("addr mac" lines)
cat > "$W/bin/ip" <<'EOF'
#!/bin/bash
[ "$1 $2" = "neigh show" ] || exit 0
m=$(awk -v a="$3" '$1 == a { print $2 }' "$W/neigh" 2>/dev/null)
[ -n "$m" ] && echo "$3 dev br-lan lladdr $m REACHABLE"
EOF
cat > "$W/bin/curl" <<'EOF'
#!/bin/bash
url=""; data=""
while [ $# -gt 0 ]; do case "$1" in -d) data="$2"; shift ;; -m|-H) shift ;; -*) ;; *) url="$1" ;; esac; shift; done
echo "curl $url $data" >> "$W/actions"
cat "$W/answer" 2>/dev/null
EOF
cat > "$W/bin/jsonfilter" <<EOF
#!/bin/bash
python -I "$T/jsonfilter.py" "\$@"
EOF
printf '#!/bin/bash\necho "$*" >> "$W/log.txt"\n' > "$W/bin/logger"
chmod +x "$W/bin/"*
export PATH="$W/bin:$PATH"

MW_RUN=$W/run
log() { logger -t mwadmin "$*"; }
jstr() { printf '"%s":"%s"' "$1" "$2"; }
jnum() { printf '"%s":%s' "$1" "${2:-null}"; }
jbool() { [ "$2" = 1 ] && printf '"%s":true' "$1" || printf '"%s":false' "$1"; }
json_ok() { printf '{"ok":true,%s}\n' "$1"; }
json_error() { printf '{"ok":false,"error":"%s"}\n' "$1"; }
bodyval() { printf '%s' "$BODY" | python -I -c 'import json,sys; print(json.load(sys.stdin).get(sys.argv[1],""))' "$1" 2>/dev/null; }

# --- node.sh: the place_routers section (paths pointed at the test folder) ---
sed -n '/^# ---- the other Baytaar routers of this network/,/^# ---- the new node/p' "$PKG/lib/node.sh" \
  | sed "s#/etc/mwadmin/mode#$W/mode#g; s#sh /usr/lib/mwadmin/guest.sh apply#echo guest-apply >> $W/actions#g" > "$W/n.sh"
NODE_PEERS=$W/place_routers
. "$W/n.sh"
type node_peer_tick >/dev/null 2>&1; ok $? 0 "peer functions extracted"

node_peer_note "AA:BB:CC:00:00:01" 192.168.20.73 "Baytaar-Router-2" node; ok $? 0 "new router: 0"
ok "$(cat "$W/place_routers")" "$(printf 'aa:bb:cc:00:00:01\t192.168.20.73\tBaytaar-Router-2\tnode')" "line written, MAC in lower case"
node_peer_note aa:bb:cc:00:00:01 192.168.20.73 "Baytaar-Router-2" node; ok $? 1 "same again: 1"
node_peer_note aa:bb:cc:00:00:01 192.168.20.74 "Router-2" node; ok $? 1 "changed: 1"
ok "$(wc -l < "$W/place_routers" | tr -d ' ')" 1 "still one line"
ok "$(cut -f2,3 "$W/place_routers")" "$(printf '192.168.20.74\tRouter-2')" "line updated"
node_peer_note "" 1.2.3.4 x node; ok $? 2 "no MAC: 2"
node_peer_note "zz:zz" 1.2.3.4 x node; ok $? 2 "bad MAC: 2"
node_peer_note aa:bb:cc:00:00:02 1.2.3.5 'a"b	c' node
ok "$(grep 00:02 "$W/place_routers" | cut -f3)" "abc" "quotes and tabs dropped from the name"
ok "$(node_peer_macs | wc -l | tr -d ' ')" 2 "two MACs listed"
rm -f "$W/place_routers"

# POST /mesh/here from a node
printf '192.168.20.73 aa:bb:cc:00:00:01\n' > "$W/neigh"; echo "system.@system[0].hostname=Baytaar-Router-1" > "$W/uci.txt"
rm -f "$W/actions"; BODY='{"name":"Baytaar-Router-2"}'
out=$(node_here 192.168.20.73); sleep 0.3
ok "$(printf '%s' "$out" | jsonfilter -e '@.name')" "Baytaar-Router-1" "here: answers with this router's name"
ok "$(cut -f1,4 "$W/place_routers")" "$(printf 'aa:bb:cc:00:00:01\tnode')" "here: recorded as a node"
ok "$(grep -c guest-apply "$W/actions")" 1 "here: sign-in rules rebuilt for the new router"
rm -f "$W/actions"; node_here 192.168.20.73 >/dev/null; sleep 0.3
[ -f "$W/actions" ]; ok $? 1 "here again: nothing rebuilt"
out=$(node_here 192.168.20.99)
ok "$(printf '%s' "$out" | jsonfilter -e '@.ok')" "false" "here from an unknown address: refused"

# node_peer_tick on a node
rm -f "$W/place_routers" "$W/actions"
echo router > "$W/mode"
node_peer_tick; [ -f "$W/actions" ]; ok $? 1 "tick: not a node, nothing sent"
echo node > "$W/mode"
echo '{"up":true,"route":[{"target":"0.0.0.0","nexthop":"192.168.20.1"}]}' > "$W/ifaces/lan.json"
printf '192.168.20.1 aa:bb:cc:00:00:99\n' > "$W/neigh"
echo "system.@system[0].hostname=Baytaar-Router-2" > "$W/uci.txt"
echo '{"ok":true,"name":"Baytaar-Router-1"}' > "$W/answer"
node_peer_tick; sleep 0.3
grep -q 'curl http://192.168.20.1/cgi-bin/mwadmin/mesh/here {"name":"Baytaar-Router-2"}' "$W/actions"; ok $? 0 "tick: tells the router above"
ok "$(cat "$W/place_routers")" "$(printf 'aa:bb:cc:00:00:99\t192.168.20.1\tBaytaar-Router-1\tup')" "tick: remembers the router above"
rm -f "$W/actions"; node_peer_tick
[ -f "$W/actions" ]; ok $? 1 "tick: not again within 10 minutes"
rm -f "$W/place_routers" "$W/run/peer_tick"; echo '<html>not baytaar</html>' > "$W/answer"
node_peer_tick; [ -f "$W/place_routers" ]; ok $? 1 "tick: not a Baytaar router above, nothing remembered"

# --- guest.sh: other routers are not in the sign-in list ---
G_FILE=$W/guests
printf 'aa:bb:cc:00:00:01\t\t100\tBaytaar-Router-2\nde:ad:00:00:00:01\t0300\t200\tAli phone\n' > "$G_FILE"
printf 'aa:bb:cc:00:00:01\t192.168.20.73\tBaytaar-Router-2\tnode\n' > "$W/place_routers"
printf 'IP address HW type Flags HW address Mask Device\n192.168.20.73 0x1 0x2 aa:bb:cc:00:00:01 * br-lan\n192.168.20.50 0x1 0x2 de:ad:00:00:00:01 * br-lan\n192.168.20.60 0x1 0x2 de:ad:00:00:00:02 * br-lan\n' > "$W/arp"
: > "$W/leases"
mw_active_macs() { printf 'aa:bb:cc:00:00:01\nde:ad:00:00:00:01\nde:ad:00:00:00:02\n'; }
guest_ensure() { :; }; guest_enabled() { return 0; }; guest_paused_until() { echo 0; }
sed -n '/^api_guests_get() {/,/^}/p' "$PKG/lib/guest.sh" \
  | sed "s#/etc/mwadmin/place_routers#$W/place_routers#g; s#/tmp/dhcp.leases#$W/leases#g; s#/proc/net/arp#$W/arp#g" > "$W/g.sh"
. "$W/g.sh"
out=$(api_guests_get)
printf '%s' "$out" | python -I -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null; ok $? 0 "sign-in list is valid JSON"
names() { python -I -c 'import json,sys; print("".join(g[sys.argv[2]] + "," for g in json.load(sys.stdin)[sys.argv[1]]))' "$1" "$2"; }
ok "$(printf '%s' "$out" | names guests name)" "Ali phone," "sign-in list: the router left out"
ok "$(printf '%s' "$out" | names waiting mac)" "de:ad:00:00:00:02," "waiting: only the real device"
: > "$W/place_routers"
out=$(api_guests_get)
ok "$(printf '%s' "$out" | names guests name)" "Ali phone,Baytaar-Router-2," "no routers known: listed as before"

# --- events.sh: other routers are not in the device list sent to the website ---
printf 'aa:bb:cc:00:00:01\t192.168.20.73\tBaytaar-Router-2\tnode\n' > "$W/place_routers"
sed -n '/^ev_devices_json() {/,/^}/p' "$PKG/lib/events.sh" \
  | sed "s#/etc/mwadmin/place_routers#$W/place_routers#g; s#/etc/mwadmin/guests#$G_FILE#g; s#/tmp/dhcp.leases#$W/leases#g; s#/proc/net/arp#$W/arp#g" > "$W/e.sh"
. "$W/e.sh"
out=$(ev_devices_json)
printf '%s' "$out" | python -I -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null; ok $? 0 "device list is valid JSON"
ok "$(printf '%s' "$out" | python -I -c 'import json,sys; print(",".join(sorted(d[0] for d in json.load(sys.stdin))))')" "de:ad:00:00:00:01,de:ad:00:00:00:02" "device list: the router left out"

# --- guest.sh firewall: the routers always get through ---
grep -q 'cut -f1 /etc/mwadmin/place_routers' "$PKG/lib/guest.sh"; ok $? 0 "sign-in firewall lets the routers through"
grep -q 'node_peer_tick' "$PKG/lib/nodewatch.sh"; ok $? 0 "nodes report in every minute (10-minute limit inside)"
grep -q 'node_peer_note "$(node_mac_of "$2")"' "$PKG/lib/node.sh"; ok $? 0 "a joining node is recorded"
grep -q '/mesh/here:POST' "$PKG/lib/node.sh"; ok $? 0 "/mesh/here answered without a password, LAN only"

# --- site.sh: a node with a working link to the router above has internet ---
grep -q 'up_ok=1' "$PKG/lib/site.sh"; ok $? 0 "site report: node internet from its link"
grep -q 'jstr lan_mac' "$PKG/lib/site.sh"; ok $? 0 "site report: mode, lan, lan_mac, upstream, link"

for f in node.sh guest.sh events.sh site.sh nodewatch.sh; do sh -n "$PKG/lib/$f"; ok $? 0 "syntax $f"; done
echo "PASS $pass FAIL $fail"
