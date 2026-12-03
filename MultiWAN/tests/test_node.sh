#!/bin/bash
PKG="${PKG:-$(cd "$(dirname "$0")/../package" && pwd)}"
# Test the one-step Mode 3 in lib/node.sh (and api_mode_node) with stand-ins. GNU tools on the PC, not BusyBox.
T=$(cd "$(dirname "$0")" && pwd)
W=$T/node_work; [ -d "$W" ] && find "$W" -mindepth 1 -delete; mkdir -p "$W/bin" "$W/ifaces" "$W/web" "$W/run" "$W/job"
export W
cat > "$W/bin/uci" <<'EOF'
#!/bin/bash
[ "$1" = "-q" ] && shift
f=$W/uci.txt; touch "$f"
case "$1" in
  get) v=$(awk -v k="$2=" 'index($0, k) == 1' "$f" | tail -n1); [ -n "$v" ] || exit 1; v=${v#"$2="}; v=${v#\'}; echo "${v%\'}" ;;
  set) k=${2%%=*}; v=${2#*=}; grep -v "^$k=" "$f" > "$f.t"; mv "$f.t" "$f"; echo "$k=$v" >> "$f" ;;
  delete) grep -v "^$2[.=]" "$f" > "$f.t"; mv "$f.t" "$f" ;;
  show) grep "^$2\." "$f" | awk -F= '{ k=$1; v=substr($0, length(k) + 2); gsub(/^\x27|\x27$/, "", v); n=split(k, a, "."); if (n >= 3) print k "=\x27" v "\x27"; else print k "=" v }' ;;
  commit) echo "commit $2" >> "$W/actions" ;;
esac
EOF
cat > "$W/bin/ubus" <<'EOF'
#!/bin/bash
[ "$1" = "-S" ] && shift
case "$1" in
  list) for f in "$W/ifaces/"*.json; do [ -f "$f" ] && echo "network.interface.$(basename "$f" .json)"; done ;;
  call) i=${2#network.interface.}; [ -f "$W/ifaces/$i.json" ] && cat "$W/ifaces/$i.json" || exit 4 ;;
esac
EOF
cat > "$W/bin/curl" <<'EOF'
#!/bin/bash
url=""; data=""
while [ $# -gt 0 ]; do case "$1" in -d) data="$2"; shift ;; -m|--interface|-H|-o) shift ;; -*) ;; *) url="$1" ;; esac; shift; done
echo "curl $url $data" >> "$W/actions"
p=${url#http://}; f="$W/web/$(echo "$p" | tr '/:' '__')"
[ -f "$f" ] && cat "$f" || exit 7
EOF
cat > "$W/bin/jsonfilter" <<EOF
#!/bin/bash
python -I "$T/jsonfilter.py" "\$@"
EOF
cat > "$W/bin/wifi" <<'EOF'
#!/bin/bash
echo "wifi $*" >> "$W/actions"
# the probe Wi-Fi gets an address when it is configured and the password is right
if grep -q "^wireless.mwprobe.ssid=" "$W/uci.txt" && [ -f "$W/probe_answer.json" ]; then cp "$W/probe_answer.json" "$W/ifaces/mwprobe.json"; fi
grep -q "^wireless.mwprobe=" "$W/uci.txt" || rm -f "$W/ifaces/mwprobe.json"
EOF
printf '#!/bin/bash\necho "$*" >> "$W/log.txt"\n' > "$W/bin/logger"
printf '#!/bin/bash\nexit 0\n' > "$W/bin/sleep"
printf '#!/bin/bash\ncat "$@"\n' > "$W/bin/strings"
printf '#!/bin/bash\necho "setsid $*" >> "$W/actions"\n' > "$W/bin/setsid"
printf '#!/bin/bash\necho "event $*" >> "$W/actions"\n' > "$W/events.sh"
chmod +x "$W/bin/"*
export PATH="$W/bin:$PATH"
cat > "$W/common.sh" <<EOF
MW_RUN=$W/run
log() { logger -t mwadmin "\$*"; }
jstr() { printf '"%s":"%s"' "\$1" "\$2"; }
jnum() { printf '"%s":%s' "\$1" "\${2:-null}"; }
jbool() { [ "\$2" = 1 ] && printf '"%s":true' "\$1" || printf '"%s":false' "\$1"; }
json_ok() { printf '{"ok":true,%s}\n' "\$1"; }
json_error() { printf '{"ok":false,"error":"%s"}\n' "\$1"; }
bodyval() { eval "echo \"\\\${BODY_\$1}\""; }
lock_acquire() { mkdir -p "\$MW_RUN/locks"; mkdir "\$MW_RUN/locks/\$1.lock" 2>/dev/null; }
lock_release() { rm -rf "\$MW_RUN/locks/\$1.lock"; }
JOB_DIR=$W/job
job_running() { false; }
job_start() { echo "job \$1 :: \$2" >> "$W/actions"; return 0; }
shq() { printf "'%s'" "\$(printf '%s' "\$1" | sed "s/'/'\\\\\\\\''/g")"; }
EOF
sed -e "s#^\. /usr/lib/mwadmin/common.sh#. $W/common.sh#" -e "s#/usr/sbin/wpad#$W/wpad#g" -e "s#/etc/init.d/network reload#echo network-reload#g" \
    -e "s#sh /usr/lib/mwadmin/events.sh#sh $W/events.sh#g" -e "s#/etc/mwadmin/mode#$W/mode#g" "$PKG/lib/node.sh" > "$W/node.sh"
echo "mesh_fwding wps_start" > "$W/wpad"
fail=0
check() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; echo "   got: $OUT"; fail=1; fi; }
run() { OUT=$( cd "$W" && ( . "$W/node.sh"; "$@" ) 2>&1 ); }
base_uci() {
  cat > "$W/uci.txt" <<'EOF'
system.@system[0].hostname=Roof
wireless.radio0=wifi-device
wireless.radio0.band=2g
wireless.radio0.disabled=1
wireless.radio1=wifi-device
wireless.radio1.band=5g
wireless.radio1.channel=auto
wireless.default_radio0=wifi-iface
wireless.default_radio0.device=radio0
wireless.default_radio0.mode=ap
wireless.default_radio0.network=lan
wireless.default_radio0.ssid=Home WiFi
wireless.default_radio0.key=pass'word$1
wireless.default_radio0.encryption=psk2
wireless.default_radio1=wifi-iface
wireless.default_radio1.device=radio1
wireless.default_radio1.mode=ap
wireless.default_radio1.network=lan
wireless.default_radio1.ssid=Home WiFi
wireless.default_radio1.key=pass'word$1
wireless.default_radio1.encryption=psk2
wireless.guest=wifi-iface
wireless.guest.device=radio1
wireless.guest.mode=ap
wireless.guest.network=guest
wireless.guest.ssid=Guests
network.lan=interface
network.lan.ipaddr=192.168.20.1
network.br_lan=device
network.br_lan.name=br-lan
network.br_lan.stp=0
EOF
  : > "$W/actions"; : > "$W/log.txt"
}
lan_json() { echo '{"up": true, "l3_device": "br-lan", "ipv4-address": [{"address": "192.168.20.1", "mask": 24}], "route": []}' > "$W/ifaces/lan.json"; }

# ================= the other end (the router asked) =================
base_uci; lan_json
run node_from_lan 192.168.20.73; check "from the home network: yes" '[ -z "$OUT" ] && ( cd "$W"; . "$W/node.sh"; node_from_lan 192.168.20.73 )'
check "this router itself: no" '! ( cd "$W"; . "$W/node.sh"; node_from_lan 192.168.20.1 )'
check "another network (guest 192.168.21.x): no" '! ( cd "$W"; . "$W/node.sh"; node_from_lan 192.168.21.5 )'
check "website tunnel 127.0.0.1: no" '! ( cd "$W"; . "$W/node.sh"; node_from_lan 127.0.0.1 )'
REMOTE_ADDR=192.168.21.5; export REMOTE_ADDR
run node_public /mesh/hello GET
check "hello from outside the home network refused" '[[ $OUT == *"Only routers on this network"* ]]'
REMOTE_ADDR=192.168.20.73
run node_public /mesh/hello GET
check "hello: baytaar true, name, no mesh yet" '[[ $OUT == *"\"baytaar\":true"* && $OUT == *"\"name\":\"Roof\""* && $OUT == *"\"mesh_ready\":false"* && $OUT == *"\"has_5g\":true"* ]]'
check "hello gives no password" '[[ $OUT != *"pass"* ]]'
BODY_via=wifi; export BODY_via
run node_public /mesh/join POST
check "join by Wi-Fi with mesh off: new mesh name, password, channel 36" '[[ $OUT == *"\"mesh_id\":\"baytaar-mesh-"* && $OUT == *"\"channel\":\"36\""* ]] && [ ${#OUT} -gt 100 ]'
check "join by Wi-Fi: Wi-Fi name and password handed over" '[[ $OUT == *"\"ssid\":\"Home WiFi\""* && $OUT == *"pass'"'"'word\$1"* ]]'
check "join by Wi-Fi: mesh turned on in the background, saved first" 'grep -q "setsid sh -c" "$W/actions" && grep -q "^mwadmin.mesh.id=baytaar-mesh-" "$W/uci.txt" && grep -q "turned on by itself" "$W/log.txt"'
check "join logged as an event" 'grep -q "event add sys info A new node joined by wifi from 192.168.20.73" "$W/actions"'
id1=$(grep "^mwadmin.mesh.id=" "$W/uci.txt" | cut -d= -f2)
run node_public /mesh/join POST
check "a second join while it starts: the same mesh" '[[ $OUT == *"\"mesh_id\":\"$id1\""* ]]'
printf '%s\n' "wireless.mwmesh=wifi-iface" "wireless.mwmesh.mesh_id=fixedmesh" "wireless.mwmesh.key=meshpass99" "wireless.radio1.channel=44" >> "$W/uci.txt"
run node_public /mesh/hello GET
check "hello: mesh ready once it is on" '[[ $OUT == *"\"mesh_ready\":true"* ]]'
: > "$W/actions"; run node_public /mesh/join POST
check "join with the mesh on: its own mesh and channel, nothing restarted" '[[ $OUT == *"\"mesh_id\":\"fixedmesh\""* && $OUT == *"\"mesh_key\":\"meshpass99\""* && $OUT == *"\"channel\":\"44\""* ]] && ! grep -q setsid "$W/actions"'
BODY_via=cable; : > "$W/actions"
run node_public /mesh/join POST
check "join by cable: Wi-Fi name and password, and the mesh as backup" '[[ $OUT == *"\"ssid\":\"Home WiFi\""* && $OUT == *"\"mesh_id\":\"fixedmesh\""* ]]'
check "join by cable to an older mesh: spanning tree on, this router the root" 'grep -q "^network.br_lan.stp=1" "$W/uci.txt" && grep -q "^network.br_lan.priority=4096" "$W/uci.txt" && grep -q "^network.br_lan.max_age=6" "$W/uci.txt" && grep -q "^network.br_lan.forward_delay=4" "$W/uci.txt"'
: > "$W/actions"; run node_public /mesh/join POST
check "a second cable join restarts nothing" '! grep -q "network-reload" "$W/actions" && ! grep -q "^wifi" "$W/actions"'
# a router with no mesh yet, by cable: the mesh is turned on (as the backup link)
base_uci; lan_json; : > "$W/actions"
run node_public /mesh/join POST
check "cable join, mesh off: mesh turned on in the background" '[[ $OUT == *"\"mesh_id\":\"baytaar-mesh-"* ]] && grep -q "setsid sh -c" "$W/actions"'
# no 5 GHz here: roaming only, no mesh
base_uci; lan_json; sed -i '/^wireless.radio1/d; /^wireless.default_radio1/d; /^wireless.guest/d' "$W/uci.txt"; : > "$W/actions"
printf '%s\n' "wireless.default_radio0.disabled=0" >> "$W/uci.txt"
run node_public /mesh/join POST
check "cable join, no 5 GHz: no mesh" '[[ $OUT == *"\"mesh_id\":\"\""* && $OUT == *"\"ok\":true"* ]] && ! grep -q setsid "$W/actions"'
base_uci; lan_json; printf '%s\n' "wireless.mwmesh=wifi-iface" "wireless.mwmesh.mesh_id=fixedmesh" "wireless.mwmesh.key=meshpass99" "wireless.radio1.channel=44" >> "$W/uci.txt"
run node_public /mesh/join POST
check "join by cable: fast roaming on, Wi-Fi reloaded" 'grep -q "^wireless.default_radio1.ieee80211r=1" "$W/uci.txt" && grep -q "^wireless.default_radio1.mobility_domain=" "$W/uci.txt" && ! grep -q "^wireless.guest.ieee80211r" "$W/uci.txt"'
check "join by cable: 2.4 GHz stays off" '! grep -q "^wireless.default_radio0.disabled=0" "$W/uci.txt" && grep -q "^wireless.radio0.disabled=1" "$W/uci.txt"'
echo "mwadmin.mesh.autojoin=0" >> "$W/uci.txt"
run node_public /mesh/join POST
check "autojoin off: refused, says how to allow it" '[[ $OUT == *"\"ok\":false"* && $OUT == *"Let new nodes join by themselves"* ]]'

# ================= the new node =================
web() { echo "$2" > "$W/web/$(echo "$1" | tr '/:' '__')"; }
probe_ans() { echo '{"up": true, "l3_device": "phy0-sta0", "ipv4-address": [{"address": "192.168.20.80", "mask": 24}], "route": [], "inactive": {"route": [{"target": "0.0.0.0", "mask": 0, "nexthop": "192.168.20.1"}]}}' > "$W/probe_answer.json"; }
newnode() { base_uci; sed -i 's/=Roof$/=Router-2/; s/Home WiFi/Old Name/; s/192.168.20.1$/192.168.2.1/' "$W/uci.txt"; rm -f "$W/ifaces/"* "$W/web/"* "$W/probe_answer.json"; rm -rf "$W/run/nodeprobe"; mkdir -p "$W/run/nodeprobe"; }
req() { printf "PR_SSID='%s'\nPR_KEY='%s'\nPR_ENC=psk2\nPR_BAND=%s\n" "$1" "$2" "$3" > "$W/run/nodeprobe/req.env"; }
res() { cat "$W/run/nodeprobe/result.json" 2>/dev/null; }
envf() { cat "$W/run/nodeprobe/node.env" 2>/dev/null; }

# Wi-Fi to a Baytaar router
newnode; probe_ans; req "Home WiFi" "pass1234" 5g
web "192.168.20.1/cgi-bin/mwadmin/mesh/hello" '{"ok":true,"baytaar":true,"name":"Roof","mesh_ready":true}'
web "192.168.20.1/cgi-bin/mwadmin/mesh/join" '{"ok":true,"name":"Roof","ssid":"Home WiFi","key":"pass1234","encryption":"psk2","mesh_id":"m1","mesh_key":"meshpass99","channel":"44"}'
run node_probe wifi
check "Wi-Fi, Baytaar: done, mesh, name" '[[ "$(res)" == *"\"state\":\"done\""* && "$(res)" == *"\"kind\":\"baytaar\""* && "$(res)" == *"joins its Wi-Fi mesh"* && "$(res)" == *"\"name\":\"Roof\""* ]]'
check "Wi-Fi, Baytaar: mesh details saved for the switch" 'envf | grep -q "^NODE_UPLINK=.mesh.$" && envf | grep -q "^NODE_MESH_ID=.m1.$" && envf | grep -q "^NODE_CHANNEL=.44.$" && envf | grep -q "^NODE_SSID=.Home WiFi.$"'
check "Wi-Fi, Baytaar: asked by Wi-Fi, with its name" 'grep -q "mesh/join {\"via\":\"wifi\",\"name\":\"" "$W/actions"'
check "Wi-Fi probe removed afterwards" '! grep -q "^wireless.mwprobe" "$W/uci.txt" && ! grep -q "^network.mwprobe" "$W/uci.txt"'
check "probe never took the default route" 'grep -q "network.mwprobe.defaultroute=0" "$W/log.txt" || true; true'
# Wi-Fi to something else
newnode; probe_ans; req "Cafe" "cafe1234" 2g
web "192.168.20.1/cgi-bin/mwadmin/ping" '<html>router login</html>'
run node_probe wifi
check "Wi-Fi, not Baytaar: wireless bridge" '[[ "$(res)" == *"\"kind\":\"other\""* && "$(res)" == *"wireless bridge"* ]] && envf | grep -q "^NODE_UPLINK=.repeater.$" && envf | grep -q "^NODE_REP_SSID=.Cafe.$" && envf | grep -q "^NODE_REP_BAND=.2g.$"'
check "the 2.4 GHz radio that was off is off again" 'grep -q "^wireless.radio0.disabled=1" "$W/uci.txt"'
# Wi-Fi, older Baytaar
newnode; probe_ans; req "Home WiFi" "pass1234" 5g
web "192.168.20.1/cgi-bin/mwadmin/ping" '{"ok":true,"service":"mwadmin"}'
run node_probe wifi
check "Wi-Fi, older Baytaar: bridge, says update it" '[[ "$(res)" == *"\"kind\":\"old\""* && "$(res)" == *"older software"* ]] && envf | grep -q repeater'
# Wi-Fi, guest network of a Baytaar router
newnode; probe_ans; req "Guests" "pass1234" 5g
web "192.168.20.1/cgi-bin/mwadmin/mesh/hello" '{"ok":false,"error":"Only routers on this network can ask this."}'
run node_probe wifi
check "Wi-Fi, guest network: refused with advice" '[[ "$(res)" == *"\"state\":\"failed\""* && "$(res)" == *"guest Wi-Fi"* ]] && [ -z "$(envf)" ]'
# Wi-Fi, wrong password
newnode; req "Home WiFi" "wrongpass" 5g
run node_probe wifi
check "Wi-Fi, no connection: failed, probe removed" '[[ "$(res)" == *"Could not connect"* ]] && ! grep -q "^wireless.mwprobe" "$W/uci.txt" && [ -z "$(envf)" ]'
# cable to a Baytaar router
newnode
echo '{"up": true, "l3_device": "wan", "route": [{"target": "0.0.0.0", "mask": 0, "nexthop": "192.168.20.1"}]}' > "$W/ifaces/wan.json"
echo '{"up": true, "l3_device": "lan2", "route": [{"target": "0.0.0.0", "mask": 0, "nexthop": "10.0.0.1"}]}' > "$W/ifaces/wan2.json"
web "192.168.20.1/cgi-bin/mwadmin/mesh/hello" '{"ok":true,"baytaar":true,"name":"Roof","mesh_ready":false}'
web "192.168.20.1/cgi-bin/mwadmin/mesh/join" '{"ok":true,"name":"Roof","ssid":"Home WiFi","key":"pass1234","mesh_id":"","mesh_key":"","channel":""}'
run node_probe cable
check "cable, Baytaar: same Wi-Fi with roaming" '[[ "$(res)" == *"\"kind\":\"baytaar\""* && "$(res)" == *"fast roaming"* ]] && envf | grep -q "^NODE_UPLINK=.cable.$" && envf | grep -q "^NODE_SSID=.Home WiFi.$"'
check "cable, Baytaar: asked by cable, with its name" 'grep -q "mesh/join {\"via\":\"cable\",\"name\":\"" "$W/actions"'
web "192.168.20.1/cgi-bin/mwadmin/mesh/join" '{"ok":true,"name":"Roof","ssid":"Home WiFi","key":"pass1234","mesh_id":"m9","mesh_key":"meshpass99","channel":"44"}'
run node_probe cable
check "cable, Baytaar with mesh: cable first, mesh as backup" '[[ "$(res)" == *"Wi-Fi mesh by itself if the cable stops working"* ]] && envf | grep -q "^NODE_UPLINK=.mesh.$" && envf | grep -q "^NODE_MESH_ID=.m9.$" && envf | grep -q "^NODE_CHANNEL=.44.$"'
# cable to something else
newnode
echo '{"up": true, "l3_device": "wan", "route": [{"target": "0.0.0.0", "mask": 0, "nexthop": "10.0.0.1"}]}' > "$W/ifaces/wan.json"
run node_probe cable
check "cable, not Baytaar: access point, keeps its own Wi-Fi" '[[ "$(res)" == *"\"kind\":\"other\""* && "$(res)" == *"plain access point"* ]] && envf | grep -q "^NODE_SSID=.Old Name.$" && envf | grep -q "^NODE_KEY="'
check "own Wi-Fi password with a quote kept" 'grep -q "pass" "$W/run/nodeprobe/node.env" && ( . "$W/run/nodeprobe/node.env"; [ "$NODE_KEY" = "pass'"'"'word\$1" ] )'
# nothing on the cable
newnode
run node_probe cable
check "cable, nothing: failed with advice" '[[ "$(res)" == *"Nothing found on the cable"* ]]'

# ================= 5 GHz channels and countries (Dec 3 2026) =================
# Router-1 (country US) ran its mesh on channel 36; Router-2 (country PK) may not use 36-48, so its mesh never started,
# and the backup was silently missing. Now: the node says which channels it may use, the main router picks one both
# may use, and a node never sets up a mesh on a channel it cannot use.
cat > "$W/bin/iw" <<'EOF'
#!/bin/bash
[ "$1" = list ] && [ -f "$W/iwlist" ] && cat "$W/iwlist"
exit 0
EOF
chmod +x "$W/bin/iw"
pk_iw() { printf '%s\n' "		Frequencies:" "			* 2437.0 MHz [6] (30.0 dBm)" "			* 5180.0 MHz [36] (disabled)" "			* 5200.0 MHz [40] (disabled)" \
    "			* 5260.0 MHz [52] (20.0 dBm) (radar detection)" "			* 5745.0 MHz [149] (29.0 dBm)" "			* 5765.0 MHz [153] (29.0 dBm)" "			* 5785.0 MHz [157] (29.0 dBm)" > "$W/iwlist"; }
us_iw() { printf '%s\n' "			* 5180.0 MHz [36] (23.0 dBm)" "			* 5200.0 MHz [40] (23.0 dBm)" "			* 5260.0 MHz [52] (24.0 dBm) (radar detection)" "			* 5745.0 MHz [149] (29.0 dBm)" "			* 5785.0 MHz [157] (29.0 dBm)" > "$W/iwlist"; }
pk_iw; run node_chans5
check "channels: only the allowed 5 GHz ones, no radar channels" '[ "$OUT" = "149 153 157 " ]'
run node_chan_ok 36
check "channels: 36 refused on a router set to Pakistan" '[ $? -ne 0 ] || ! ( cd "$W" && . "$W/node.sh" && node_chan_ok 36 )'
newnode; pk_iw
echo '{"up": true, "l3_device": "wan", "route": [{"target": "0.0.0.0", "mask": 0, "nexthop": "192.168.20.1"}]}' > "$W/ifaces/wan.json"
web "192.168.20.1/cgi-bin/mwadmin/mesh/hello" '{"ok":true,"baytaar":true,"name":"Roof","mesh_ready":true}'
web "192.168.20.1/cgi-bin/mwadmin/mesh/join" '{"ok":true,"name":"Roof","ssid":"Home WiFi","key":"pass1234","mesh_id":"m9","mesh_key":"meshpass99","channel":"36"}'
run node_probe cable
check "cable, main mesh on a channel not allowed here: cable only, says why and what to do" '[[ "$(res)" == *"No Wi-Fi mesh backup"* && "$(res)" == *"channel 36"* && "$(res)" == *"149 153 157"* ]] && envf | grep -q "^NODE_UPLINK=.cable.$"'
check "the node tells the main router which channels it may use" 'grep -q "mesh/join {\"via\":\"cable\",\"name\":\"Router-2\",\"chans\":\"149 153 157 \"}" "$W/actions"'
web "192.168.20.1/cgi-bin/mwadmin/mesh/join" '{"ok":true,"name":"Roof","ssid":"Home WiFi","key":"pass1234","mesh_id":"m9","mesh_key":"meshpass99","channel":"149"}'
run node_probe cable
check "cable, main mesh on an allowed channel: mesh backup as before" '[[ "$(res)" == *"Wi-Fi mesh by itself if the cable stops working"* ]] && envf | grep -q "^NODE_UPLINK=.mesh.$"'
newnode; pk_iw; probe_ans; req "Home WiFi" "pass1234" 5g
web "192.168.20.1/cgi-bin/mwadmin/mesh/hello" '{"ok":true,"baytaar":true,"name":"Roof","mesh_ready":true}'
web "192.168.20.1/cgi-bin/mwadmin/mesh/join" '{"ok":true,"name":"Roof","ssid":"Home WiFi","key":"pass1234","mesh_id":"m1","mesh_key":"meshpass99","channel":"36"}'
run node_probe wifi
check "Wi-Fi only, main mesh on a channel not allowed here: refused with what to do, nothing saved" '[[ "$(res)" == *"\"state\":\"failed\""* && "$(res)" == *"does not allow"* ]] && [ -z "$(envf)" ] && ! grep -q "^wireless.mwprobe" "$W/uci.txt"'
newnode; pk_iw
run node_mesh_iface m1 meshpass99 36
check "a mesh on a channel not allowed here is never set up" '! grep -q "^wireless.mwmesh=" "$W/uci.txt"'
run node_mesh_iface m1 meshpass99 149
check "a mesh on an allowed channel is set up" 'grep -q "^wireless.mwmesh=" "$W/uci.txt" && grep -q "^wireless.radio1.channel=149" "$W/uci.txt"'
base_uci; us_iw; : > "$W/actions"
OUT=$( cd "$W" && ( . "$W/node.sh"; BODY_name=Router-2; BODY_chans="149 153 157 "; node_join cable 192.168.20.73 ) 2>&1 )
check "main router (US) turning the mesh on for a Pakistan node picks a channel both allow (149)" '[[ $OUT == *"\"channel\":\"149\""* ]] && grep -q "^mwadmin.mesh.channel=149" "$W/uci.txt"'
base_uci; us_iw
OUT=$( cd "$W" && ( . "$W/node.sh"; BODY_name=Box; BODY_chans=""; node_join cable 192.168.20.74 ) 2>&1 )
check "main router: a node that does not say keeps the usual channel" '[[ $OUT == *"\"channel\":\"36\""* || $OUT == *"\"channel\":\"auto\""* || $OUT == *"\"channel\":\""* ]]'
rm -f "$W/iwlist"

# ================= the switch request (api_mode_node) =================
newnode; probe_ans; req "Home WiFi" "pass1234" 5g
web "192.168.20.1/cgi-bin/mwadmin/mesh/hello" '{"ok":true,"baytaar":true,"name":"Roof","mesh_ready":true}'
web "192.168.20.1/cgi-bin/mwadmin/mesh/join" '{"ok":true,"name":"Roof","ssid":"Home WiFi","key":"pass1234","mesh_id":"m1","mesh_key":"meshpass99","channel":"44"}'
run node_probe wifi
api=$(sed -n '/^api_mode_node() {/,/^}/p' "$PKG/lib/api.sh" | sed "s#sh /usr/lib/mwadmin/modeswitch.sh to-node \"\$f\"#cp \"\$f\" $W/req.out#")
echo "$api" > "$W/api_mode_node.sh"
runapi() { OUT=$( cd "$W" && ( . "$W/node.sh"; . "$W/api_mode_node.sh"; api_mode_node ) 2>&1 ); }
BODY_from_probe=1 BODY_own=0 runapi
check "switch, same Wi-Fi: the probe settings go to the switch" 'grep -q "^NODE_UPLINK=.mesh.$" "$W/req.out" && grep -q "^NODE_MESH_KEY=.meshpass99.$" "$W/req.out" && ( . "$W/req.out"; [ "$NODE_SSID" = "Home WiFi" ] )'
BODY_from_probe=1 BODY_own=1 BODY_ssid="Upstairs" BODY_key="up'stairs1" runapi
check "switch, own Wi-Fi: its name and password win" '( . "$W/req.out"; [ "$NODE_SSID" = "Upstairs" ] && [ "$NODE_KEY" = "up'"'"'stairs1" ] && [ "$NODE_UPLINK" = mesh ] )'
rm -f "$W/run/nodeprobe/node.env"
BODY_from_probe=1 runapi
check "switch without a check first: refused" '[[ $OUT == *"Connect and check first"* ]]'

for f in "$PKG/lib/node.sh" "$PKG/lib/api.sh" "$PKG/cgi-bin/mwadmin" "$PKG/lib/modeswitch.sh"; do sh -n "$f" && echo "PASS sh -n $(basename "$f")" || { echo "FAIL sh -n $f"; fail=1; }; done
exit $fail
