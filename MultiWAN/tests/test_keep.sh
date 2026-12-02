#!/bin/bash
PKG="${PKG:-$(cd "$(dirname "$0")/../package" && pwd)}"
# Tests: modeswitch.sh mode_online_ok (a node / AP switch keeps itself), common.sh mw_lan_addr, hotplug/94-mwlanaddr.
T=$(cd "$(dirname "$0")" && pwd)
W=$T/keep_work; [ -d "$W" ] && find "$W" -mindepth 1 -delete; mkdir -p "$W/bin" "$W/ifaces"
export W
pass=0; fail=0
ok() { if [ "$1" = "$2" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: $3 (got '$1', want '$2')"; fi; }

cat > "$W/bin/uci" <<'EOF'
#!/bin/bash
[ "$1" = "-q" ] && shift
case "$1" in get) v=$(grep "^$2=" "$W/uci.txt" 2>/dev/null | tail -n1); [ -n "$v" ] || exit 1; echo "${v#*=}" ;; esac
EOF
cat > "$W/bin/ubus" <<'EOF'
#!/bin/bash
i=${2#network.interface.}; [ -f "$W/ifaces/$i.json" ] && cat "$W/ifaces/$i.json" || exit 4
EOF
cat > "$W/bin/ping" <<'EOF'
#!/bin/bash
for a in "$@"; do last=$a; done
grep -qx "$last" "$W/alive" 2>/dev/null
EOF
cat > "$W/bin/ip" <<'EOF'
#!/bin/bash
[ -f "$W/brlan" ] && echo "9: br-lan    inet $(cat "$W/brlan")/24 brd x scope global br-lan"
EOF
cat > "$W/bin/jsonfilter" <<EOF
#!/bin/bash
python -I "$T/jsonfilter.py" "\$@"
EOF
printf '#!/bin/bash\necho "$*" >> "$W/log.txt"\n' > "$W/bin/logger"
printf '#!/bin/bash\necho restart >> "$W/actions"\n' > "$W/mwadmin_init"
chmod +x "$W/bin/"* "$W/mwadmin_init"
export PATH="$W/bin:$PATH"

# --- mode_online_ok ---
sed -n '/^mode_online_ok() {/,/^}/p' "$PKG/lib/modeswitch.sh" > "$W/f.sh"
MODE_FILE=$W/mode
. "$W/f.sh"
up='{"up":true,"proto":"dhcp","route":[{"target":"0.0.0.0","mask":0,"nexthop":"192.168.20.1"}]}'

echo router2 > "$W/mode"; echo "$up" > "$W/ifaces/lan.json"; echo 192.168.20.1 > "$W/alive"
mode_online_ok; ok $? 1 "router2 mode never keeps itself"
echo node > "$W/mode"; rm -f "$W/ifaces/lan.json"
mode_online_ok; ok $? 1 "node, lan not there yet"
echo '{"up":false}' > "$W/ifaces/lan.json"
mode_online_ok; ok $? 1 "node, lan down"
echo '{"up":true,"proto":"dhcp","route":[]}' > "$W/ifaces/lan.json"
mode_online_ok; ok $? 1 "node, lan up, no gateway yet"
echo "$up" > "$W/ifaces/lan.json"; : > "$W/alive"
mode_online_ok; ok $? 1 "node, gateway does not answer"
echo 192.168.20.1 > "$W/alive"; MODE_ONLINE=
mode_online_ok; ok $? 0 "node by cable, gateway answers"
ok "$MODE_ONLINE" "reaches 192.168.20.1 on its new connection (lan)" "message"
echo ap > "$W/mode"
mode_online_ok; ok $? 0 "AP mode, gateway answers"
echo node > "$W/mode"; echo "mwadmin.node.uplink=repeater" > "$W/uci.txt"
mode_online_ok; ok $? 1 "repeater looks at wwan, not lan"
echo '{"up":true,"route":[{"target":"0.0.0.0","nexthop":"10.0.0.1"}]}' > "$W/ifaces/wwan.json"; echo 10.0.0.1 > "$W/alive"
mode_online_ok; ok $? 0 "repeater, wwan gateway answers"
ok "$MODE_ONLINE" "reaches 10.0.0.1 on its new connection (wwan)" "repeater message"

# --- mw_lan_addr ---
sed -n '/^mw_lan_addr() {/,/printf .%s. "\$i"; }$/p' "$PKG/lib/common.sh" > "$W/g.sh"
. "$W/g.sh"
echo "network.lan.ipaddr=192.168.2.1/24" > "$W/uci.txt"
ok "$(mw_lan_addr)" 192.168.2.1 "static lan address"
: > "$W/uci.txt"; echo 192.168.20.73 > "$W/brlan"
ok "$(mw_lan_addr)" 192.168.20.73 "DHCP lan: br-lan address"
echo 192.168.1.254 > "$W/brlan"
echo '{"up":true,"ipv4-address":[{"address":"192.168.20.73","mask":24}]}' > "$W/ifaces/lan.json"
ok "$(mw_lan_addr)" 192.168.20.73 "DHCP lan: netifd's address, not an old alias first on br-lan"
rm -f "$W/brlan" "$W/ifaces/lan.json"
ok "$(mw_lan_addr)" "" "no address at all"

# --- hotplug/94-mwlanaddr ---
sed "s#/etc/init.d/mwadmin#$W/mwadmin_init#g" "$PKG/hotplug/94-mwlanaddr" > "$W/hp.sh"
hp() { rm -f "$W/actions"; INTERFACE=$1 ACTION=$2 bash "$W/hp.sh"; sleep 0.3; cat "$W/actions" 2>/dev/null; }
printf 'network.lan.proto=dhcp\nuhttpd.mwadmin.listen_http=192.168.2.1:8080 192.168.2.1:80\n' > "$W/uci.txt"; echo 192.168.20.73 > "$W/brlan"
ok "$(hp wan1 ifup)" "" "other interface ignored"
ok "$(hp lan ifdown)" "" "ifdown ignored"
ok "$(hp lan ifup)" restart "new DHCP address: panel restarts"
printf 'network.lan.proto=dhcp\nuhttpd.mwadmin.listen_http=192.168.20.73:8080 192.168.20.73:80\n' > "$W/uci.txt"
ok "$(hp lan ifupdate)" "" "same address: nothing"
printf 'network.lan.proto=static\nuhttpd.mwadmin.listen_http=192.168.2.1:8080\n' > "$W/uci.txt"
ok "$(hp lan ifup)" "" "static lan: nothing"
printf 'network.lan.proto=dhcp\nuhttpd.mwadmin.listen_http=192.168.20.7:8080\n' > "$W/uci.txt"
ok "$(hp lan ifup)" restart "192.168.20.7 is not 192.168.20.73 (prefix match must not count)"
grep -q "moving the panel there" "$W/log.txt"; ok $? 0 "logged"
# br-lan carries an old alias first (the case seen on Router-2): the DHCP address from netifd wins
echo 192.168.1.254 > "$W/brlan"
echo '{"up":true,"ipv4-address":[{"address":"192.168.20.73","mask":24}]}' > "$W/ifaces/lan.json"
printf 'network.lan.proto=dhcp\nuhttpd.mwadmin.listen_http=192.168.1.254:8080 192.168.1.254:80\n' > "$W/uci.txt"
ok "$(hp lan ifup)" restart "panel on the old alias: moved to the DHCP address"
printf 'network.lan.proto=dhcp\nuhttpd.mwadmin.listen_http=192.168.20.73:8080 192.168.20.73:80\n' > "$W/uci.txt"
ok "$(hp lan ifupdate)" "" "panel already on the DHCP address: nothing"
rm -f "$W/ifaces/lan.json"
# apply_ap_mode drops the fixed alias and block-page addresses
grep -A40 '^apply_ap_mode' "$PKG/lib/modeswitch.sh" | grep -q 'uci -q delete network.lan_admin'; ok $? 0 "AP mode removes lan_admin"
grep -A40 '^apply_ap_mode' "$PKG/lib/modeswitch.sh" | grep -q 'uci -q delete network.lan_block'; ok $? 0 "AP mode removes lan_block"

for f in "$PKG/lib/modeswitch.sh" "$PKG/lib/common.sh" "$PKG/lib/relay.sh" "$PKG/hotplug/94-mwlanaddr" "$PKG/init.d/mwadmin" "$PKG/cgi-bin/mwadmin"; do
    sh -n "$f"; ok $? 0 "syntax $(basename "$f")"
done
echo "PASS $pass FAIL $fail"
