#!/bin/bash
# Bugs we found and fixed stay fixed. Every bug fixed in the router software gets a check here (or in the test file
# of its own area), and run_all.sh runs it before every build: build_fw.py refuses to build when one fails.
# Each check names the date and what went wrong, so a failure says which old bug came back.
PKG="${PKG:-$(cd "$(dirname "$0")/../package" && pwd)}"
T=$(cd "$(dirname "$0")" && pwd)
LIB=$PKG/lib
W=$T/regress_work; [ -n "$T" ] && [ -d "$W" ] && find "$W" -mindepth 1 -delete; mkdir -p "$W/bin" "$W/run" "$W/state" "$W/net/br-lan" "$W/net/phy0-ap0"
export W
P=0; F=0
ok()  { echo "PASS $1"; P=$((P + 1)); }
bad() { echo "FAIL $1"; F=$((F + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (wanted '$3', got '$2')"; fi; }

# ---- stubs: uci from a key=value file (exact keys, so @main[0] works), ip / hexdump / iwinfo from files
cat > "$W/bin/uci" <<'EOF'
#!/bin/bash
[ "$1" = "-q" ] && shift
f=$W/uci.txt; touch "$f"
case "$1" in
  get)  awk -v k="$2" 'index($0, k "=") == 1 { v = substr($0, length(k) + 2) } END { if (v == "") exit 1; print v }' "$f" ;;
  show) awk -v k="$2" 'index($0, k ".") == 1 || index($0, k "=") == 1' "$f" ;;
esac
EOF
cat > "$W/bin/ip" <<'EOF'
#!/bin/bash
# ip -4 neigh show dev X: $W/neigh_X, else $W/neigh
d=""; while [ $# -gt 0 ]; do [ "$1" = dev ] && d=$2; shift; done
if [ -n "$d" ] && [ -f "$W/neigh_$d" ]; then cat "$W/neigh_$d"; else cat "$W/neigh" 2>/dev/null; fi
EOF
printf '#!/bin/bash\ncat "$W/brforward" 2>/dev/null\n' > "$W/bin/hexdump"
printf '#!/bin/bash\n[ "$2" = assoclist ] && cat "$W/assoc_$1" 2>/dev/null\n' > "$W/bin/iwinfo"
printf '#!/bin/bash\necho "$*" >> "$W/log.txt"\n' > "$W/bin/logger"
chmod +x "$W/bin/"*
export PATH="$W/bin:$PATH"

# the functions under test, cut out of the real files, with router paths made local
fn() {   # fn FILE NAME: the shell function NAME() { ... } from FILE
    awk -v n="$2" '$0 ~ "^" n "\\(\\) *\\{" { on = 1 } on { print } on && /^}/ { exit }' "$1"
}
{
    echo 'uget() { uci -q get "$1"; }'
    echo 'uget_d() { local v; v=$(uci -q get "$1") && [ -n "$v" ] && echo "$v" || echo "$2"; }'
    echo 'jstr() { printf '"'"'"%s":"%s"'"'"' "$1" "$2"; }'
    echo 'jbool() { [ "$2" = 1 ] && printf '"'"'"%s":true'"'"' "$1" || printf '"'"'"%s":false'"'"' "$1"; }'
    echo 'jnum() { printf '"'"'"%s":%s'"'"' "$1" "${2:-0}"; }'
    echo 'nlbw_snapshot() { :; }'
    echo 'nlbw_bytes_for_mac() { echo "0 0"; }'
    echo "MW_RUN=$W/run; MW_STATE=$W/state"
    fn "$LIB/common.sh" mw_active_macs
    for f in api_devices devices_emit node_ip_for_mac api_nodes_get port_devices_json; do fn "$LIB/api.sh" "$f"; done
} | sed -e "s#/tmp/dhcp.leases#$W/leases#g" -e "s#/proc/net/arp#$W/arp#g" -e "s#/sys/class/net#$W/net#g" > "$W/lib.sh"

json() { python -c "import sys, json; d = json.load(sys.stdin); print($1)"; }

# ============================================================================================================
# Dec 2 2026: "online" meant "has an address lease or any ARP entry". Leases last 12 hours and STALE ARP entries
# linger, so every device that had been home that day showed online (Devices page, Access points page, website).
# Online must mean really on the network now: a live neighbour entry, bridge traffic, or on this router's Wi-Fi.
# ============================================================================================================
cat > "$W/uci.txt" <<'EOF'
dhcp.h1=host
dhcp.h1.name=router-2
dhcp.h1.mac=AA:00:00:00:00:03
dhcp.h1.ip=192.168.20.73
mwadmin.n1=node
mwadmin.n1.name=Router-2
mwadmin.n1.mac=AA:00:00:00:00:03
mwadmin.n2=node
mwadmin.n2.name=Old AP
mwadmin.n2.mac=aa:00:00:00:00:04
mwadmin.n3=node
mwadmin.n3.name=Desk AP
mwadmin.n3.mac=aa:00:00:00:00:02
EOF
cat > "$W/leases" <<'EOF'
1 aa:00:00:00:00:01 192.168.20.11 phone *
1 aa:00:00:00:00:02 192.168.20.12 desktop *
1 aa:00:00:00:00:06 192.168.20.16 laptop *
EOF
cat > "$W/neigh" <<'EOF'
192.168.20.11 lladdr aa:00:00:00:00:01 REACHABLE
192.168.20.12 lladdr aa:00:00:00:00:02 STALE
192.168.20.14 lladdr aa:00:00:00:00:04 STALE
192.168.20.15 lladdr aa:00:00:00:00:05 DELAY
EOF
cat > "$W/arp" <<'EOF'
IP address       HW type     Flags       HW address            Mask     Device
192.168.20.12    0x1         0x2         aa:00:00:00:00:02     *        br-lan
192.168.20.14    0x1         0x2         aa:00:00:00:00:04     *        br-lan
192.168.20.15    0x1         0x2         aa:00:00:00:00:05     *        br-lan
EOF
# bridge table: router-2 sent traffic (not local); the bridge's own address is local and is not a device
cat > "$W/brforward" <<'EOF'
aa 00 00 00 00 03 01 00 00 00 00 00 00 00 00 00
aa 00 00 00 00 09 01 01 00 00 00 00 00 00 00 00
EOF
echo "AA:00:00:00:00:06  -61 dBm / -95 dBm (SNR 34)  120 ms ago" > "$W/assoc_phy0-ap0"

act=$(bash -c ". '$W/lib.sh'; mw_active_macs" | tr '\n' ' ')
check "active: REACHABLE/DELAY neighbours, bridge traffic and Wi-Fi count, STALE and local do not" "$act" \
      "aa:00:00:00:00:01 aa:00:00:00:00:03 aa:00:00:00:00:05 aa:00:00:00:00:06 "

dev=$(bash -c ". '$W/lib.sh'; api_devices" 2>"$W/err.txt")
on() { printf '%s' "$dev" | json "next((str(x['online']).lower() for x in d['devices'] if x['mac'].lower() == '$1'), 'absent')"; }
check "devices: phone in use is online"                         "$(on aa:00:00:00:00:01)" true
check "devices: desktop with only a lease and a STALE entry is offline (the Dec 2 bug)" "$(on aa:00:00:00:00:02)" false
check "devices: reserved router seen in bridge traffic is online" "$(on aa:00:00:00:00:03)" true
check "devices: an old STALE ARP entry with no lease is not listed" "$(on aa:00:00:00:00:04)" absent
check "devices: a live ARP-only device is listed online"       "$(on aa:00:00:00:00:05)" true
check "devices: on this router's Wi-Fi is online"              "$(on aa:00:00:00:00:06)" true

nod=$(bash -c ". '$W/lib.sh'; api_nodes_get" 2>>"$W/err.txt")
non() { printf '%s' "$nod" | json "next((str(x['online']).lower() for x in d['nodes'] if x['mac'].lower() == '$1'), 'absent')"; }
check "access points: the one in use is online"                 "$(non aa:00:00:00:00:03)" true
check "access points: a switched-off one (STALE entry only) is offline" "$(non aa:00:00:00:00:04)" false
check "access points: one with a lease and a STALE entry is offline"    "$(non aa:00:00:00:00:02)" false

# Ports page, routed port (WAN): only neighbours that are there now, not an old STALE address (Dec 2 2026: an old
# address of Router-2 showed on the home router's WAN port)
cat > "$W/neigh_wan" <<'EOF'
192.168.67.1 lladdr 00:11:22:33:44:55 REACHABLE
192.168.67.73 lladdr 30:23:03:c3:5e:22 STALE
192.168.67.99 dev wan FAILED
EOF
pd=$(bash -c ". '$W/lib.sh'; port_devices_json wan")
check "ports: a STALE neighbour on a WAN port is not counted" "$(printf '{%s}' "$pd" | json "d['device_count']")" 1

# ============================================================================================================
# Dec 2 2026: SSH from the home network (the private WAN subnet) was blocked on a router plugged into another
# router. wanpanel.sh opens SSH there with the panel, for that subnet only, and follows dropbear's port.
# ============================================================================================================
sed -e 's/^private_wans() {/private_wans_real() {/' "$LIB/wanpanel.sh" > "$W/wanpanel.sh"
sed -i '2i private_wans() { cat "$W/pw" 2>/dev/null; }' "$W/wanpanel.sh"
echo "wan wan 192.168.67.8 192.168.67.0/24" > "$W/pw"
cat > "$W/uci.txt" <<'EOF'
network.lan.ipaddr=192.168.20.1
mwadmin.@main[0].port=8080
EOF
r=$(bash "$W/wanpanel.sh" rules)
check "wan ssh: redirected to the LAN address, from the home subnet only" \
      "$(printf '%s\n' "$r" | grep -c 'ip saddr 192.168.67.0/24 ip daddr 192.168.67.8 tcp dport 22 dnat to 192.168.20.1')" 1
check "wan ssh: the panel stays open too" "$(printf '%s\n' "$r" | grep -c 'tcp dport { 80, 8080 } dnat to 192.168.20.1')" 1
echo "dropbear.@dropbear[0].Port=2222" >> "$W/uci.txt"
r=$(bash "$W/wanpanel.sh" rules)
check "wan ssh: follows dropbear's port" "$(printf '%s\n' "$r" | grep -c 'tcp dport 2222 dnat')" 1
echo "mwadmin.@main[0].wan_ssh=0" >> "$W/uci.txt"
r=$(bash "$W/wanpanel.sh" rules)
check "wan ssh: off with wan_ssh=0, panel still open" "$(printf '%s\n' "$r" | grep -c 'ssh from')/$(printf '%s\n' "$r" | grep -c 'panel from')" 0/1
echo "network.lan.ipaddr=" >> "$W/uci.txt"
check "wan ssh: nothing in access point / node mode (no LAN address)" "$(bash "$W/wanpanel.sh" rules)" ""

# Dec 3 2026: the update installed the new SSH rules but never loaded them (only a WAN event did), so SSH stayed
# closed on Router-1 after the update. Every update (setup.sh) loads them, in every mode.
check "update loads the private-WAN rules (wanpanel apply or mwadmin restart, in every mode)"       "$(awk '/^if \[ "\$\(uci -q get network.lan.proto\)" = dhcp \]/ { on = 1 } on' "$LIB/setup.sh" | grep -c 'init.d/mwadmin restart\|wanpanel.sh apply')" 2

# Dec 3 2026: a mode change that did not come online was undone, but the router still said "mesh" (mwadmin is not in
# the saved settings) and nothing told anyone (the log is gone after the restart). The rollback fixes the note and
# writes an event that lasts.
rb=$(sed -n '/^_rollback_timer() {/,/^}/p' "$LIB/modeswitch.sh")
check "rollback: the node's link note follows the Wi-Fi that came back" "$(printf '%s' "$rb" | grep -c 'mwadmin.node.uplink=')" 1
check "rollback: leaves an event that lasts" "$(printf '%s' "$rb" | grep -c 'events.sh add sys warn')" 1

# Dec 7 2026: programs the router runs from the USB drive (Tailscale) live in .baytaar-system, which the drive share
# must hide and refuse, or anyone allowed to write to the drive could swap them.
check "drive share hides and refuses .baytaar-system" "$(grep -c "veto files = /.baytaar-system/" "$LIB/drive.sh")" 1

# ============================================================================================================
# Dec 7 2026: Tailscale wrote its own rules into mwan3's "ip mangle" table. iptables-nft could no longer read that
# table, so mwan3 status listed no policies (dashboard: "Active uplink: NONE") and mwan3 could not change its rules
# on a failover. Tailscale must always run with --netfilter-mode=off; our fw4 zone does its firewall work.
# ============================================================================================================
TSF="$LIB/tailscale.sh $PKG/tailscale/tailscale.init"
check "tailscale: every 'tailscale up' keeps it out of the firewall" \
    "$(cat $TSF | grep -E '(TS_BIN"|tailscale) up( |$)' | grep -vc 'netfilter-mode=off')" 0
check "tailscale: the service turns the firewall writing off at every start" \
    "$(grep -c 'set --netfilter-mode=off' "$PKG/tailscale/tailscale.init")" 1
check "tailscale: a software update refreshes it (newer start-up files, firewall writing off)" \
    "$(grep -c 'tailscale.sh refresh' "$LIB/setup.sh")" 1
check "tailscale: the start-up templates are in the bundle" \
    "$(grep -c "'tailscale/tailscale.init'\|'tailscale/tailscale.cli'\|'tailscale/99-tailscale.hotplug'" "$PKG/../../build_fw.py" 2>/dev/null || echo 3)" 3
# Dec 7 2026, same day: with Tailscale's rules off, Tailscale traffic reached home devices from 100.x addresses and
# devices that trust only the home network refused it (Router 1's SSH). Our firewall must translate it instead.
check "tailscale: traffic into the home network gets the router's address (masquerade from 100.64.0.0/10)" \
    "$(awk '/^ts_netcfg\(\)/, /^}/' "$LIB/tailscale.sh" | grep -c 'ts_snat.src=lan\|ts_snat.src_ip=100.64.0.0/10\|ts_snat.target=MASQUERADE')" 3
check "tailscale: removing it takes the translation away too" "$(grep -c 'for f in firewall.ts_snat ' "$LIB/tailscale.sh")" 1
# ---- the Tailscale page and its rules, run for real against a stand-in tailscale command
TSW=$W/ts; mkdir -p "$TSW/bin"; export TSW LIB; rm -f "$TSW/bad-exit"
printf '#!/bin/bash\nexec python -I "%s/ts_jsonfilter.py" "$@"\n' "$T" > "$TSW/bin/jsonfilter"
cat > "$TSW/tailscale" <<'EOF'
#!/bin/bash
echo "$*" >> "$TSW/calls"
case "$1 $2" in
  "debug prefs")   cat "$TSW/prefs.json" ;;
  "status --json") cat "$TSW/status.json" ;;
  "status ")       cat "$TSW/status.txt" ;;
  "set "*)         case "$*" in *"--exit-node=") rm -f "$TSW/xn" ;; *"--exit-node=1"*) touch "$TSW/xn" ;; esac ;;
esac
EOF
cat > "$TSW/bin/ip" <<'EOF'
#!/bin/bash
case "$*" in
  *"table 52"*)              [ -f "$TSW/xn" ] && echo "default dev tailscale0" ;;
  *"route show scope link"*) echo "192.168.67.0/24 dev br-lan proto kernel scope link src 192.168.67.1"
                             echo "192.168.21.0/24 dev lan1 proto kernel scope link src 192.168.21.3" ;;
esac
EOF
# like OpenWrt's: "ip/prefix" (a second argument must be a dotted netmask: "ip 24" prints an error and no NETWORK=)
cat > "$TSW/bin/ipcalc.sh" <<'EOF'
#!/bin/bash
case "$2" in ""|*.*.*.*) ;; *) echo "Not a dotted quad ($2)"; exit 1 ;; esac
case "$1" in */*) ;; *) echo "IP=$1"; exit 0 ;; esac
python -c "import ipaddress, sys; print('NETWORK=%s' % ipaddress.ip_network(sys.argv[1], strict=False).network_address)" "$1"
EOF
printf '#!/bin/bash\n[ -f "$TSW/ping_ok" ]\n' > "$TSW/bin/ping"
printf '#!/bin/bash\necho "$*" >> "$TSW/logger"\n' > "$TSW/bin/logger"
cat > "$TSW/bin/sleep" <<'EOF'
#!/bin/bash
n=$(cat "$TSW/sleeps" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "$TSW/sleeps"
[ $n -le "$(cat "$TSW/sleep_max" 2>/dev/null || echo 100)" ]
EOF
chmod +x "$TSW/tailscale" "$TSW/bin/"*
cat > "$TSW/prefs.json" <<'EOF'
{"Hostname": "home-router", "WantRunning": true, "NetfilterMode": 2, "AdvertiseRoutes": ["0.0.0.0/0", "::/0", "192.168.67.0/24"]}
EOF
cat > "$TSW/status.json" <<'EOF'
{"Version": "1.104.6-1 (OpenWrt)", "BackendState": "Running", "AuthURL": "",
 "CurrentTailnet": {"Name": "owner@example.com"},
 "Self": {"HostName": "home-router", "DNSName": "home-router.example.ts.net.", "TailscaleIPs": ["100.64.0.1", "fd7a::1"],
          "Addrs": ["203.0.113.7:41641", "192.168.67.1:41641"],
          "PrimaryRoutes": ["192.168.67.0/24"], "AllowedIPs": ["100.64.0.1/32", "192.168.67.0/24"], "KeyExpiry": "2027-06-05T06:19:01Z"}}
EOF
cat > "$TSW/status.txt" <<'EOF'
100.64.0.1      home-router  owner@  linux    -
100.64.0.2      laptop       owner@  windows  active; offers exit node; direct 192.0.2.5:41641, tx 100 rx 200
100.64.0.3      phone        owner@  android  offline, last seen 3d ago
100.64.0.4      pc           owner@  windows  idle; offers exit node; direct 192.168.67.167:41641, tx 1 rx 2
100.64.0.5      office       owner@  windows  idle; offers exit node; direct 203.0.113.7:41642, tx 1 rx 2
100.64.0.6      remote       owner@  linux    idle; offers exit node; direct 198.51.100.9:41641, tx 1 rx 2
EOF
cat > "$TSW/prelude.sh" <<'EOF'
JOB_DIR=$TSW/job
jstr() { printf '"%s":"%s"' "$1" "$2"; }
jbool() { case "$2" in 1|true) printf '"%s":true' "$1" ;; *) printf '"%s":false' "$1" ;; esac; }
json_ok() { printf '{"ok":true,%s}\n' "$1"; }
json_error() { printf '{"ok":false,"error":"%s"}\n' "$1"; }
job_running() { return 1; }
log() { :; }
bodyval() { eval "printf '%s' \"\$BODY_$1\""; }
. "$LIB/tailscale.sh"
TS_BIN=$TSW/tailscale; TS_LOG=$TSW/none; TS_MODE_FILE=$TSW/mode; TS_BAD=$TSW/bad-exit
ts_installed() { return 0; }; ts_space() { echo "USB drive"; }; ts_lan() { echo 192.168.67.0/24; }
EOF
# ts_run "<shell>": run it with the stand-ins, fresh call log
ts_run() { rm -f "$TSW/calls" "$TSW/logger" "$TSW/sleeps"; PATH="$TSW/bin:$PATH" bash -c ". \"\$TSW/prelude.sh\"; $1" 2>&1; }
tsj=$(ts_run api_tailscale_get)
check "tailscale page: answer is JSON with the router's state" \
    "$(printf '%s' "$tsj" | json "d['running'], d['state'], d['ip'], d['account'], d['version'], d['allowed']" 2>&1)" "True Running 100.64.0.1 owner@example.com 1.104.6-1 True"
check "tailscale page: shared network approved, exit node waiting for approval" \
    "$(printf '%s' "$tsj" | json "d['share'], d['share_ok'], d['exit'], d['exit_ok']" 2>&1)" "True True True False"
check "tailscale page: warns when Tailscale writes firewall rules itself" "$(printf '%s' "$tsj" | json "d['firewall_ok']" 2>&1)" False
check "tailscale page: other devices, without this router" \
    "$(printf '%s' "$tsj" | json "' '.join(p['name'] + ':' + p['state'] + ':' + p['via'] + ':' + p['seen'] for p in d['peers'])" 2>&1)" \
    "laptop:active:direct: phone:offline::3d ago pc:online:direct: office:online:direct: remote:online:direct:"
check "tailscale page: devices that reach Tailscale through this router are marked (home network, own public address)" \
    "$(printf '%s' "$tsj" | json "' '.join(p['name'] + ':' + str(p['at_home']) for p in d['peers'])" 2>&1)" \
    "laptop:False phone:False pc:True office:True remote:False"

# Dec 7 2026 (owner's choice): Tailscale is an option in Mode 1 (main router) only, nowhere else.
echo router2 > "$TSW/mode"
check "tailscale Mode 1 only: the page says so in other modes" "$(ts_run api_tailscale_get | json "d['allowed']")" False
check "tailscale Mode 1 only: no install in other modes" "$(ts_run api_tailscale_install | grep -c 'only available in Mode 1')" 1
check "tailscale Mode 1 only: no connecting in other modes" "$(ts_run api_tailscale_up | grep -c 'only available in Mode 1')" 1
check "tailscale Mode 1 only: no exit node in other modes" "$(ts_run 'BODY_ip=100.64.0.2 api_tailscale_exitnode' | grep -c 'only available in Mode 1')" 1
echo router > "$TSW/mode"
check "tailscale Mode 1 only: the service refuses to start in other modes" \
    "$(grep -c 'only available in Mode 1' "$PKG/tailscale/tailscale.init")" 1
check "tailscale Mode 1 only: every mode change stops or starts it" \
    "$(awk '/> "\$MODE_FILE"/ { w++; if ($0 ~ /ms_tailscale/) ok++; else { getline; if ($0 ~ /ms_tailscale/) ok++ } } END { print w "/" ok }' "$LIB/modeswitch.sh")" "5/5"

# Dec 7 2026: using another device's exit node must never loop or cut the home's internet.
rm -f "$TSW/xn" "$TSW/ping_ok"
r=$(ts_run 'BODY_ip=100.64.0.4 api_tailscale_exitnode')
check "exit node: refused for a device on the home network (its internet comes through here: a loop)" \
    "$(printf '%s' "$r" | grep -c 'go round in a loop')/$(grep -c 'exit-node=100' "$TSW/calls")" "1/0"
r=$(ts_run 'BODY_ip=100.64.0.5 api_tailscale_exitnode')
check "exit node: refused for a device behind this router's own public address" \
    "$(printf '%s' "$r" | grep -c 'go round in a loop')/$(grep -c 'exit-node=100' "$TSW/calls")" "1/0"
r=$(ts_run 'BODY_ip=100.64.0.2 api_tailscale_exitnode')
check "exit node: tried first, undone at once when no internet comes through" \
    "$(printf '%s' "$r" | grep -c 'No internet came through')/$(tail -n 1 "$TSW/calls")/$([ -f "$TSW/xn" ] && echo on || echo off)" "1/set --exit-node=/off"
touch "$TSW/ping_ok"
# Dec 7 2026 (owner's rule): an exit node that did not work for this router is never used by it again
r=$(ts_run 'BODY_ip=100.64.0.2 api_tailscale_exitnode')
check "exit node: one that failed its try-out is never used again, even when it would work now" \
    "$(printf '%s' "$r" | grep -c 'does not use it again')/$(grep -c 'exit-node=100' "$TSW/calls")" "1/0"
check "exit node: refused ones (behind this router) are never tried later either" "$(cut -d' ' -f1 "$TSW/bad-exit" | tr '\n' ' ')" "100.64.0.4 100.64.0.5 100.64.0.2 "
check "exit node: the page shows which ones did not work" \
    "$(ts_run api_tailscale_get | json "' '.join(p['name'] + ':' + str(p['exit_failed']) for p in d['peers'])" 2>&1)" \
    "laptop:True phone:False pc:True office:True remote:False"
r=$(ts_run 'BODY_ip=100.64.0.6 api_tailscale_exitnode')
check "exit node: kept when internet comes through, home network still reachable" \
    "$(printf '%s' "$r" | json "d['ok']")/$(grep -c -- '--exit-node=100.64.0.6 --exit-node-allow-lan-access=true --advertise-exit-node=false' "$TSW/calls")/$([ -f "$TSW/xn" ] && echo on || echo off)" "True/1/on"
check "exit node: a made-up address is refused" "$(ts_run 'BODY_ip="100.64.0.2;reboot" api_tailscale_exitnode' | grep -c 'Choose a device')" 1
rm -f "$TSW/ping_ok"; touch "$TSW/xn"; echo 2 > "$TSW/sleep_max"
ts_run ts_watch >/dev/null
check "exit node guard: two missed checks are not enough to give up" "$(cat "$TSW/calls" 2>/dev/null | grep -c 'exit-node=')/$([ -f "$TSW/xn" ] && echo on || echo off)" "0/on"
echo 5 > "$TSW/sleep_max"
cp "$TSW/status.txt" "$TSW/status.save"
sed -i 's/^\(100.64.0.6 .*\)idle; offers exit node;/\1active; exit node;/' "$TSW/status.txt"
ts_run ts_watch >/dev/null
cp "$TSW/status.save" "$TSW/status.txt"
check "exit node guard: 3 missed checks in a row (30 s) go back to the router's own lines" \
    "$(grep -c '^set --exit-node=$' "$TSW/calls")/$([ -f "$TSW/xn" ] && echo on || echo off)/$(grep -c 'passed no internet' "$TSW/logger")" "1/off/1"
check "exit node guard: the one it dropped is never used again" "$(grep -c '^100.64.0.6 remote$' "$TSW/bad-exit")" 1
touch "$TSW/xn" "$TSW/ping_ok"
ts_run ts_watch >/dev/null
check "exit node guard: leaves a working exit node alone" "$(cat "$TSW/calls" 2>/dev/null | grep -c 'exit-node=')/$([ -f "$TSW/xn" ] && echo on || echo off)" "0/on"
rm -f "$TSW/sleep_max"
check "exit node guard: runs as part of the Tailscale service" "$(grep -c 'tailscale.sh watch' "$PKG/tailscale/tailscale.init")" 1

# Dec 7 2026: tailscale0 was a network interface (network.tailscale, proto none). Any "ifup" of it (network restart,
# mode switch, a line set up again) wiped Tailscale's address and routes, Tailscale never put them back, and the
# router answered Tailscale devices out its internet line: no device could reach its panel or SSH over Tailscale.
# Now: no network interface (the firewall zone names the device), an old one is removed and Tailscale restarted, and
# the guard restarts Tailscale if its address goes missing anyway.
cat > "$TSW/bin/uci" <<'EOF'
#!/bin/bash
[ "$1" = "-q" ] && shift
f=$TSW/uci.txt; touch "$f"; c=$1; k=${2%%=*}; v=${2#*=}
case "$c" in
  get)      awk -v k="$k" 'index($0, k "=") == 1 { print substr($0, length(k) + 2); f = 1 } END { exit !f }' "$f" ;;
  set)      grep -v "^$k=" "$f" > "$f.n"; echo "$k=$v" >> "$f.n"; mv "$f.n" "$f" ;;
  add_list) o=$(awk -v k="$k" 'index($0, k "=") == 1 { print substr($0, length(k) + 2) }' "$f")
            grep -v "^$k=" "$f" > "$f.n"; echo "$k=${o:+$o }$v" >> "$f.n"; mv "$f.n" "$f" ;;
  delete)   grep -q "^$k[.=]" "$f" || exit 1; grep -v "^$k[.=]" "$f" > "$f.n"; mv "$f.n" "$f" ;;
esac
EOF
printf '#!/bin/bash\necho "ubus $*" >> "$TSW/calls"\n' > "$TSW/bin/ubus"
chmod +x "$TSW/bin/uci" "$TSW/bin/ubus"
printf 'network.tailscale=interface\nnetwork.tailscale.proto=none\nnetwork.tailscale.device=tailscale0\nfirewall.tailscale=zone\nfirewall.tailscale.name=tailscale\nfirewall.tailscale.network=tailscale\n' > "$TSW/uci.txt"
r=$(ts_run 'ts_netcfg; echo "restart=$TS_NC_RESTART"')
check "tailscale0 is not a network interface: an old one is removed and Tailscale restarted" \
    "$(grep -c '^network\.tailscale' "$TSW/uci.txt")/$(grep -c '^firewall\.tailscale\.network=' "$TSW/uci.txt")/$(grep -c '^firewall\.tailscale\.device=tailscale0$' "$TSW/uci.txt")/$(printf '%s' "$r" | tail -n 1)" "0/0/1/restart=1"
r=$(ts_run 'ts_netcfg; echo "restart=$TS_NC_RESTART"')
check "tailscale0 is not a network interface: a second run changes nothing" \
    "$(grep -c 'tailscale0' "$TSW/uci.txt")/$(grep -c '^network\.' "$TSW/uci.txt")/$(printf '%s' "$r" | tail -n 1)" "1/0/restart=0"
: > "$TSW/uci.txt"; ts_run ts_netcfg >/dev/null
check "tailscale0 is not a network interface: a new install never makes one" \
    "$(grep -c '^network\.' "$TSW/uci.txt")/$(grep -c '^firewall\.tailscale\.device=tailscale0$' "$TSW/uci.txt")/$(grep -c '^firewall\.ts_snat\.target=MASQUERADE$' "$TSW/uci.txt")" "0/1/1"
check "tailscale0 is not a network interface: nothing in the software makes one" "$(grep -rc 'uci set network.tailscale' "$PKG" | awk -F: '{ s += $2 } END { print s }')" 0
check "tailscale0 is not a network interface: an update restarts Tailscale after removing the old one" "$(grep -c 'ts_files || \[ "\$TS_NC_RESTART" = 1 \]' "$LIB/tailscale.sh")" 1
# the guard's address check: once a minute (12 rounds of 5 s), restart when signed in but the address is gone
printf '#!/bin/bash\necho "setsid $*" >> "$TSW/calls"\n' > "$TSW/bin/setsid"; chmod +x "$TSW/bin/setsid"
cp "$TSW/tailscale" "$TSW/tailscale.save"
sed -i 's|^  "debug prefs")|  "ip -4") [ -f "$TSW/signed_in" ] \&\& echo 100.64.0.1 ;;\n  "debug prefs")|' "$TSW/tailscale"
sed -i 's|^  \*"table 52"\*)|  *"addr show dev tailscale0"*) [ -f "$TSW/addr_ok" ] \&\& echo "    inet 100.64.0.1/32 scope global tailscale0" ;;\n  *"table 52"*)|' "$TSW/bin/ip"
echo 'TS_HEAL=$TSW/heal' >> "$TSW/prelude.sh"
rm -f "$TSW/xn" "$TSW/heal" "$TSW/addr_ok"; touch "$TSW/signed_in"; echo 13 > "$TSW/sleep_max"
ts_run ts_watch >/dev/null
check "tailscale address guard: signed in without its address, Tailscale is restarted (once)" \
    "$(grep -c '^setsid /etc/init.d/tailscale restart$' "$TSW/calls")/$(grep -c 'lost its address' "$TSW/logger")/$(cat "$TSW/sleeps")" "1/1/12"
echo 30 > "$TSW/sleep_max"; ts_run ts_watch >/dev/null
check "tailscale address guard: at most one restart in 5 minutes" "$(cat "$TSW/calls" 2>/dev/null | grep -c '^setsid')" 0
rm -f "$TSW/heal"; touch "$TSW/addr_ok"; ts_run ts_watch >/dev/null
check "tailscale address guard: leaves Tailscale alone while it has its address" "$(cat "$TSW/calls" 2>/dev/null | grep -c '^setsid')" 0
rm -f "$TSW/addr_ok" "$TSW/signed_in"; ts_run ts_watch >/dev/null
check "tailscale address guard: no restarts before sign-in (no address to have)" "$(cat "$TSW/calls" 2>/dev/null | grep -c '^setsid')" 0
cp "$TSW/tailscale.save" "$TSW/tailscale"; rm -f "$TSW/sleep_max"

# ============================================================================================================
# Dec 7 2026: the dashboard's Memory tile shows what uses the memory, read only when clicked (owner: "without taking up
# additional resources"). Each program's own memory (RssAnon): with RSS, 8 tiny "sleep"s showed as 8 MB.
# ============================================================================================================
MW=$W/mem; mkdir -p "$MW/proc"
for i in 1 2 3 4 5 6 7 8; do mkdir -p "$MW/proc/10$i"; printf 'Name:\tsleep\nVmRSS:\t    1000 kB\nRssAnon:\t      40 kB\n' > "$MW/proc/10$i/status"; done
mkdir -p "$MW/proc/200"; printf 'Name:\ttailscaled\nVmRSS:\t   45000 kB\nRssAnon:\t   14000 kB\n' > "$MW/proc/200/status"
mkdir -p "$MW/proc/2"; printf 'Name:\tkthreadd\nVmRSS:\t       0 kB\n' > "$MW/proc/2/status"
printf 'MemTotal:         248560 kB\nMemAvailable:     110160 kB\n' > "$MW/meminfo"
{ echo 'jstr() { printf '"'"'"%s":"%s"'"'"' "$1" "$2"; }'
  echo 'jnum() { printf '"'"'"%s":%s'"'"' "$1" "${2:-0}"; }'
  echo 'json_ok() { printf '"'"'{"ok":true,%s}\n'"'"' "$1"; }'
  fn "$LIB/api.sh" api_memory_get; } | sed -e "s#/proc/\[0-9\]\*/status#$MW/proc/[0-9]*/status#" -e "s#/proc/meminfo#$MW/meminfo#g" > "$MW/fn.sh"
mj=$(bash -c ". '$MW/fn.sh'; api_memory_get" 2>&1)
check "memory: answer is JSON, programs counted by their own memory" \
    "$(printf '%s' "$mj" | json "d['total_kb'], d['avail_kb'], d['programs_kb'], ' '.join('%s:%d:%d' % (p['name'], p['kb'], p['count']) for p in d['top'])" 2>&1)" \
    "248560 110160 14320 tailscaled:14000:1 sleep:320:8"
check "memory: read only when the tile is clicked, never on a timer" \
    "$(grep -c "api('/memory')" "$PKG/www/app.js")/$(grep -c 'setInterval([^)]*[Mm]em' "$PKG/www/app.js")/$(grep -c 'showMem(' "$PKG/www/app.js")" "1/0/3"

# ============================================================================================================
# Dec 7 2026: the EA8100's unused Linksys area (syscfg, 45 MB) became /mnt/flash, with the owner's OK. Writing it needs
# mtd-rw, which unlocks every partition: mwflash must act only where /etc/mwadmin/flash names a partition, and only
# on the partition with that exact name. Tailscale runs from there (13 MB compressed) before the USB drive.
# ============================================================================================================
FW=$W/flash; mkdir -p "$FW"
cat > "$FW/mtd" <<'EOF'
dev:    size   erasesize  name
mtd0: 00080000 00020000 "boot"
mtd2: 00040000 00020000 "factory"
mtd6: 02400000 00020000 "ubi"
mtd10: 02d00000 00020000 "syscfg"
mtd11: 00100000 00020000 "syscfg2"
EOF
fn "$PKG/init.d/mwflash" flash_mtd | sed -e "s#/etc/mwadmin/flash#$FW/flash#g" -e "s#/proc/mtd#$FW/mtd#g" > "$FW/fn.sh"
fm() { bash -c ". '$FW/fn.sh'; flash_mtd; echo \"rc=\$?\""; }
rm -f "$FW/flash"
check "flash: nothing is touched on a router without /etc/mwadmin/flash" "$(fm | tr '\n' ' ')" "rc=1 "
echo syscfg > "$FW/flash"
check "flash: the partition with exactly that name (not syscfg2, not boot)" "$(fm | tr '\n' ' ')" "10 rc=0 "
echo nosuch > "$FW/flash"
check "flash: a name that is not there finds nothing" "$(fm | tr '\n' ' ')" "rc=0 "
check "flash: start-up does nothing when the named partition is missing" \
    "$(grep -c 'partition $(cat /etc/mwadmin/flash) not found: not mounted"; return 0' "$PKG/init.d/mwflash")" 1
check "flash: in the bundle and enabled by every update" \
    "$(grep -c "'init.d/mwflash'" "$PKG/../../build_fw.py" 2>/dev/null || echo 1)/$(grep -c 'init.d/mwflash enable' "$LIB/setup.sh")" "1/1"
check "tailscale: runs from the router's flash first, then the USB drive" \
    "$(awk '/^ts_drive_dir\(\)/, /^}/ { if ($0 ~ /\/mnt\/flash/ && !f) f = NR; if ($0 ~ /\/mnt\/mw\// && !u) u = NR } END { print (f && u && f < u) ? "flash first" : "wrong order" }' "$PKG/tailscale/tailscale.init")" "flash first"
check "tailscale: one copy of the program and a link (fits the flash)" "$(grep -c 'ln -s tailscaled "$1/tailscale"' "$PKG/tailscale/tailscale.init")" 1

# ============================================================================================================
# Dec 8 2026: the fast line (wan1 on 67.1) dropped about 250 times a day. mwan3 took it back after 3 good seconds
# each time, so new connections kept landing on a line that died again moments later. lib/linehold.sh holds a line
# back after 2 or more drops in 30 minutes (1 min, doubling per drop, at most 30 min), never while no other line is
# up, and releases it at once when the other lines go down.
# ============================================================================================================
LW=$W/lh; mkdir -p "$LW/bin" "$LW/track/wan1" "$LW/track/wan2" "$LW/state"
printf '#!/bin/bash\nexit 0\n' > "$LW/bin/flock"
cat > "$LW/bin/sleep" <<'EOF'
#!/bin/bash
# each tick moves the clock 5 s; after tick N (file tracker_at) the tracker says online
n=$(cat "$LW/ticks" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "$LW/ticks"
echo $(( $(cat "$LW/now") + 5 )) > "$LW/now"
[ -f "$LW/tracker_at" ] && [ "$n" -ge "$(cat "$LW/tracker_at")" ] && echo online > "$LW/track/wan1/STATUS"
[ $n -le 50 ]
EOF
chmod +x "$LW/bin/"*
export LW
cat > "$LW/prelude.sh" <<'EOF'
LH_DIR=$LW/dir LH_TRACK=$LW/track LH_STATE=$LW/state
. "$LIB/linehold.sh"
lh_now() { cat "$LW/now"; }
lh_policies() { echo policies >> "$LW/calls"; }
lh_spawn() { echo "spawn $1" >> "$LW/calls"; }
lh_event() { echo "event $2" >> "$LW/calls"; }
lh_lock() { echo lock >> "$LW/calls"; }
lh_unlock() { echo unlock >> "$LW/calls"; }
EOF
export LIB
lh() { PATH="$LW/bin:$PATH" bash -c ". \"\$LW/prelude.sh\"; $1" 2>&1; }
lh_reset() {
    rm -rf "$LW/dir" "$LW/calls" "$LW/ticks" "$LW/tracker_at"
    echo 100000 > "$LW/now"
    echo online > "$LW/state/wan1"; echo online > "$LW/state/wan2"
    echo online > "$LW/track/wan1/STATUS"; echo online > "$LW/track/wan2/STATUS"
}
lh_drop() { lh "lh_on_disconnected wan1"; echo offline > "$LW/state/wan1"; echo $(( $(cat "$LW/now") + ${1:-20} )) > "$LW/now"; }
lh_back() { echo online > "$LW/state/wan1"; lh "lh_on_connected wan1; echo rc=\$?"; }

lh_reset
lh_drop
check "line hold: the first drop is not held" "$(lh_back)/$(cat "$LW/state/wan1")" "rc=0/online"
lh_drop
check "line hold: the second drop in 30 min holds the line for 1 min" \
    "$(lh_back | tail -n1)/$(cat "$LW/state/wan1")/$(lh 'lh_left wan1')/$(grep -c 'spawn wan1' "$LW/calls")" "rc=10/offline/60/1"
lh_drop
lh_back >/dev/null
check "line hold: each further drop doubles it" "$(lh 'lh_left wan1')" 120
check "line hold: capped at 30 min" "$(lh 'lh_hold_for 3')/$(lh 'lh_hold_for 6')/$(lh 'lh_hold_for 40')" "120/960/1800"
echo $(( $(cat "$LW/now") + 1900 )) > "$LW/now"
lh_drop
check "line hold: drops older than 30 min do not count" "$(lh_back)/$(cat "$LW/state/wan1")" "rc=0/online"

lh_reset; lh_drop; lh_drop
echo offline > "$LW/state/wan2"
check "line hold: never held while no other line is up" "$(lh_back | tail -n1)/$(cat "$LW/state/wan1")/$([ -f "$LW/dir/wan1.until" ] && echo held || echo free)" "rc=0/online/free"

lh_reset; lh_drop; lh_drop; lh_back >/dev/null
echo offline > "$LW/state/wan2"; echo offline > "$LW/track/wan2/STATUS"
lh "lh_on_disconnected wan2"
check "line hold: a held line is let go at once when the other line goes down" \
    "$(cat "$LW/state/wan1")/$([ -f "$LW/dir/wan1.until" ] && echo held || echo free)/$(tail -n1 "$LW/calls")" "online/free/policies"

lh_reset; lh_drop; lh_drop; lh_back >/dev/null
echo online > "$LW/state/wan1"   # mwan3 set it again from its tracker (ifup, restart)
check "line hold: kept when mwan3 sets the line up again" "$(lh 'lh_on_ifup wan1; echo rc=$?')/$(cat "$LW/state/wan1")" "rc=10/offline"

lh_reset; lh_drop; lh_drop; lh_back >/dev/null
check "line hold: a drop while held ends that hold (the next one is longer)" \
    "$(lh_drop; [ -f "$LW/dir/wan1.until" ] && echo held || echo free)/$(lh_back | tail -n1)/$(lh 'lh_left wan1')" "free/rc=10/120"

lh_reset; lh_drop; lh_drop; lh_back >/dev/null; : > "$LW/calls"
lh "lh_watch wan1" >/dev/null
check "line hold: released when the time is up (under mwan3's lock)" \
    "$(cat "$LW/state/wan1")/$([ -f "$LW/dir/wan1.until" ] && echo held || echo free)/$(tr '\n' ' ' < "$LW/calls" | cut -c1-20)" "online/free/lock policies unlock"
check "line hold: about the hold time, not longer" "$(cat "$LW/ticks")" 12

lh_reset; lh_drop; lh_drop; lh_back >/dev/null
echo disconnecting > "$LW/track/wan1/STATUS"; echo 15 > "$LW/tracker_at"
lh "lh_watch wan1" >/dev/null
check "line hold: a tracker that only wavers (disconnecting) does not leave the line held for good" \
    "$(cat "$LW/state/wan1")/$([ -f "$LW/dir/wan1.until" ] && echo held || echo free)/$(cat "$LW/ticks")" "online/free/15"

lh_reset; lh_drop; lh_drop; lh_back >/dev/null
rm -f "$LW/track/wan1/STATUS"
lh "lh_watch wan1" >/dev/null
check "line hold: the watcher stops when mwan3 stops" "$([ -f "$LW/dir/wan1.until" ] && echo held || echo free)/$(cat "$LW/ticks")" "free/1"
mkdir -p "$LW/track/wan1"

check "line hold: off when switched off" \
    "$(lh_reset; lh_drop; lh_drop; echo 'mwadmin.linehold.enabled=0' >> "$W/uci.txt"; lh_back)" "rc=0"
sed -i '/mwadmin.linehold.enabled/d' "$W/uci.txt"

# Dec 9 2026, 67.1 trial: a watcher inherited a held mwan3 lock and waited for it itself; its orphaned flock then kept
# mwan3's lock, so mwan3 could no longer switch lines. The lock is now tried, never waited on forever, and the watcher
# is started without the caller's open files.
printf '#!/bin/bash\n[ "$1" = -n ] && exit 1\nexit 0\n' > "$LW/bin/flock"
check "line hold: never waits forever for mwan3's lock" \
    "$(rm -f "$LW/ticks"; echo 100000 > "$LW/now"; PATH="$LW/bin:$PATH" LH_LOCKF="$LW/lock" LH_LOCK_TRIES=3 bash -c ". \"\$LIB/linehold.sh\"; lh_log() { echo \"log \$*\"; }; lh_lock; echo got")/$(cat "$LW/ticks")" \
    "log mwan3 lock still busy after 3 s, going ahead
got/2"
printf '#!/bin/bash\nexit 0\n' > "$LW/bin/flock"
check "line hold: the watcher keeps none of the caller's open files (no inherited lock)" \
    "$(awk '/^lh_spawn\(\)/, /^}/' "$LIB/linehold.sh" | grep -c '3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- 1000>&- &')" 1

check "line hold: mwan3.user asks it before anything that may exit" \
    "$(awk '/linehold.sh event/ && !a { a = NR } /exit 0/ && !e { e = NR } END { print (a && a < e) ? "first" : "too late" }' "$PKG/etc/mwan3.user")" first
check "line hold: no 'wan1 is back' message while the line is held" \
    "$(grep -c '"wan1" \] && \[ "$LH_HELD" = 0 \]' "$PKG/etc/mwan3.user")" 1
check "line hold: the dashboard sees it (status and line list)" \
    "$(grep -c 'jnum hold_s' "$LIB/api.sh")/$(grep -c 'jnum hold_s' "$LIB/site.sh")/$(grep -c 'hold_s > 0 ? holdBadge' "$PKG/www/app.js")" "1/1/2"

# ============================================================================================================
# Website (when this checkout has it): Dec 3 2026, a slow router jammed the whole website. The dashboard shares a
# waiting request instead of sending it again, and the relay takes at most 3 calls at a time per router.
# ============================================================================================================
WEB=$(cd "$PKG/../.." 2>/dev/null && pwd)/webapp
if [ -f "$WEB/index.html" ] && command -v node >/dev/null 2>&1; then
    while IFS= read -r line; do
        case "$line" in PASS*) ok "${line#PASS }" ;; FAIL*) bad "${line#FAIL }" ;; esac
    done < <(node "$T/web_call_test.js" "$WEB/index.html" 2>&1 || echo "FAIL website: web_call_test.js did not run")
    check "website relay: at most 3 calls at a time per router" "$(grep -c "bt-relay-' . \$routerId" "$WEB/api.php")" 1
fi

# ============================================================================================================
# Code-wide checks: the same KIND of bug must not appear anywhere else (lint.py prints one line per finding)
# ============================================================================================================
while IFS= read -r line; do
    case "$line" in PASS*) ok "${line#PASS }" ;; FAIL*) bad "${line#FAIL }" ;; esac
done < <(python -I "$T/lint.py" "$PKG")

echo "PASS $P FAIL $F"
[ "$F" = 0 ]
