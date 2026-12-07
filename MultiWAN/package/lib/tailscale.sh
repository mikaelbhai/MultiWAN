#!/bin/sh
# tailscale.sh - Tailscale from the panel's Tailscale page (sourced by api.sh; "tailscale.sh install|remove|refresh|up"
# run as commands).
#
# Tailscale lets a phone or laptop reach the home network, and use this router's internet, from anywhere, without
# opening the panel to the internet. The programs are 33 MB, more than the router's own storage has free, so they run
# from a hidden folder on the USB drive (or from memory with no drive), checked against fingerprints kept on the
# router before every start: see /usr/lib/mwadmin/tailscale/tailscale.init. The sign-in stays on the router
# (/etc/tailscale), so it survives a missing drive and a software update.
#
# Learnt on 67.1 (Dec 7 2026):
# - Tailscale must never write firewall rules (--netfilter-mode=off). Its rules in mwan3's "ip mangle" table made
#   that table unreadable to iptables-nft: mwan3 status showed no policies (the dashboard said "Active uplink: NONE")
#   and mwan3 could no longer change its rules on a failover. The fw4 zone "tailscale" (device tailscale0) lets the
#   tailnet reach the home network and the internet instead.
# - tailscale0 must not be a netifd interface: an "ifup" of it wiped Tailscale's addresses and routes (see ts_netcfg).
# - "tailscale up" refuses changed settings unless all of them are given again: ts_up always passes every setting,
#   with --reset, rebuilt from the current ones. Day-to-day changes use "tailscale set".
# - apk info <pkg> answers 0 even for a package that is not installed: the tunnel driver is checked by loading it.

TS_TPL=/usr/lib/mwadmin/tailscale
TS_BIN=/tmp/tsbin/tailscale
TS_LOG=/tmp/tailscale-up.log
TS_FILES="/etc/tailscale/ /etc/init.d/tailscale /usr/sbin/tailscale /etc/hotplug.d/block/99-tailscale"

TS_MODE_MSG="Tailscale is only available in Mode 1 (main router)."

ts_installed() { [ -x /etc/init.d/tailscale ]; }
# Tailscale is an option in Mode 1 (main router) only (owner's choice, Dec 7 2026). Same test as the start-up file.
TS_MODE_FILE=/etc/mwadmin/mode
ts_mode_ok() { local m; m=$(cat "$TS_MODE_FILE" 2>/dev/null); [ -z "$m" ] || [ "$m" = router ]; }
# Is <ip> inside one of this router's own networks (home network, line networks)? An exit node reached at such an
# address sits behind this router: sending the router's internet through it would go round in a loop.
# Also true when <ip> is one of this router's own public addresses (<own>: "ip:port ..." from Self.Addrs): the device
# then reaches Tailscale through this router's own line.
ts_local_addr() {
    local a="$1" own="$2" n
    for n in $own; do [ "${n%:*}" = "$a" ] && return 0; done
    # ipcalc.sh takes "ip/prefix" only ("ip prefix" gives "Not a dotted quad" and no answer: a loop slipped through)
    for n in $(ip -4 route show scope link 2>/dev/null | awk '$1 ~ /\// { print $1 }'); do
        [ "$(ipcalc.sh "$a/${n#*/}" 2>/dev/null | sed -n 's/^NETWORK=//p')" = "${n%/*}" ] && return 0
    done
    return 1
}
ts_own_addrs() { jsonfilter -s "$("$TS_BIN" status --json 2>/dev/null)" -e '@.Self.Addrs[*]' 2>/dev/null | tr '\n' ' '; }
# an exit node is in use when Tailscale's routing table (52) has a default route: cheap enough to ask every 5 s
ts_exit_set() { ip route show table 52 2>/dev/null | grep -q '^default'; }
# Does the internet answer now? Two well-known addresses, so one being down is not a false alarm.
ts_net_ok() { ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1 || ping -c 1 -W 2 8.8.8.8 >/dev/null 2>&1; }
# the same, quicker, for trying an exit node (the home has no internet while a bad one is being tried)
ts_net_quick() { ping -c 1 -W 1 1.1.1.1 >/dev/null 2>&1 || ping -c 1 -W 1 8.8.8.8 >/dev/null 2>&1; }

# The exit-node guard (a second process of the Tailscale service, see tailscale.init): while an exit node is in use,
# check the internet every 5 s; after 3 failures in a row (at most about 30 s: the exit node went offline, lost its own
# internet, or sends it back through this router in a loop) go back to this router's own lines and leave an event.
ts_watch() {
    local fails=0 xip name k=0
    while sleep 5; do
        # once a minute: Tailscale still has its address (see ts_addr_ok)
        k=$((k + 1))
        if [ $k -ge 12 ]; then k=0; ts_addr_ok || { ts_heal && return 0; }; fi
        ts_exit_set || { fails=0; continue; }
        if ts_net_ok; then fails=0; continue; fi
        fails=$((fails + 1))
        [ $fails -ge 3 ] || continue
        set -- $("$TS_BIN" status 2>/dev/null | awk '{ t = $0; gsub(/offers exit node/, "", t) } $1 ~ /^100\./ && t ~ /exit node/ { print $1, $2; exit }')
        xip=$1; name=$2
        "$TS_BIN" set --exit-node= >/dev/null 2>&1
        [ -n "$xip" ] && ts_bad_add "$xip" "$name"
        logger -t tailscale "exit node ${name:-?} passed no internet for 30 s: back to this router's own lines, not used again"
        sh /usr/lib/mwadmin/events.sh add sys warn "The exit node ${name:-on Tailscale} stopped passing internet, so the home internet went back to this router's own lines. This router will not use that exit node again." >/dev/null 2>&1
        fails=0
    done
}

# Is Tailscale's own address on tailscale0? Signed in but without it, the router cannot answer any Tailscale device
# (its replies went out the internet line instead), and Tailscale does not notice. Cheap: the Tailscale program is only
# asked when the address is missing (also before sign-in, when there is none to have).
ts_addr_ok() {
    ip -4 addr show dev tailscale0 2>/dev/null | grep -q ' inet ' && return 0
    [ -z "$("$TS_BIN" ip -4 2>/dev/null)" ]
}
# Restart Tailscale, which sets its addresses and routes again; at most once every 5 minutes (answers 1 when skipped).
# The restart stops this guard too, so it runs in its own session.
TS_HEAL=/tmp/tailscale-heal
ts_heal() {
    local now last
    now=$(cut -d. -f1 /proc/uptime); last=$(cat "$TS_HEAL" 2>/dev/null)
    [ -n "$last" ] && [ $((now - last)) -lt 300 ] && return 1
    echo "$now" > "$TS_HEAL"
    logger -t tailscale "tailscale0 lost its address: restarting Tailscale"
    setsid /etc/init.d/tailscale restart >/dev/null 2>&1 </dev/null &
}

# Exit nodes that did not work for this router are never used by it again (owner's rule, Dec 7 2026): a device that
# was refused (behind this router), failed the try-out, or was dropped by the guard. Kept on the router's own storage
# (/etc/tailscale, kept across updates); cleared only by removing Tailscale. One line per device: "<tailscale ip> <name>".
TS_BAD=/etc/tailscale/bad-exit
ts_bad() { grep -q "^$1 " "$TS_BAD" 2>/dev/null; }
ts_bad_add() { ts_bad "$1" && return 0; mkdir -p "${TS_BAD%/*}"; echo "$1 ${2:-?}" >> "$TS_BAD"; }
ts_running() { [ -x "$TS_BIN" ] && "$TS_BIN" debug prefs >/dev/null 2>&1; }
ts_lan() { ip -4 route show dev br-lan scope link proto kernel 2>/dev/null | awk '{ print $1; exit }'; }

# Where the programs run from now: "USB drive" or "memory".
ts_where() {
    local t; t=$(readlink "$TS_BIN" 2>/dev/null)
    case "$t" in
        /mnt/flash/*) echo "router's own flash" ;;
        /mnt/*) echo "USB drive" ;;
        /tmp/*) echo "memory" ;;
    esac
}

# Where a new install would run from: the first writable USB drive with 70 MB free, else memory with 120 MB free.
ts_space() {
    local m a
    # the router's extra flash (init.d/mwflash): Tailscale takes 13 MB there, compressed
    if grep -q " /mnt/flash " /proc/mounts && [ -w /mnt/flash ]; then
        a=$(df -k /mnt/flash 2>/dev/null | awk 'NR == 2 { print $4 }')
        [ "${a:-0}" -ge 20480 ] && { echo "router's own flash"; return 0; }
    fi
    for m in /mnt/mw/*; do
        [ -d "$m" ] && [ -w "$m" ] || continue
        a=$(df -k "$m" 2>/dev/null | awk 'NR == 2 { print $4 }')
        [ "${a:-0}" -ge 71680 ] && { echo "USB drive"; return 0; }
    done
    a=$(awk '/^MemAvailable:/ { print $2 }' /proc/meminfo)
    [ "${a:-0}" -ge 122880 ] && { echo "memory"; return 0; }
    return 1
}

# The current Tailscale settings: P_AR (advertised routes), P_HN (name), P_WR (wants to run), P_NF (firewall mode).
ts_prefs() {
    P_AR=""; P_HN=""; P_WR=""; P_NF=""
    local j; j=$("$TS_BIN" debug prefs 2>/dev/null) || return 1
    eval "$(jsonfilter -s "$j" -e 'P_AR=@.AdvertiseRoutes[*]' -e 'P_HN=@.Hostname' -e 'P_WR=@.WantRunning' -e 'P_NF=@.NetfilterMode' 2>/dev/null)"
}
ts_has() { case " $1 " in *" $2 "*) return 0 ;; esac; return 1; }

# The name on the tailnet: the one already set, else this router's own name, in the letters Tailscale allows.
ts_name() {
    local n="$P_HN"
    [ -n "$n" ] || n=$(uci -q get system.@system[0].hostname)
    n=$(printf '%s' "$n" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9-' '-' | sed 's/^-*//; s/-*$//' | cut -c1-63)
    echo "${n:-router}"
}

# Wait up to <seconds> for the Tailscale service to answer.
ts_wait() {
    local i=0
    while [ $i -lt "$1" ]; do ts_running && return 0; sleep 2; i=$((i + 2)); done
    return 1
}

# ts_up <share 0|1> <exit 0|1>: start the service if needed, then connect (or get the sign-in link, which the
# status shows as auth_url). Runs in the background: "tailscale up" waits until the sign-in is done.
ts_up() {
    local share="$1" exitn="$2" lan routes="" adv=false
    ts_running || { /etc/init.d/tailscale start >/dev/null 2>&1; ts_wait 180 || { echo "Tailscale did not start."; return 1; }; }
    ts_prefs
    lan=$(ts_lan)
    [ "$share" = 1 ] && [ -n "$lan" ] && routes="$lan"
    [ "$exitn" = 1 ] && adv=true
    "$TS_BIN" up --reset --netfilter-mode=off --accept-dns=false --hostname="$(ts_name)" \
        --advertise-routes="$routes" --advertise-exit-node="$adv" --timeout=600s
}

# The zone, forwardings and the open UDP port Tailscale needs; nothing is changed when they are already there.
# Sets TS_NC_RESTART=1 when Tailscale must be restarted to get its addresses back (the old interface was removed).
ts_netcfg() {
    local ch=0 f n r s d
    TS_NC_RESTART=0
    # tailscale0 is NOT a network interface (no network.tailscale): the network service wiped Tailscale's addresses and
    # routes every time it set that interface up again (any ifup, network restart or mode switch) and Tailscale never
    # put them back, so no Tailscale device could reach the router any more (67.1, Dec 7 2026). The firewall zone names
    # the device itself instead.
    if uci -q get network.tailscale >/dev/null; then
        uci delete network.tailscale
        uci commit network
        ubus call network reload >/dev/null 2>&1
        TS_NC_RESTART=1
    fi
    if ! uci -q get firewall.tailscale >/dev/null; then
        uci set firewall.tailscale=zone
        uci set firewall.tailscale.name=tailscale
        uci set firewall.tailscale.input=ACCEPT
        uci set firewall.tailscale.output=ACCEPT
        uci set firewall.tailscale.forward=ACCEPT
        ch=1
    fi
    uci -q get firewall.tailscale.network >/dev/null && { uci delete firewall.tailscale.network; ch=1; }
    case " $(uci -q get firewall.tailscale.device) " in
        *" tailscale0 "*) ;;
        *) uci add_list firewall.tailscale.device=tailscale0; ch=1 ;;
    esac
    # traffic from home devices out to Tailscale (an exit node, another device) leaves with this router's address
    [ "$(uci -q get firewall.tailscale.masq)" = 1 ] || { uci set firewall.tailscale.masq=1; ch=1; }
    for f in ts_to_lan:tailscale:lan ts_to_wan:tailscale:wan lan_to_ts:lan:tailscale; do
        n=${f%%:*}; r=${f#*:}; s=${r%%:*}; d=${r#*:}
        uci -q get "firewall.$n" >/dev/null && continue
        uci set "firewall.$n=forwarding"; uci set "firewall.$n.src=$s"; uci set "firewall.$n.dest=$d"; ch=1
    done
    if ! uci -q get firewall.ts_udp >/dev/null; then
        uci set firewall.ts_udp=rule
        uci set firewall.ts_udp.name=Allow-Tailscale
        uci set firewall.ts_udp.src=wan
        uci set firewall.ts_udp.proto=udp
        uci set firewall.ts_udp.dest_port=41641
        uci set firewall.ts_udp.target=ACCEPT
        ch=1
    fi
    # Traffic from Tailscale enters the home network with this router's address, as Tailscale's own rules used to do:
    # with a 100.x source, devices that trust only the home network refused it (Router 1's SSH, Dec 7 2026).
    if ! uci -q get firewall.ts_snat >/dev/null; then
        uci set firewall.ts_snat=nat
        uci set firewall.ts_snat.name=Tailscale-to-home
        uci set firewall.ts_snat.family=ipv4
        uci set firewall.ts_snat.src=lan
        uci set firewall.ts_snat.src_ip=100.64.0.0/10
        uci add_list firewall.ts_snat.proto=all
        uci set firewall.ts_snat.target=MASQUERADE
        ch=1
    fi
    [ $ch = 1 ] && { uci commit firewall; /etc/init.d/firewall reload >/dev/null 2>&1; }
    return 0
}

# Put the start-up files in place from the templates. Answers 0 when one of them changed.
ts_files() {
    local changed=1 f
    cmp -s "$TS_TPL/tailscale.init" /etc/init.d/tailscale || changed=0
    cp "$TS_TPL/tailscale.init" /etc/init.d/tailscale && chmod 755 /etc/init.d/tailscale || return 2
    cp "$TS_TPL/tailscale.cli" /usr/sbin/tailscale && chmod 755 /usr/sbin/tailscale
    mkdir -p /etc/hotplug.d/block
    cp "$TS_TPL/99-tailscale.hotplug" /etc/hotplug.d/block/99-tailscale
    for f in $TS_FILES; do grep -qxF "$f" /etc/sysupgrade.conf 2>/dev/null || echo "$f" >> /etc/sysupgrade.conf; done
    return $changed
}

ts_install() {
    local place
    place=$(ts_space) || { echo "Not enough room. Tailscale needs a USB drive with 70 MB free, or 120 MB of free memory."; return 1; }
    echo "The programs will run from the $place."
    echo "Refreshing the package lists..."
    apk update >/dev/null 2>&1
    if ! { [ -e /dev/net/tun ] || { modprobe tun 2>/dev/null; [ -e /dev/net/tun ]; }; }; then
        echo "Installing the tunnel driver (kmod-tun)..."
        apk add --no-interactive kmod-tun || return 1
        modprobe tun 2>/dev/null
    fi
    ts_files; [ $? = 2 ] && { echo "The start-up files are missing from this software."; return 1; }
    ts_netcfg
    /etc/init.d/tailscale enable
    echo "Downloading, checking and starting Tailscale (about a minute)..."
    /etc/init.d/tailscale restart
    ts_wait 240 || { echo "Tailscale did not start. See System log (tailscale)."; return 1; }
    "$TS_BIN" set --netfilter-mode=off >/dev/null 2>&1
    echo "Tailscale is installed. Press Sign in on the Tailscale page."
}

ts_remove() {
    ts_running && "$TS_BIN" logout >/dev/null 2>&1
    [ -x /etc/init.d/tailscale ] && { /etc/init.d/tailscale stop; /etc/init.d/tailscale disable; }
    rm -f /etc/init.d/tailscale /usr/sbin/tailscale /etc/hotplug.d/block/99-tailscale "$TS_LOG"
    rm -rf /etc/tailscale /tmp/tsbin /tmp/tailscale-bin /mnt/flash/tailscale /mnt/mw/*/.baytaar-system/tailscale
    local f t=/tmp/sysupgrade.conf.$$ a=""
    for f in $TS_FILES; do a="$a -e $f"; done
    grep -vxF $a /etc/sysupgrade.conf > "$t" 2>/dev/null; cat "$t" > /etc/sysupgrade.conf; rm -f "$t"
    for f in firewall.ts_snat firewall.ts_udp firewall.ts_to_lan firewall.ts_to_wan firewall.lan_to_ts firewall.tailscale; do uci -q delete "$f"; done
    uci commit firewall; /etc/init.d/firewall reload >/dev/null 2>&1
    uci -q delete network.tailscale && { uci commit network; ubus call network reload >/dev/null 2>&1; }
    ip link del tailscale0 2>/dev/null
    echo "Tailscale is removed from this router. Remove it from your Tailscale account too (admin console, Machines)."
}

# After a software update: newer start-up files, and Tailscale kept out of the firewall.
ts_refresh() {
    ts_installed || return 0
    # not Mode 1 any more: Tailscale stays off (the start-up file also refuses to start it)
    if ! ts_mode_ok; then
        /etc/init.d/tailscale stop >/dev/null 2>&1
        log "tailscale: off, it is only available in Mode 1"
        return 0
    fi
    [ -f "$TS_TPL/tailscale.init" ] || return 0
    ts_netcfg
    if ts_files || [ "$TS_NC_RESTART" = 1 ]; then
        log "tailscale: new start-up files or network settings, restarting"
        /etc/init.d/tailscale enabled && /etc/init.d/tailscale restart
    elif ts_running; then
        ts_prefs
        [ "$P_NF" = 0 ] || "$TS_BIN" set --netfilter-mode=off >/dev/null 2>&1
    fi
    return 0
}

# ------------------------------------------------------------------ panel API

api_tailscale_get() {
    local inst=0 run=0 job=0 space="" where="" lan share=0 exitn=0 share_ok=0 exit_ok=0 nf_ok=1 peers="" pf=1
    local ST="" AU="" IPS="" HN="" PR="" AL="" EX="" VER="" TN="" DNS="" XN="" XO="" OWN="" ip ipaddr name os st how ex seen addr using home last=""
    local allowed=0; ts_mode_ok && allowed=1
    ts_installed && inst=1
    [ -f "$JOB_DIR/title" ] && grep -q "Tailscale" "$JOB_DIR/title" 2>/dev/null && job_running && job=1
    space=$(ts_space)
    lan=$(ts_lan)
    if [ $inst = 1 ] && ts_running; then
        run=1
        where=$(ts_where)
        eval "$(jsonfilter -s "$("$TS_BIN" status --json 2>/dev/null)" -e 'ST=@.BackendState' -e 'AU=@.AuthURL' \
            -e 'IPS=@.Self.TailscaleIPs[*]' -e 'HN=@.Self.HostName' -e 'PR=@.Self.PrimaryRoutes[*]' \
            -e 'AL=@.Self.AllowedIPs[*]' -e 'EX=@.Self.KeyExpiry' -e 'VER=@.Version' -e 'TN=@.CurrentTailnet.Name' \
            -e 'DNS=@.Self.DNSName' -e 'XN=@.ExitNodeStatus.TailscaleIPs[0]' -e 'XO=@.ExitNodeStatus.Online' -e 'OWN=@.Self.Addrs[*]' 2>/dev/null)"
        XN=${XN%%/*}
        ts_prefs
        [ -n "$lan" ] && ts_has "$P_AR" "$lan" && share=1
        ts_has "$P_AR" "0.0.0.0/0" && exitn=1
        [ -n "$lan" ] && ts_has "$PR" "$lan" && share_ok=1
        ts_has "$AL" "0.0.0.0/0" && exit_ok=1
        [ -z "$P_NF" ] || [ "$P_NF" = 0 ] || nf_ok=0
        ip=${IPS%% *}
        if [ "$ST" = Running ]; then
            # "|" between fields: with a tab, read merges an empty field (no via, no last seen) into the next one
            while IFS='|' read -r ipaddr name os st how ex seen addr using; do
                [ -n "$ipaddr" ] || continue
                [ $pf = 1 ] && pf=0 || peers="$peers,"
                home=0; [ -n "$addr" ] && ts_local_addr "$addr" "$OWN" && home=1
                [ "$ipaddr" = "$XN" ] && using=1
                peers="$peers{$(jstr ip "$ipaddr"),$(jstr name "$name"),$(jstr os "$os"),$(jstr state "$st"),$(jstr via "$how"),$(jbool exit_offer "$ex"),$(jstr seen "$seen"),$(jbool at_home "$home"),$(jbool exit_in_use "$using"),$(jbool exit_failed "$(ts_bad "$ipaddr" && echo 1)")}"
            done <<EOF
$("$TS_BIN" status 2>/dev/null | awk -v self="$ip" '
    $1 ~ /^100\./ && $1 != self {
        rest = ""; for (i = 5; i <= NF; i++) rest = rest " " $i
        st = "online"; how = ""; seen = ""
        if (rest ~ /offline/) st = "offline"; else if (rest ~ /active/) st = "active"
        if (rest ~ /direct/) how = "direct"; else if (rest ~ /relay/) how = "relay"
        if (match(rest, /last seen [^,;]*/)) seen = substr(rest, RSTART + 10, RLENGTH - 10)
        addr = ""; if (match(rest, /direct [0-9.]+/)) addr = substr(rest, RSTART + 7, RLENGTH - 7)
        offer = (rest ~ /offers exit node/) ? 1 : 0
        t = rest; gsub(/offers exit node/, "", t); using = (t ~ /exit node/) ? 1 : 0
        printf "%s|%s|%s|%s|%s|%s|%s|%s|%s\n", $1, $2, $4, st, how, offer, seen, addr, using
    }')
EOF
        fi
    elif [ $inst = 1 ]; then
        where=""
    fi
    [ -s "$TS_LOG" ] && last=$(grep -v "^$" "$TS_LOG" | grep -iv "https://login" | tail -n 2)
    json_ok "$(jbool installed $inst),$(jbool running $run),$(jbool installing $job),$(jstr space "$space"),$(jstr where "$where"),$(jstr state "$ST"),$(jstr auth_url "$AU"),$(jstr ip "$ip"),$(jstr name "${HN:-$P_HN}"),$(jstr dns "${DNS%.}"),$(jstr account "$TN"),$(jstr expiry "$EX"),$(jstr version "${VER%% *}"),$(jstr lan "$lan"),$(jbool share $share),$(jbool share_ok $share_ok),$(jbool exit $exitn),$(jbool exit_ok $exit_ok),$(jbool firewall_ok $nf_ok),$(jstr last "$last"),$(jbool allowed $allowed),$(jstr exit_node "$XN"),$(jbool exit_node_online "$XO"),\"peers\":[$peers]"
}

# Send this router's internet (and so the whole home's) through another device's exit node, or stop (ip "").
api_tailscale_exitnode() {
    ts_mode_ok || { json_error "$TS_MODE_MSG"; return; }
    ts_running || { json_error "Tailscale is not running."; return; }
    local ip addr; ip=$(bodyval ip)
    if [ -z "$ip" ]; then
        "$TS_BIN" set --exit-node= >/dev/null 2>&1 || { json_error "Tailscale did not accept the change."; return; }
        log "tailscale: exit node off"
        json_ok "$(jstr message 'The internet goes out through your own lines again.')"
        return
    fi
    case "$ip" in 100.*) ;; *) json_error "Choose a device from the list."; return ;; esac
    printf '%s' "$ip" | grep -qE '^100\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$' || { json_error "Choose a device from the list."; return; }
    if ts_bad "$ip"; then
        json_error "That device did not work as an exit node for this router before, so this router does not use it again."
        return
    fi
    local pname; pname=$("$TS_BIN" status 2>/dev/null | awk -v p="$ip" '$1 == p { print $2; exit }')
    addr=$("$TS_BIN" status 2>/dev/null | awk -v p="$ip" '$1 == p { if (match($0, /direct [0-9.]+/)) print substr($0, RSTART + 7, RLENGTH - 7); exit }')
    if [ -n "$addr" ] && ts_local_addr "$addr" "$(ts_own_addrs)"; then
        ts_bad_add "$ip" "$pname"
        json_error "That device is connected behind this router. Its internet comes through here, so using it would go round in a loop and cut the internet."
        return
    fi
    # a device cannot offer an exit node and use one at the same time; the home network stays reachable
    "$TS_BIN" set --exit-node="$ip" --exit-node-allow-lan-access=true --advertise-exit-node=false >/tmp/ts-exit.err 2>&1 || {
        json_error "Tailscale did not accept it: $(head -n 1 /tmp/ts-exit.err)"; return; }
    # Try it before keeping it: no internet within about 12 s (offline, no internet of its own, or a loop through
    # this router that the address check could not see, e.g. a device at home connected through a relay) = undo.
    local i=0 ok=0
    while [ $i -lt 4 ]; do sleep 1; ts_net_quick && { ok=1; break; }; i=$((i + 1)); done   # at most about 12 s
    if [ $ok = 0 ]; then
        "$TS_BIN" set --exit-node= >/dev/null 2>&1
        ts_bad_add "$ip" "$pname"
        log "tailscale: exit node $ip passed no internet, undone, not used again"
        json_error "No internet came through that device, so the router went straight back to its own lines and will not use it again. The device may be offline, have no internet of its own, or get its internet through this router."
        return
    fi
    log "tailscale: exit node $ip"
    json_ok "$(jstr message 'The home internet now goes out through that device. If it stops passing internet, the router goes back to its own lines within 30 seconds.')"
}

api_tailscale_install() {
    ts_mode_ok || { json_error "$TS_MODE_MSG"; return; }
    ts_space >/dev/null || { json_error "Not enough room. Plug in a USB drive with at least 70 MB free, then try again."; return; }
    job_start "Installing Tailscale" "sh /usr/lib/mwadmin/tailscale.sh install" || return
    json_ok "$(jbool job 1),$(jstr message 'Installing Tailscale. This takes about a minute.')"
}

api_tailscale_remove() {
    ts_installed || { json_error "Tailscale is not installed."; return; }
    job_start "Removing Tailscale" "sh /usr/lib/mwadmin/tailscale.sh remove" || return
    json_ok "$(jbool job 1),$(jstr message 'Removing Tailscale.')"
}

# Connect, or get the sign-in link. Settings stay as they are; the first time, the home network is shared.
api_tailscale_up() {
    ts_mode_ok || { json_error "$TS_MODE_MSG"; return; }
    ts_installed || { json_error "Tailscale is not installed."; return; }
    local share=1 exitn=0 lan
    if ts_running && ts_prefs && [ -n "$P_HN" ]; then
        lan=$(ts_lan); share=0
        [ -n "$lan" ] && ts_has "$P_AR" "$lan" && share=1
        ts_has "$P_AR" "0.0.0.0/0" && exitn=1
    fi
    : > "$TS_LOG"
    setsid sh /usr/lib/mwadmin/tailscale.sh up "$share" "$exitn" </dev/null >"$TS_LOG" 2>&1 &
    log "tailscale: connecting"
    json_ok "$(jstr message 'Connecting to Tailscale...')"
}

api_tailscale_down() {
    ts_running || { json_error "Tailscale is not running."; return; }
    "$TS_BIN" down >/dev/null 2>&1 || { json_error "Could not turn Tailscale off."; return; }
    log "tailscale: turned off"
    json_ok "$(jstr message 'Tailscale is off. Devices can no longer reach the home network through it.')"
}

api_tailscale_logout() {
    ts_running || { json_error "Tailscale is not running."; return; }
    "$TS_BIN" logout >/dev/null 2>&1
    log "tailscale: signed out"
    json_ok "$(jstr message 'Signed out. Press Sign in to connect this router to a Tailscale account again.')"
}

api_tailscale_settings() {
    ts_mode_ok || { json_error "$TS_MODE_MSG"; return; }
    ts_running || { json_error "Tailscale is not running."; return; }
    local share exitn lan routes="" adv=false
    share=$(bodyval share); exitn=$(bodyval exit)
    case "$share$exitn" in 00|01|10|11) ;; *) json_error "share and exit must be 0 or 1."; return ;; esac
    lan=$(ts_lan)
    [ "$share" = 1 ] && { [ -n "$lan" ] || { json_error "This router has no home network address."; return; }; routes="$lan"; }
    [ "$exitn" = 1 ] && adv=true
    "$TS_BIN" set --advertise-routes="$routes" --advertise-exit-node="$adv" >/dev/null 2>&1 || { json_error "Tailscale did not accept the change."; return; }
    log "tailscale: share home network $share, exit node $exitn"
    json_ok "$(jstr message 'Saved.')"
}

case "${0##*/}" in
    tailscale.sh)
        . /usr/lib/mwadmin/common.sh
        case "$1" in
            install) ts_install ;;
            remove)  ts_remove ;;
            refresh) ts_refresh ;;
            up)      ts_up "$2" "$3" ;;
            watch)   ts_watch ;;
        esac ;;
esac
