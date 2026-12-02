#!/bin/bash
PKG="${PKG:-$(cd "$(dirname "$0")/../package" && pwd)}"
# Tests: node.sh node_stp, node_backhaul (from a fake kernel bridge), node_backhaul_watch (events), modeswitch mesh uplink.
T=$(cd "$(dirname "$0")" && pwd)
W=$T/bh_work; [ -d "$W" ] && find "$W" -mindepth 1 -delete; mkdir -p "$W/bin" "$W/run" "$W/sys/br/bridge" "$W/sys/br/brif" "$W/sys/net"
export W
pass=0; fail=0
ok() { if [ "$1" = "$2" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: $3 (got '$1', want '$2')"; fi; }

cat > "$W/bin/uci" <<'EOF'
#!/bin/bash
[ "$1" = "-q" ] && shift
f=$W/uci.txt; touch "$f"
case "$1" in
  get) v=$(awk -v k="$2=" 'index($0, k) == 1' "$f" | tail -n1); [ -n "$v" ] || exit 1; echo "${v#"$2="}" ;;
  set) k=${2%%=*}; v=${2#*=}; v=${v#\'}; v=${v%\'}; grep -v "^$k=" "$f" > "$f.t"; mv "$f.t" "$f"; echo "$k=$v" >> "$f" ;;
  delete) grep -v "^$2=" "$f" > "$f.t"; mv "$f.t" "$f" ;;
  show) grep "^$2\." "$f" | awk -F= '{ k=$1; v=substr($0, length(k) + 2); print k "=\x27" v "\x27" }' ;;
  commit) echo "commit $2" >> "$W/actions" ;;
esac
EOF
printf '#!/bin/bash\necho "$*" >> "$W/log.txt"\n' > "$W/bin/logger"
chmod +x "$W/bin/"*
export PATH="$W/bin:$PATH"
cat > "$W/common.sh" <<EOF
MW_RUN=$W/run
log() { logger -t mwadmin "\$*"; }
jstr() { printf '"%s":"%s"' "\$1" "\$2"; }
EOF
printf '#!/bin/bash\necho "event $*" >> "$W/actions"\n' > "$W/events.sh"
sed -e "s#^\. /usr/lib/mwadmin/common.sh#. $W/common.sh#" -e "s#sh /usr/lib/mwadmin/events.sh#sh $W/events.sh#g" "$PKG/lib/node.sh" > "$W/node.sh"
export NODE_BR=$W/sys/br NODE_NET=$W/sys/net MODE_FILE=$W/mode
. "$W/node.sh"

# --- node_stp ---
printf 'network.br_lan=device\nnetwork.br_lan.name=br-lan\nnetwork.br_lan.stp=0\n' > "$W/uci.txt"
node_stp 1 4096
ok "$(uci get network.br_lan.stp)/$(uci get network.br_lan.priority)/$(uci get network.br_lan.hello_time)/$(uci get network.br_lan.max_age)/$(uci get network.br_lan.forward_delay)" "1/4096/1/6/4" "STP on, main router"
node_stp 1
ok "$(uci get network.br_lan.priority)" 32768 "STP on, node priority"
node_stp 0
ok "$(uci get network.br_lan.stp)/$(uci -q get network.br_lan.priority || echo none)/$(uci -q get network.br_lan.max_age || echo none)" "0/none/none" "STP off clears the timers"
printf 'network.@device[0]=device\nnetwork.@device[0].name=br-lan\n' > "$W/uci.txt"
ok "$(node_brsect)" "@device[0]" "bridge found by name when not br_lan"

# --- node_backhaul ---
port() { mkdir -p "$W/sys/br/brif/$1"; echo "$2" > "$W/sys/br/brif/$1/port_no"; mkdir -p "$W/sys/net/$1"; [ "$3" = wifi ] && touch "$W/sys/net/$1/phy80211"; }
port lan1 0x1; port lan2 0x2; port wan 0x5; port phy1-mesh0 0xa wifi; port phy1-ap0 0xb wifi
echo 0 > "$W/sys/br/bridge/root_port"
ok "$(node_backhaul)" "" "root bridge (or no STP): nothing"
echo 5 > "$W/sys/br/bridge/root_port"
ok "$(node_backhaul)" "cable wan" "root port 5 = wan: by cable"
echo 10 > "$W/sys/br/bridge/root_port"
ok "$(node_backhaul)" "mesh phy1-mesh0" "root port 10 (0xa) = mesh"
ok "$(node_backhaul_text "cable lan1")" "by cable (port lan1)" "words: cable"
ok "$(node_backhaul_text "mesh phy1-mesh0")" "over the Wi-Fi mesh" "words: mesh"
rm -f "$W/sys/br/bridge/root_port"
ok "$(node_backhaul)" "" "no bridge info: nothing"

# --- node_backhaul_watch ---
: > "$W/actions"; : > "$W/log.txt"
echo router2 > "$W/mode"; echo 5 > "$W/sys/br/bridge/root_port"
node_backhaul_watch; ok "$(cat "$W/run/backhaul" 2>/dev/null)" "" "not a node: nothing recorded"
echo node > "$W/mode"
node_backhaul_watch; ok "$(cat "$W/run/backhaul")/$(wc -l < "$W/actions")" "cable wan/0" "first look: recorded, no event"
node_backhaul_watch; ok "$(wc -l < "$W/actions")" 0 "no change: no event"
echo 10 > "$W/sys/br/bridge/root_port"
node_backhaul_watch
grep -q "event add sys warn The cable to the main router stopped working" "$W/actions"; ok $? 0 "cable failed: warning event"
grep -q "now over the Wi-Fi mesh (was by cable (port wan))" "$W/log.txt"; ok $? 0 "logged"
: > "$W/actions"; echo 2 > "$W/sys/br/bridge/root_port"
node_backhaul_watch
grep -q "event add sys info The cable to the main router works again" "$W/actions"; ok $? 0 "cable back: info event"
: > "$W/actions"; echo 1 > "$W/sys/br/bridge/root_port"
node_backhaul_watch; ok "$(wc -l < "$W/actions")" 0 "cable to cable (another port): no event"

# --- modeswitch: the mesh uplink turns STP on (node priority); a plain cable AP does not ---
grep -A3 '^        mesh)     node_wifi_align' "$PKG/lib/modeswitch.sh" | grep -q 'node_stp 1 $NODE_STP_NODE'; ok $? 0 "apply_node_mode mesh: node_stp 1"
grep -A1 '^        cable)    node_wifi_align' "$PKG/lib/modeswitch.sh" | grep -q node_stp; ok $? 1 "apply_node_mode cable: no STP"
grep -q 'node_backhaul_watch' "$PKG/lib/nodewatch.sh"; ok $? 0 "nodewatch runs the watch"
for f in node.sh modeswitch.sh nodewatch.sh; do sh -n "$PKG/lib/$f"; ok $? 0 "syntax $f"; done
( cd "$PKG/www" && node -e "new Function(require('fs').readFileSync('app.js','utf8'))" ); ok $? 0 "app.js parses"
echo "PASS $pass FAIL $fail"
