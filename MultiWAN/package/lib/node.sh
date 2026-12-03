#!/bin/sh
# node.sh - mode 3 (node) and the Wi-Fi pieces it needs (docs/14).
#
#   Mode 3 replaces "Router 2 with DHCP off". A node adds Wi-Fi to Router 2's network; it hands out no addresses, does no
#   routing, and broadcasts the SAME Wi-Fi name and password as Router 2 with fast roaming (802.11r/v), so phones move
#   between Router 2 and the nodes without dropping. Its uplink, chosen per node:
#     cable     any port to Router 2 (or to a switch behind it)
#     mesh      an encrypted 802.11s link on 5 GHz to Router 2 (Router 2 turns on "Mesh for nodes", node_mesh_root)
#     repeater  joins ANY nearby Wi-Fi as a client (picked from a scan, or typed) and passes it through (relayd), so
#               devices get their addresses from that network; own Wi-Fi name, or the same as the source
#
# Sourced by modeswitch.sh (the switch itself, with its 90 s rollback) and api.sh (scan, mesh-root settings).
# MW_DRY / MW_UCI_DIR (see modeswitch.sh) make every change land on a copy of the settings only.

. /usr/lib/mwadmin/common.sh
type uci >/dev/null 2>&1 || true

# ---- helpers -------------------------------------------------------------------------------------------------------------
node_md() { printf '%s' "$1" | md5sum | cut -c1-4; }           # 802.11r mobility domain: the same for the same Wi-Fi name

node_radio_of_band() {     # 2g | 5g -> radio section name (wifi-device)
    local want="$1" s b
    for s in $(uci -q show wireless | sed -n "s/^wireless\.\([a-z0-9_]*\)=wifi-device$/\1/p"); do
        b=$(uci -q get wireless.$s.band)
        [ -z "$b" ] && case "$(uci -q get wireless.$s.hwmode)" in *a) b=5g ;; *) b=2g ;; esac
        [ "$b" = "$want" ] && { echo "$s"; return 0; }
    done
    return 1
}

# 5 GHz channels this router's country setting lets it use, without radar checks: "36 40 44 48 149 ..." (empty when
# iw cannot tell: then nothing is refused). Every member of a mesh must use the same channel, and countries differ:
# Pakistan allows 149-165 but not 36-48, so a mesh on 36 could never start on a router set to Pakistan (Dec 3 2026).
node_chans5() {
    iw list 2>/dev/null | awk '/MHz \[[0-9]+\]/ && $0 !~ /disabled|no IR|radar/ { f = $2 + 0; if (f >= 5000 && f < 5900) { c = $4; gsub(/[^0-9]/, "", c); print c } }' | sort -un | tr '\n' ' '
}
node_chan_ok() {           # <channel> [allowed list, default this router's]: 0 when the channel may be used
    local l="${2-$(node_chans5)}"
    [ -n "$l" ] || return 0
    case " $l " in *" $1 "*) return 0 ;; esac
    return 1
}
node_pick_chan() {         # <preferred> [the other router's allowed list]: a 5 GHz channel both may use
    local c mine; mine=$(node_chans5)
    for c in "$1" 36 149 44 157 40 153 48 161; do
        case "$c" in ''|*[!0-9]*) continue ;; esac
        node_chan_ok "$c" "$mine" && node_chan_ok "$c" "$2" && { echo "$c"; return 0; }
    done
    echo "${1:-36}"; return 1
}
node_country() { uci -q get wireless.$(node_radio_of_band 5g).country 2>/dev/null; }

node_ap_ifaces() { uci -q show wireless | sed -n "s/^wireless\.\([a-z0-9_]*\)\.mode='ap'$/\1/p" | grep -v guest; }

# Every access point: this Wi-Fi name and password, fast roaming on (same mobility domain on every router with this name)
node_wifi_align() {        # <ssid> <key>
    local ssid="$1" key="$2" s md
    md=$(node_md "$ssid")
    for s in $(node_ap_ifaces); do
        [ -n "$ssid" ] && uci set wireless.$s.ssid="$ssid"
        if [ -n "$key" ]; then
            uci set wireless.$s.key="$key"
            case "$(uci -q get wireless.$s.encryption)" in ''|none|open) uci set wireless.$s.encryption='psk2' ;; esac
        fi
        uci set wireless.$s.network='lan'
        uci set wireless.$s.ieee80211r='1'
        uci set wireless.$s.mobility_domain="$md"
        uci set wireless.$s.ft_over_ds='0'
        uci set wireless.$s.ft_psk_generate_local='1'
        uci set wireless.$s.bss_transition='1'
        uci set wireless.$s.disabled='0'
    done
}

# The Wi-Fi package with mesh support (it replaces the basic one: same daemon, more features)
node_has_mesh() { strings /usr/sbin/wpad 2>/dev/null | grep -q 'mesh_fwding\|MESH_GROUP_ADD'; }
node_pkg() {               # <what: mesh|relay>  -> 0 when present or installed
    case "$1" in
        mesh)  node_has_mesh && return 0
               [ -n "$MW_DRY" ] && return 0
               if command -v apk >/dev/null 2>&1; then
                   apk update >/dev/null 2>&1; apk del wpad-basic-mbedtls >/dev/null 2>&1; apk add wpad-mesh-mbedtls >/dev/null 2>&1 || apk add wpad-basic-mbedtls >/dev/null 2>&1
               else
                   opkg update >/dev/null 2>&1; opkg remove wpad-basic-mbedtls >/dev/null 2>&1; opkg install wpad-mesh-mbedtls >/dev/null 2>&1 || opkg install wpad-basic-mbedtls >/dev/null 2>&1
               fi
               node_has_mesh ;;
        relay) [ -x /usr/sbin/relayd ] && return 0
               [ -n "$MW_DRY" ] && return 0
               if command -v apk >/dev/null 2>&1; then apk update >/dev/null 2>&1; apk add relayd >/dev/null 2>&1
               else opkg update >/dev/null 2>&1; opkg install relayd >/dev/null 2>&1; fi
               [ -x /usr/sbin/relayd ] ;;
    esac
}

# ---- the 802.11s link ------------------------------------------------------------------------------------------------------
node_mesh_iface() {        # <mesh id> <mesh password> <5 GHz channel>: 1 = no 5 GHz radio, 2 = channel not allowed here
    local r; r=$(node_radio_of_band 5g) || return 1
    node_chan_ok "${3:-36}" || { log "mesh: channel ${3:-36} is not allowed by this router's country setting ($(node_country)); allowed: $(node_chans5)"; return 2; }
    uci set wireless.$r.channel="${3:-36}"           # every member of a mesh must be on the same channel
    uci set wireless.$r.disabled='0'
    uci set wireless.mwmesh='wifi-iface'
    uci set wireless.mwmesh.device="$r"
    uci set wireless.mwmesh.mode='mesh'
    uci set wireless.mwmesh.mesh_id="$1"
    uci set wireless.mwmesh.encryption='sae'
    uci set wireless.mwmesh.key="$2"
    uci set wireless.mwmesh.network='lan'
    uci set wireless.mwmesh.mesh_fwding='1'
    uci set wireless.mwmesh.mesh_rssi_threshold='0'
    uci set wireless.mwmesh.disabled='0'
}

# Router 2 (or a main router) as the mesh root: the same link for wireless nodes, and fast roaming on its own Wi-Fi.
# Live, no mode change: only the Wi-Fi restarts. on=0 takes the mesh link away again (roaming stays on, it is harmless).
node_mesh_root() {         # <on 1|0> <mesh id> <mesh password> <channel>
    if [ "$1" = "1" ]; then
        [ ${#3} -ge 8 ] || { json_error "The mesh password needs at least 8 characters."; return 1; }
        node_pkg mesh || { json_error "Could not install the Wi-Fi mesh software (wpad-mesh-mbedtls). Is the router online?"; return 1; }
        # fast roaming on this router's own Wi-Fi (its name, password and on/off stay as they are)
        node_roaming_on
        node_mesh_iface "$2" "$3" "$4"
        case $? in
            0) ;;
            2) json_error "This router's country setting ($(node_country)) does not allow 5 GHz channel ${4:-36}. Choose one of: $(node_chans5)"; return 1 ;;
            *) json_error "This router has no 5 GHz radio for the mesh."; return 1 ;;
        esac
        uci set mwadmin.mesh='mesh'; uci set mwadmin.mesh.enabled='1'; uci set mwadmin.mesh.id="$2"; uci set mwadmin.mesh.channel="${4:-36}"
        # a node may be linked by cable too: spanning tree, with this router as the root (see node_stp)
        [ "$(cat /etc/mwadmin/mode 2>/dev/null)" = node ] || node_stp 1 $NODE_STP_ROOT
    else
        uci -q delete wireless.mwmesh
        uci set mwadmin.mesh='mesh'; uci set mwadmin.mesh.enabled='0'
        [ "$(cat /etc/mwadmin/mode 2>/dev/null)" = node ] || node_stp 0
    fi
    uci commit wireless; uci commit mwadmin; uci commit network
    # network reload: the bridge picks up spanning tree (a few seconds' pause on the home ports, once)
    [ -n "$MW_DRY" ] || ( sleep 1; /etc/init.d/network reload; wifi reload ) >/dev/null 2>&1 &
    json_ok "$(jstr message "$([ "$1" = 1 ] && echo 'Mesh for nodes is on. Wireless nodes join with the mesh name and password shown here.' || echo 'Mesh for nodes is off.')")"
}

node_mesh_get() {
    local s r; s=$(node_ap_ifaces | head -n1); r=$(node_radio_of_band 5g)
    json_ok "$(jbool enabled "$([ "$(uci -q get mwadmin.mesh.enabled)" = 1 ] && [ -n "$(uci -q get wireless.mwmesh)" ] && echo 1 || echo 0)"),$(jstr id "$(uci -q get wireless.mwmesh.mesh_id)"),$(jstr key "$(uci -q get wireless.mwmesh.key)"),$(jstr channel "$(uci -q get wireless.${r:-x}.channel)"),$(jstr ssid "$(uci -q get wireless.$s.ssid)"),$(jbool roaming "$([ "$(uci -q get wireless.$s.ieee80211r)" = 1 ] && echo 1 || echo 0)"),$(jbool has_5g "$([ -n "$r" ] && echo 1 || echo 0)"),$(jbool mesh_software "$(node_has_mesh && echo 1 || echo 0)"),$(jnum peers "$(node_mesh_peers)"),$(jbool autojoin "$([ "$(uci -q get mwadmin.mesh.autojoin)" = 0 ] && echo 0 || echo 1)"),$(jstr backhaul "$(node_backhaul)")"
}

# ---- wired backhaul with the Wi-Fi mesh as backup (Dec 2 2026) ------------------------------------------------------------
# A node can be linked to its main router by cable AND by the Wi-Fi mesh at the same time. Both in one bridge would be a
# loop, so the home bridge runs spanning tree (STP) on the main router and on every node: the bridges send each other a
# hello every second over every link, and each node uses its best link to the main router (a cable, cost 4-19, always
# beats the mesh, 100) and blocks the other. A cable that is pulled out is noticed at once; a cable that stays plugged
# in but carries nothing (a dead switch, a broken wire) is noticed when 6 seconds of hellos are missing. The mesh then
# takes over after 2 x 4 seconds (listening, learning). When the cable works again it takes over the same way.
# No extra pinging: the hellos ARE the check. The main router gets the lowest priority, so it is always the root.
NODE_STP_ROOT=4096
NODE_STP_NODE=32768
node_brsect() {            # the uci section of the br-lan device
    if [ "$(uci -q get network.br_lan.name)" = "br-lan" ]; then echo br_lan; return; fi
    uci -q show network | sed -n "s/^network\.\([^.]*\)\.name='br-lan'$/\1/p" | head -n1
}
node_stp() {               # <1|0> [priority]: spanning tree on the home bridge
    local d; d=$(node_brsect); [ -n "$d" ] || return 1
    if [ "$1" = "1" ]; then
        uci set network.$d.stp='1'
        uci set network.$d.hello_time='1'
        uci set network.$d.max_age='6'
        uci set network.$d.forward_delay='4'
        uci set network.$d.priority="${2:-$NODE_STP_NODE}"
    else
        uci set network.$d.stp='0'
        uci -q delete network.$d.hello_time; uci -q delete network.$d.max_age
        uci -q delete network.$d.forward_delay; uci -q delete network.$d.priority
    fi
    return 0
}
# What links this node to the main router now: "cable <port>", "mesh <interface>", or nothing (not a node, no STP yet,
# or this bridge is the root itself). From the kernel bridge: its root port is the link it uses.
NODE_BR=${NODE_BR:-/sys/class/net/br-lan}
NODE_NET=${NODE_NET:-/sys/class/net}
node_backhaul() {
    local rp p n
    rp=$(cat "$NODE_BR/bridge/root_port" 2>/dev/null)
    case "$rp" in ''|0|*[!0-9]*) return 0 ;; esac
    for p in "$NODE_BR"/brif/*; do
        [ -f "$p/port_no" ] || continue
        [ $(( $(cat "$p/port_no") )) -eq "$rp" ] || continue
        n=${p##*/}
        if [ -e "$NODE_NET/$n/phy80211" ]; then echo "mesh $n"; else echo "cable $n"; fi
        return 0
    done
}
node_backhaul_text() {     # <backhaul> -> words for people
    case "$1" in
        cable*) echo "by cable (port ${1#cable })" ;;
        mesh*)  echo "over the Wi-Fi mesh" ;;
    esac
}
# A mesh turned on by older software (before Dec 2 2026) has no fast roaming or spanning tree yet: add them when a node
# joins. Only what is missing, so a join to an up-to-date router restarts nothing.
node_root_fixups() {
    local w=0 n=0
    node_roaming_on && { uci commit wireless; w=1; }
    if [ "$(cat /etc/mwadmin/mode 2>/dev/null)" != node ] && [ "$(uci -q get network.$(node_brsect).stp)" != 1 ]; then
        node_stp 1 $NODE_STP_ROOT && { uci commit network; n=1; }
    fi
    [ -n "$MW_DRY" ] && return 0
    if [ $n = 1 ]; then ( sleep 1; /etc/init.d/network reload; wifi reload ) >/dev/null 2>&1 &
    elif [ $w = 1 ]; then ( sleep 1; wifi reload ) >/dev/null 2>&1 &
    fi
    return 0
}
# nodewatch.sh runs this once a minute on a node: an event when the link changes (the cable failed, or works again)
node_backhaul_watch() {
    [ "$(cat "${MODE_FILE:-/etc/mwadmin/mode}" 2>/dev/null)" = node ] || return 0
    local now was f="$MW_RUN/backhaul"
    now=$(node_backhaul); [ -n "$now" ] || return 0
    was=$(cat "$f" 2>/dev/null); echo "$now" > "$f"
    [ -n "$was" ] && [ "${was%% *}" != "${now%% *}" ] || return 0
    log "link to the main router is now $(node_backhaul_text "$now") (was $(node_backhaul_text "$was"))"
    if [ "${now%% *}" = mesh ]; then
        sh /usr/lib/mwadmin/events.sh add sys warn "The cable to the main router stopped working; this node now uses the Wi-Fi mesh" >/dev/null 2>&1
    else
        sh /usr/lib/mwadmin/events.sh add sys info "The cable to the main router works again; this node uses it instead of the Wi-Fi mesh" >/dev/null 2>&1
    fi
}

# how many other mesh points this router hears now (every mesh interface)
node_mesh_peers() {
    local i n=0
    for i in $(iw dev 2>/dev/null | awk '/Interface/ { i = $2 } /type mesh point/ { print i }'); do
        n=$((n + $(iw dev "$i" station dump 2>/dev/null | grep -c "^Station")))
    done
    echo "$n"
}

# ---- repeater ------------------------------------------------------------------------------------------------------------
# Joins any Wi-Fi as a client and passes it through: relayd bridges the Wi-Fi client (wwan) and the LAN, so devices on
# this router get their addresses from that network. The router keeps a small management address of its own on the LAN.
node_repeater() {          # <band 2g|5g> <ssid> <key> <encryption psk2|sae|none> <own ssid or empty = same> <own key or empty = same>
    local r; r=$(node_radio_of_band "$1") || r=$(node_radio_of_band 2g) || return 1
    uci set wireless.$r.channel='auto'; uci set wireless.$r.disabled='0'
    uci set wireless.mwsta='wifi-iface'
    uci set wireless.mwsta.device="$r"
    uci set wireless.mwsta.mode='sta'
    uci set wireless.mwsta.ssid="$2"
    uci set wireless.mwsta.encryption="${4:-psk2}"
    if [ "${4:-psk2}" = "none" ]; then uci -q delete wireless.mwsta.key; else uci set wireless.mwsta.key="$3"; fi
    uci set wireless.mwsta.network='wwan'
    uci set wireless.mwsta.disabled='0'
    uci set network.wwan='interface'; uci set network.wwan.proto='dhcp'
    uci set network.mwrelay='interface'; uci set network.mwrelay.proto='relay'
    uci -q delete network.mwrelay.network; uci add_list network.mwrelay.network='lan'; uci add_list network.mwrelay.network='wwan'
    # the LAN keeps a fixed management address (the repeater is reached at it by cable, and through the website)
    uci set network.lan.proto='static'; uci set network.lan.ipaddr='192.168.199.1'; uci set network.lan.netmask='255.255.255.0'
    uci -q delete network.lan.gateway; uci -q delete network.lan.dns
    uci set network.mwrelay.ipaddr='192.168.199.1'
    node_wifi_align "${5:-$2}" "${6:-$3}"
}

# ---- what is around: scan every radio ---------------------------------------------------------------------------------------
node_scan() {
    local dev out="" f=1 band
    for dev in $(iw dev 2>/dev/null | awk '/Interface/ { print $2 }'); do
        case "$dev" in phy*-ap*|phy*-sta*|wlan*) ;; *) continue ;; esac
        band=$(iwinfo "$dev" info 2>/dev/null | sed -n 's/.*Channel: \([0-9]*\).*/\1/p' | head -n1)
        iwinfo "$dev" scan 2>/dev/null | awk -v dev="$dev" '
            function q(s) { gsub(/\\/, "\\\\", s); gsub(/"/, "\\\"", s); gsub(/[\001-\037]/, "", s); return "\"" s "\"" }
            /^Cell/       { if (ssid != "") emit(); ssid = ""; ch = ""; sig = ""; enc = "" }
            /ESSID:/      { s = $0; sub(/.*ESSID: "/, "", s); sub(/"$/, "", s); ssid = s }
            /Channel:/    { s = $0; sub(/.*Channel: /, "", s); split(s, a, " "); ch = a[1] }
            /Signal:/     { s = $0; sub(/.*Signal: /, "", s); split(s, a, " "); sig = a[1] }
            /Encryption:/ { s = $0; sub(/.*Encryption: /, "", s); enc = s }
            END { if (ssid != "") emit() }
            function emit(  e) {
                e = (enc ~ /SAE|WPA3/ && enc !~ /PSK/) ? "sae" : (enc ~ /none/ ? "none" : "psk2")
                printf "%s\t%s\t%s\t%s\t%s\n", ssid, ch, sig, e, enc
            }'
        # some drivers (mt76 while serving devices) give iwinfo nothing: ask iw directly, with ap-force
        iw dev "$dev" scan ap-force 2>/dev/null | awk '
            /^BSS /                    { if (ssid != "") emit(); ssid = ""; ch = ""; sig = ""; enc = "none"; auth = "" }
            /^[[:space:]]*SSID: /      { s = $0; sub(/^[[:space:]]*SSID: /, "", s); ssid = s }
            /^[[:space:]]*signal: /    { split($2, a, "."); sig = a[1] }
            /DS Parameter set: channel/ { ch = $NF }
            /primary channel: /        { ch = $NF }
            /^[[:space:]]*RSN:|^[[:space:]]*WPA:/ { enc = "psk2" }
            /Authentication suites:/   { auth = auth " " $0 }
            END { if (ssid != "") emit() }
            function emit() {
                if (auth ~ /SAE/ && auth !~ /PSK/) enc = "sae"
                printf "%s\t%s\t%s\t%s\t%s\n", ssid, ch, sig, enc, (enc == "none" ? "open" : (enc == "sae" ? "WPA3" : "WPA2"))
            }'
    done | sort -t"$(printf '\t')" -k1,1 -k3,3nr | awk -F'\t' '!seen[$1]++' | sort -t"$(printf '\t')" -k3,3nr | head -n 40 > "$MW_RUN/scan.tsv"
    printf '{"ok":true,"networks":['
    awk -F'\t' 'function q(s) { gsub(/\\/, "\\\\", s); gsub(/"/, "\\\"", s); gsub(/[\001-\037]/, "", s); return "\"" s "\"" }
        { printf "%s{\"ssid\":%s,\"channel\":%d,\"band\":\"%s\",\"signal\":%d,\"security\":%s,\"label\":%s}", (NR > 1 ? "," : ""), q($1), $2, ($2 + 0 > 14 ? "5g" : "2g"), $3, q($4), q($5) }' "$MW_RUN/scan.tsv"
    printf ']}\n'
}

# ---- one-step Mode 3: connect, find out what is on the other end, then switch (Dec 2 2026) --------------------------------
# The node is first connected to the other router, by Wi-Fi (picked from "Find Wi-Fi nearby" or typed) or by cable
# ("Check cable"). node_probe (a background job) then asks the router at the other end:
#   Baytaar router, by Wi-Fi  -> it hands over its mesh (turning "Mesh for nodes" on by itself if it was off); this
#                                router then links over the 802.11s mesh instead of as a Wi-Fi device (uplink mesh)
#   Baytaar router, by cable  -> its Wi-Fi name and password; fast roaming is switched on there (uplink cable)
#   anything else, by Wi-Fi   -> a plain wireless bridge (uplink repeater)
#   anything else, by cable   -> a plain access point on that network (uplink cable)
# The one question left: the same Wi-Fi name and password as the other router (one Wi-Fi, phones move between them), or
# its own. The answer goes to the usual switch (modeswitch.sh to-node, 90 s rollback) from $NODE_PROBE_DIR/node.env.
#
# The other end answers GET /mesh/hello and POST /mesh/join without a password (cgi-bin/mwadmin), but only to devices on
# its own home network (not the guest network, not the website tunnel), and only while mwadmin.mesh.autojoin is not 0.
NODE_PROBE_DIR="$MW_RUN/nodeprobe"

node_rand() { head -c 48 /dev/urandom 2>/dev/null | md5sum | tr -dc 'a-f0-9' | cut -c1-"$1"; }

# Fast roaming on this router's own main Wi-Fi, without turning anything on or renaming it (the mesh root side)
node_roaming_on() {
    local s ssid changed=0
    for s in $(node_ap_ifaces); do
        [ "$(uci -q get wireless.$s.network)" = "lan" ] || continue
        ssid=$(uci -q get wireless.$s.ssid)
        [ "$(uci -q get wireless.$s.ieee80211r)" = "1" ] && [ "$(uci -q get wireless.$s.mobility_domain)" = "$(node_md "$ssid")" ] && continue
        uci set wireless.$s.ieee80211r='1'
        uci set wireless.$s.mobility_domain="$(node_md "$ssid")"
        uci set wireless.$s.ft_over_ds='0'
        uci set wireless.$s.ft_psk_generate_local='1'
        uci set wireless.$s.bss_transition='1'
        changed=1
    done
    [ $changed = 1 ]
}

# ---- the other end (any Baytaar router) ---------------------------------------------------------------------------------
node_ip2n() { local IFS=.; set -- $1; echo $(( ($1 << 24) + ($2 << 16) + ($3 << 8) + $4 )); }
node_from_lan() {          # <address>: true when it is a device on this router's home network (not this router itself)
    local a="$1" st ip pre self
    case "$a" in ''|127.*|*:*) return 1 ;; esac
    st=$(ubus call network.interface.lan status 2>/dev/null)
    ip=$(printf '%s' "$st" | jsonfilter -e '@["ipv4-address"][0].address' 2>/dev/null)
    pre=$(printf '%s' "$st" | jsonfilter -e '@["ipv4-address"][0].mask' 2>/dev/null)
    [ -n "$ip" ] || { ip=$(uci -q get network.lan.ipaddr | cut -d/ -f1); pre=24; }
    case "$pre" in ''|*[!0-9]*) pre=24 ;; esac
    [ "$a" = "$ip" ] && return 1
    [ $(( $(node_ip2n "$a") >> (32 - pre) )) -eq $(( $(node_ip2n "$ip") >> (32 - pre) )) ]
}

node_mesh_ready() { [ -n "$(uci -q get wireless.mwmesh)" ] && [ "$(uci -q get wireless.mwmesh.disabled)" != "1" ] && node_has_mesh; }

node_hello() {
    local s; s=$(node_ap_ifaces | head -n1)
    json_ok "$(jbool baytaar 1),$(jstr name "$(uci -q get system.@system[0].hostname)"),$(jstr mode "$(cat /etc/mwadmin/mode 2>/dev/null || echo router)"),$(jstr ssid "$(uci -q get wireless.$s.ssid)"),$(jbool has_5g "$(node_radio_of_band 5g >/dev/null && echo 1 || echo 0)"),$(jbool mesh_ready "$(node_mesh_ready && echo 1 || echo 0)"),$(jbool autojoin "$([ "$(uci -q get mwadmin.mesh.autojoin)" = 0 ] && echo 0 || echo 1)")"
}

node_join() {              # <via wifi|cable> <from address>
    local via="$1" s ssid key enc id mkey ch r name
    name=$(uci -q get system.@system[0].hostname)
    [ "$(uci -q get mwadmin.mesh.autojoin)" = "0" ] && { json_error "$name does not let new nodes join by themselves. On $name, turn on Let new nodes join by themselves (Operating mode, Mesh for nodes)."; return; }
    s=$(node_ap_ifaces | head -n1)
    ssid=$(uci -q get wireless.$s.ssid); key=$(uci -q get wireless.$s.key); enc=$(uci -q get wireless.$s.encryption)
    id=""; mkey=""; ch=""
    r=$(node_radio_of_band 5g)
    [ "$via" = "wifi" ] && [ -z "$r" ] && { json_error "$name has no 5 GHz radio, so it cannot run a mesh."; return; }
    # by Wi-Fi the mesh is the link; by cable it is the backup link (the cable first, the mesh when the cable fails)
    if [ -n "$r" ]; then
        if [ -n "$(uci -q get wireless.mwmesh)" ]; then
            id=$(uci -q get wireless.mwmesh.mesh_id); mkey=$(uci -q get wireless.mwmesh.key); ch=$(uci -q get wireless.$r.channel)
            node_root_fixups
        else
            # Mesh for nodes was off: turn it on now (in the background: the first time it installs the mesh software)
            id=$(uci -q get mwadmin.mesh.id); mkey=$(uci -q get mwadmin.mesh.key); ch=$(uci -q get mwadmin.mesh.channel)
            [ -n "$id" ] || id="baytaar-mesh-$(node_rand 4)"
            [ ${#mkey} -ge 8 ] || mkey=$(node_rand 16)
            case "$ch" in ''|*[!0-9]*) ch=$(uci -q get wireless.$r.channel) ;; esac
            case "$ch" in ''|*[!0-9]*) ch=36 ;; esac
            ch=$(node_pick_chan "$ch" "$(bodyval chans)")
            uci set mwadmin.mesh='mesh'; uci set mwadmin.mesh.id="$id"; uci set mwadmin.mesh.key="$mkey"; uci set mwadmin.mesh.channel="$ch"
            uci commit mwadmin
            mkdir -p "$MW_RUN/locks"
            ( MID="$id" MKEY="$mkey" MCH="$ch" setsid sh -c '. /usr/lib/mwadmin/node.sh; lock_acquire meshroot || exit 0; node_mesh_root 1 "$MID" "$MKEY" "$MCH" >/dev/null 2>&1; lock_release meshroot' </dev/null >/dev/null 2>&1 & ) &
            log "mesh for nodes turned on by itself: a new node asked from $2"
        fi
    else
        # by cable, and no 5 GHz here: the same Wi-Fi with fast roaming on both, so phones move between them
        node_roaming_on && { uci commit wireless; ( sleep 1; wifi reload ) >/dev/null 2>&1 & }
    fi
    node_peer_note "$(node_mac_of "$2")" "$2" "$(bodyval name)" node && node_peer_new "$(bodyval name)" "$2"
    log "a new node joins by $via from $2"
    sh /usr/lib/mwadmin/events.sh add sys info "A new node joined by $via from $2" >/dev/null 2>&1
    json_ok "$(jstr name "$name"),$(jstr ssid "$ssid"),$(jstr key "$key"),$(jstr encryption "$enc"),$(jstr mesh_id "$id"),$(jstr mesh_key "$mkey"),$(jstr channel "$ch")"
}

node_public() {            # <route> <method>: the two calls a new node makes (cgi-bin/mwadmin, no password)
    node_from_lan "$REMOTE_ADDR" || { json_error "Only routers on this network can ask this."; return; }
    case "$1:$2" in
        /mesh/hello:GET)  node_hello ;;
        /mesh/join:POST)  node_join "$(bodyval via)" "$REMOTE_ADDR" ;;
        /mesh/here:POST)  node_here "$REMOTE_ADDR" ;;
        *)                json_error "Unknown request." ;;
    esac
}

# ---- the other Baytaar routers of this network ----------------------------------------------------------------------------
# A main router keeps the nodes that joined it; a node keeps the router it hangs off. One line each:
#   mac <TAB> address <TAB> name <TAB> node|up
# Their MACs never need the sign-in (guest.sh) and stay out of the device lists (events.sh, guest.sh): the website shows
# them as routers, not as people's devices (Dec 2 2026: Router-1 listed Router-2 as "Signed in", Router-2 listed
# Router-1 as "Allowed by admin"; pressing Forget would have cut Router-2 off). Written only when something changed.
NODE_PEERS="${NODE_PEERS:-/etc/mwadmin/place_routers}"
node_peer_macs() { cut -f1 "$NODE_PEERS" 2>/dev/null | grep -E '^([0-9a-f]{2}:){5}[0-9a-f]{2}$'; }
node_mac_of() { ip neigh show "$1" 2>/dev/null | sed -n 's/.*lladdr \([0-9a-fA-F:]\{17\}\).*/\1/p' | head -n1 | tr 'A-F' 'a-f'; }
node_peer_note() {         # <mac> <address> <name> <node|up>: 0 = new router, 1 = known (maybe updated), 2 = not a MAC
    local mac line old
    mac=$(printf '%s' "$1" | tr 'A-F' 'a-f')
    printf '%s' "$mac" | grep -qE '^([0-9a-f]{2}:){5}[0-9a-f]{2}$' || return 2
    line=$(printf '%s\t%s\t%s\t%s' "$mac" "$2" "$(printf '%s' "$3" | tr -d '\t\r\n"\\' | cut -c1-40)" "$4")
    old=$(grep "^$mac	" "$NODE_PEERS" 2>/dev/null | head -n1)
    [ "$old" = "$line" ] && return 1
    mkdir -p "$(dirname "$NODE_PEERS")"
    { grep -v "^$mac	" "$NODE_PEERS" 2>/dev/null; printf '%s\n' "$line"; } > "$NODE_PEERS.tmp" && mv "$NODE_PEERS.tmp" "$NODE_PEERS"
    [ -z "$old" ] && return 0
    return 1
}
node_peer_new() {          # a router was added: let it through the sign-in at once
    log "Baytaar router $1 ($2) on this network: no sign-in needed, not listed as a device"
    ( sh /usr/lib/mwadmin/guest.sh apply ) >/dev/null 2>&1 </dev/null &
}
node_here() {              # <from address>: POST /mesh/here {name} from a node of this router
    local mac name; mac=$(node_mac_of "$1"); name=$(bodyval name)
    [ -n "$mac" ] || { json_error "Unknown device."; return; }
    node_peer_note "$mac" "$1" "$name" node && node_peer_new "${name:-a node}" "$1"
    json_ok "$(jstr name "$(uci -q get system.@system[0].hostname)")"
}
node_peer_tick() {         # on a node, every 10 minutes: tell the router above which router this is, and remember it
    [ "$(cat /etc/mwadmin/mode 2>/dev/null)" = node ] || return 0
    local st="$MW_RUN/peer_tick" now ifc=lan gw r mac nm
    now=$(date +%s)
    [ $((now - $(cat "$st" 2>/dev/null || echo 0))) -ge 600 ] || return 0
    mkdir -p "$MW_RUN"; echo "$now" > "$st"
    [ "$(uci -q get mwadmin.node.uplink)" = repeater ] && ifc=wwan
    gw=$(ubus call network.interface.$ifc status 2>/dev/null | jsonfilter -e '@.route[@.target="0.0.0.0"].nexthop' 2>/dev/null | head -n1)
    [ -n "$gw" ] || return 0
    r=$(curl -s -m 8 -H 'Content-Type: application/json' -d "{\"name\":\"$(uci -q get system.@system[0].hostname | tr -d '"\\')\"}" "http://$gw/cgi-bin/mwadmin/mesh/here" 2>/dev/null)
    case "$r" in *'"ok":true'*) ;; *) return 0 ;; esac            # not a Baytaar router above: nothing to remember
    nm=$(printf '%s' "$r" | jsonfilter -e '@.name' 2>/dev/null)
    mac=$(node_mac_of "$gw")
    node_peer_note "$mac" "$gw" "$nm" up && node_peer_new "${nm:-the main router}" "$gw"
    return 0
}

# ---- the new node ---------------------------------------------------------------------------------------------------------
node_gws() {               # "<interface> <device> <gateway>" for every interface that is up and has a gateway (used or not)
    local i st dev gw
    for i in $(ubus list 'network.interface.*' 2>/dev/null | sed 's/^network\.interface\.//'); do
        case "$i" in loopback|*6) continue ;; esac
        st=$(ubus call network.interface.$i status 2>/dev/null) || continue
        case "$st" in *'"up": true'*|*'"up":true'*) ;; *) continue ;; esac
        dev=$(printf '%s' "$st" | jsonfilter -e '@.l3_device' 2>/dev/null)
        gw=$(printf '%s' "$st" | jsonfilter -e '@.route[@.target="0.0.0.0"].nexthop' 2>/dev/null | head -n1)
        [ -n "$gw" ] || gw=$(printf '%s' "$st" | jsonfilter -e '@.inactive.route[@.target="0.0.0.0"].nexthop' 2>/dev/null | head -n1)
        [ -n "$dev" ] && [ -n "$gw" ] && [ "$gw" != "0.0.0.0" ] && echo "$i $dev $gw"
    done
}

node_ask() {               # <device> <gateway> -> PB_KIND baytaar|old|other, PB_NAME
    local h
    PB_KIND=other; PB_NAME=""
    h=$(curl -s -m 6 --interface "$1" "http://$2/cgi-bin/mwadmin/mesh/hello" 2>/dev/null)
    case "$h" in
        *'"baytaar":true'*) PB_KIND=baytaar; PB_NAME=$(printf '%s' "$h" | jsonfilter -e '@.name' 2>/dev/null); return ;;
        *'Only routers on this network'*) PB_KIND=refused; return ;;
    esac
    h=$(curl -s -m 6 --interface "$1" "http://$2/cgi-bin/mwadmin/ping" 2>/dev/null)
    case "$h" in *'"service":"mwadmin"'*) PB_KIND=old ;; esac
}

node_jv() { printf '%s' "$1" | jsonfilter -e "@.$2" 2>/dev/null; }

node_pstate() {            # <state> <message> [kind] [name] [ssid]: the probe result the page shows
    mkdir -p "$NODE_PROBE_DIR"
    printf '{%s,%s,%s,%s,%s,%s,%s}\n' "$(jstr state "$1")" "$(jstr message "$2")" "$(jstr via "$PB_VIA")" "$(jstr kind "$3")" \
        "$(jstr name "$4")" "$(jstr ssid "$5")" "$(jstr own_ssid "$(uci -q get wireless.$(node_ap_ifaces | head -n1).ssid)")" > "$NODE_PROBE_DIR/result.json"
}

node_env() {               # NAME value ... -> node.env (single-quoted values, only root can read it)
    local f="$NODE_PROBE_DIR/node.env"
    ( umask 077; : > "$f" )
    while [ $# -ge 2 ]; do printf "%s='%s'\n" "$1" "$(printf '%s' "$2" | sed "s/'/'\\\\''/g")" >> "$f"; shift 2; done
}

node_probe_cleanup() {
    uci -q delete wireless.mwprobe; uci -q delete network.mwprobe
    [ -n "$PB_RADIO_OFF" ] && uci set wireless.$PB_RADIO_OFF.disabled='1'
    uci commit wireless; uci commit network
    /etc/init.d/network reload >/dev/null 2>&1; wifi reload >/dev/null 2>&1
}

node_probe() {             # <wifi|cable>; Wi-Fi details in $NODE_PROBE_DIR/req.env (PR_SSID PR_KEY PR_ENC PR_BAND)
    PB_VIA="$1"; PB_RADIO_OFF=""
    mkdir -p "$NODE_PROBE_DIR"; rm -f "$NODE_PROBE_DIR/node.env"
    local dev gw r band j line found="" cur_ssid cur_key i
    cur_ssid=$(uci -q get wireless.$(node_ap_ifaces | head -n1).ssid); cur_key=$(uci -q get wireless.$(node_ap_ifaces | head -n1).key)
    if [ "$PB_VIA" = "wifi" ]; then
        PR_SSID=""; PR_KEY=""; PR_ENC=psk2; PR_BAND=""
        [ -f "$NODE_PROBE_DIR/req.env" ] && . "$NODE_PROBE_DIR/req.env"
        [ -n "$PR_SSID" ] || { node_pstate failed "Choose or type the Wi-Fi to connect to."; return 1; }
        band="$PR_BAND"
        [ -n "$band" ] || band=$(awk -F'\t' -v s="$PR_SSID" '$1 == s { print ($2 + 0 > 14 ? "5g" : "2g"); exit }' "$MW_RUN/scan.tsv" 2>/dev/null)
        r=$(node_radio_of_band "${band:-2g}") || r=$(node_radio_of_band 2g) || r=$(node_radio_of_band 5g) || { node_pstate failed "This router has no Wi-Fi radio."; return 1; }
        node_pstate checking "Connecting to $PR_SSID…"
        [ "$(uci -q get wireless.$r.disabled)" = "1" ] && { PB_RADIO_OFF=$r; uci set wireless.$r.disabled='0'; }
        uci set wireless.mwprobe='wifi-iface'
        uci set wireless.mwprobe.device="$r"
        uci set wireless.mwprobe.mode='sta'
        uci set wireless.mwprobe.ssid="$PR_SSID"
        uci set wireless.mwprobe.encryption="${PR_ENC:-psk2}"
        if [ "${PR_ENC:-psk2}" = "none" ]; then uci -q delete wireless.mwprobe.key; else uci set wireless.mwprobe.key="$PR_KEY"; fi
        uci set wireless.mwprobe.network='mwprobe'
        uci set network.mwprobe='interface'; uci set network.mwprobe.proto='dhcp'
        uci set network.mwprobe.defaultroute='0'; uci set network.mwprobe.peerdns='0'
        uci commit wireless; uci commit network
        /etc/init.d/network reload >/dev/null 2>&1; wifi reload >/dev/null 2>&1
        i=0; line=""
        while [ $i -lt 45 ]; do
            line=$(node_gws | awk '$1 == "mwprobe"' | head -n1)
            [ -n "$line" ] && break
            sleep 3; i=$((i + 3))
        done
        if [ -z "$line" ]; then
            node_probe_cleanup
            node_pstate failed "Could not connect to $PR_SSID. Check the password, or move this router closer to it."
            return 1
        fi
        dev=$(echo "$line" | cut -d' ' -f2); gw=$(echo "$line" | cut -d' ' -f3)
        node_pstate checking "Connected to $PR_SSID. Checking whether it is a Baytaar router…"
        node_ask "$dev" "$gw"
        if [ "$PB_KIND" = "baytaar" ]; then
            j=$(curl -s -m 20 --interface "$dev" -H 'Content-Type: application/json' -d "{\"via\":\"wifi\",\"name\":\"$(uci -q get system.@system[0].hostname | tr -d '"\\')\",\"chans\":\"$(node_chans5)\"}" "http://$gw/cgi-bin/mwadmin/mesh/join" 2>/dev/null)
            if [ "$(node_jv "$j" ok)" = "true" ] && [ -n "$(node_jv "$j" mesh_id)" ] && ! node_chan_ok "$(node_jv "$j" channel)"; then
                node_probe_cleanup
                node_pstate failed "$PB_NAME runs its Wi-Fi mesh on 5 GHz channel $(node_jv "$j" channel), which this router's country setting ($(node_country)) does not allow. On $PB_NAME, move Mesh for nodes to one of these channels: $(node_chans5). Or set both routers to the same country." baytaar "$PB_NAME"
                return 1
            fi
            if [ "$(node_jv "$j" ok)" = "true" ] && [ -n "$(node_jv "$j" mesh_id)" ]; then
                node_pstate checking "$PB_NAME is a Baytaar router. Waiting for its mesh…"
                i=0
                while [ $i -lt 150 ]; do    # the first time, the other router installs the mesh software (about a minute)
                    case "$(curl -s -m 6 --interface "$dev" "http://$gw/cgi-bin/mwadmin/mesh/hello" 2>/dev/null)" in *'"mesh_ready":true'*) break ;; esac
                    sleep 5; i=$((i + 5))
                done
                node_env NODE_UPLINK mesh NODE_SSID "$(node_jv "$j" ssid)" NODE_KEY "$(node_jv "$j" key)" \
                    NODE_MESH_ID "$(node_jv "$j" mesh_id)" NODE_MESH_KEY "$(node_jv "$j" mesh_key)" NODE_CHANNEL "$(node_jv "$j" channel)"
                node_probe_cleanup
                if [ $i -ge 150 ]; then
                    node_pstate done "$PB_NAME is a Baytaar router, but its mesh is not on yet (it may still be installing). You can switch now; the link comes up once it is." baytaar "$PB_NAME" "$(node_jv "$j" ssid)"
                else
                    node_pstate done "$PB_NAME is a Baytaar router. This router joins its Wi-Fi mesh (5 GHz) instead of connecting as a Wi-Fi device." baytaar "$PB_NAME" "$(node_jv "$j" ssid)"
                fi
                return 0
            fi
            node_probe_cleanup
            node_pstate failed "$PB_NAME is a Baytaar router, but it did not hand over its mesh: $(node_jv "$j" error)" baytaar "$PB_NAME"
            return 1
        fi
        node_probe_cleanup
        if [ "$PB_KIND" = "refused" ]; then
            node_pstate failed "$PR_SSID is the guest Wi-Fi of a Baytaar router (or a network it does not share). Connect to its main Wi-Fi instead." refused "" "$PR_SSID"
            return 1
        fi
        node_env NODE_UPLINK repeater NODE_REP_BAND "${band:-2g}" NODE_REP_SSID "$PR_SSID" NODE_REP_KEY "$PR_KEY" NODE_REP_ENC "${PR_ENC:-psk2}" NODE_SSID "" NODE_KEY ""
        if [ "$PB_KIND" = "old" ]; then
            node_pstate done "This is a Baytaar router with older software: update it to use the mesh. Until then this router repeats $PR_SSID (wireless bridge)." old "" "$PR_SSID"
        else
            node_pstate done "Not a Baytaar router. This router repeats $PR_SSID (wireless bridge); devices get their addresses from it." other "" "$PR_SSID"
        fi
        return 0
    fi

    # by cable: every connection that has a gateway (the internet port, or the home ports of a node)
    node_pstate checking "Checking the cable…"
    local kind=none name="" gdev="" ggw=""
    for line in $(node_gws | tr ' ' '|'); do
        dev=$(echo "$line" | cut -d'|' -f2); gw=$(echo "$line" | cut -d'|' -f3)
        node_ask "$dev" "$gw"
        case "$PB_KIND" in
            baytaar) kind=baytaar; name="$PB_NAME"; gdev="$dev"; ggw="$gw"; break ;;
            refused) kind=refused ;;
            old)     [ "$kind" = "refused" ] || kind=old ;;
            *)       [ "$kind" = "none" ] && kind=other ;;
        esac
    done
    case "$kind" in
        refused) node_pstate failed "The cable goes to a Baytaar router, but not to its home network (its internet port or guest network?). Plug it into one of its home (LAN) ports and press Check cable again." refused; return 1 ;;
        none)    node_pstate failed "Nothing found on the cable. Plug the cable from the other router into this router's internet (WAN) port, wait a few seconds and press Check cable again."; return 1 ;;
        baytaar) j=$(curl -s -m 20 --interface "$gdev" -H 'Content-Type: application/json' -d "{\"via\":\"cable\",\"name\":\"$(uci -q get system.@system[0].hostname | tr -d '"\\')\",\"chans\":\"$(node_chans5)\"}" "http://$ggw/cgi-bin/mwadmin/mesh/join" 2>/dev/null)
                 if [ "$(node_jv "$j" ok)" != "true" ]; then node_pstate failed "$name is a Baytaar router, but it did not answer: $(node_jv "$j" error)" baytaar "$name"; return 1; fi
                 if [ -n "$(node_jv "$j" mesh_id)" ] && node_radio_of_band 5g >/dev/null && ! node_chan_ok "$(node_jv "$j" channel)"; then
                     # a mesh this router cannot join (its country does not allow that channel): the cable only, and say so
                     node_env NODE_UPLINK cable NODE_SSID "$(node_jv "$j" ssid)" NODE_KEY "$(node_jv "$j" key)"
                     node_pstate done "Connected by cable to $name, a Baytaar router, with the same Wi-Fi and fast roaming. No Wi-Fi mesh backup: $name runs its mesh on 5 GHz channel $(node_jv "$j" channel), which this router's country setting ($(node_country)) does not allow. To get the backup, move Mesh for nodes on $name to one of: $(node_chans5), then check the cable again." baytaar "$name" "$(node_jv "$j" ssid)"
                 elif [ -n "$(node_jv "$j" mesh_id)" ] && node_radio_of_band 5g >/dev/null; then
                     # the cable first, the Wi-Fi mesh as backup (spanning tree picks; see node_stp)
                     node_env NODE_UPLINK mesh NODE_SSID "$(node_jv "$j" ssid)" NODE_KEY "$(node_jv "$j" key)" \
                         NODE_MESH_ID "$(node_jv "$j" mesh_id)" NODE_MESH_KEY "$(node_jv "$j" mesh_key)" NODE_CHANNEL "$(node_jv "$j" channel)"
                     node_pstate done "Connected by cable to $name, a Baytaar router. It uses the cable, and the Wi-Fi mesh by itself if the cable stops working. Both get the same Wi-Fi with fast roaming, so phones move between them by themselves." baytaar "$name" "$(node_jv "$j" ssid)"
                 else
                     node_env NODE_UPLINK cable NODE_SSID "$(node_jv "$j" ssid)" NODE_KEY "$(node_jv "$j" key)"
                     node_pstate done "Connected by cable to $name, a Baytaar router. Both get the same Wi-Fi with fast roaming, so phones move between them by themselves." baytaar "$name" "$(node_jv "$j" ssid)"
                 fi ;;
        *)       node_env NODE_UPLINK cable NODE_SSID "$cur_ssid" NODE_KEY "$cur_key"
                 if [ "$kind" = "old" ]; then
                     node_pstate done "The cable goes to a Baytaar router with older software: update it to share its Wi-Fi. Until then this router is a plain access point on its network." old "" "$cur_ssid"
                 else
                     node_pstate done "The cable goes to a router that is not a Baytaar router. This router becomes a plain access point on its network." other "" "$cur_ssid"
                 fi ;;
    esac
    return 0
}

api_node_probe_get() {
    local running=0
    [ -f "$JOB_DIR/title" ] && grep -q "Checking the connection" "$JOB_DIR/title" 2>/dev/null && job_running && running=1
    if [ -s "$NODE_PROBE_DIR/result.json" ]; then
        printf '{"ok":true,"running":%s,"result":%s}\n' "$([ $running = 1 ] && echo true || echo false)" "$(cat "$NODE_PROBE_DIR/result.json")"
    else
        printf '{"ok":true,"running":%s,"result":null}\n' "$([ $running = 1 ] && echo true || echo false)"
    fi
}

api_node_probe_start() {   # body: via wifi|cable, ssid, key, enc, band
    local via; via=$(bodyval via)
    case "$via" in wifi|cable) ;; *) json_error "via must be wifi or cable."; return ;; esac
    mkdir -p "$NODE_PROBE_DIR"; rm -f "$NODE_PROBE_DIR/result.json" "$NODE_PROBE_DIR/node.env"
    if [ "$via" = "wifi" ]; then
        local ssid key enc band; ssid=$(bodyval ssid); key=$(bodyval key); enc=$(bodyval enc); band=$(bodyval band)
        [ -n "$ssid" ] || { json_error "Choose or type the Wi-Fi to connect to."; return; }
        case "$enc" in none|sae|psk2) ;; *) enc=psk2 ;; esac
        case "$band" in 2g|5g) ;; *) band="" ;; esac
        [ "$enc" = "none" ] || [ ${#key} -ge 8 ] || { json_error "Enter that Wi-Fi's password (8 characters or more)."; return; }
        ( umask 077; printf "PR_SSID=%s\nPR_KEY=%s\nPR_ENC=%s\nPR_BAND=%s\n" "$(shq "$ssid")" "$(shq "$key")" "$enc" "$band" > "$NODE_PROBE_DIR/req.env" )
    fi
    job_start "Checking the connection ($via)" "sh /usr/lib/mwadmin/node.sh probe $via" || return
    json_ok "$(jstr message "$([ "$via" = wifi ] && echo 'Connecting and checking (up to a minute). The Wi-Fi of this router may blink once.' || echo 'Checking the cable…')")"
}

case "${0##*/}" in
    node.sh)
        case "$1" in
            probe) node_probe "$2" ;;
        esac ;;
esac
