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
