#!/bin/sh
# /usr/lib/mwadmin/wanpanel.sh - the panel from the WAN side, for the WAN's own PRIVATE network only.
#
# A router plugged into another router (Router 2 on Router 1, a router behind an ISP modem that hands out
# 192.168.x addresses, ...) gets a private WAN address from that network's DHCP server. People on that network
# should be able to open the panel at that address: http://<wan address>/ and :8080. In every mode.
#
# Who can reach it: only devices in the same private subnet as the WAN address (e.g. 192.168.67.0/24 for a WAN
# address of 192.168.67.73/24). A WAN with a PUBLIC address gets nothing here: the internet never sees the panel
# (that stays the opt-in Remote access page). Addresses from 100.64.0.0/10 (ISP carrier-grade NAT, shared with
# other customers) are not private for this purpose and get nothing either.
#
# How: the panel listens only on LAN addresses (init.d/mwadmin, by design), so a packet to the WAN address is
# redirected (DNAT) to the LAN address and the same port. fw4 already accepts redirected connections from the WAN
# zone ("ct status dnat accept"). The rules live in their own nftables table, ip mwwanpanel, so a firewall reload
# never removes them and they never touch fw4's own rules.
#
# Access point and node modes have no WAN: the panel is on the LAN address, which already IS an address on the
# upstream network, so there is nothing to do and the table is removed.
#
# SSH too, the same way and for the same people: port 22 (or dropbear's own port) on the private WAN address is
# redirected to the LAN address. Logins still need the key or the password. Turn off on its own with:
# uci set mwadmin.@main[0].wan_ssh=0 (then wanpanel.sh apply).
#
# Kept current by /etc/hotplug.d/iface/96-mwwanpanel (every ifup / ifdown / ifupdate: DHCP may change the address)
# and by the panel's start. Turn off with: uci set mwadmin.@main[0].wan_panel=0 (then wanpanel.sh apply).
#
#   wanpanel.sh apply    work out the rules from the current addresses and load them
#   wanpanel.sh clear    remove them
#   wanpanel.sh status   what is open, one line per WAN address
#   wanpanel.sh rules    print the nftables rules it would load (changes nothing)

T=mwwanpanel
STATE=/tmp/mwadmin/wanpanel.txt

is_private() {
    case "$1" in
        10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*) return 0 ;;
    esac
    return 1
}

wan_networks() {
    local i=0 n
    while uci -q get firewall.@zone[$i] >/dev/null; do
        if [ "$(uci -q get firewall.@zone[$i].name)" = "wan" ]; then
            for n in $(uci -q get firewall.@zone[$i].network); do echo "$n"; done
        fi
        i=$((i + 1))
    done
}

# one "dev addr network/prefix" line per WAN interface that is up with a private IPv4 address
private_wans() {
    local n st dev addr mask NETWORK PREFIX
    for n in $(wan_networks); do
        st=$(ifstatus "$n" 2>/dev/null) || continue
        [ "$(echo "$st" | jsonfilter -e '@.up' 2>/dev/null)" = "true" ] || continue
        dev=$(echo "$st" | jsonfilter -e '@.l3_device' 2>/dev/null)
        addr=$(echo "$st" | jsonfilter -e '@["ipv4-address"][0].address' 2>/dev/null)
        mask=$(echo "$st" | jsonfilter -e '@["ipv4-address"][0].mask' 2>/dev/null)
        [ -n "$dev" ] && [ -n "$addr" ] && [ -n "$mask" ] || continue
        is_private "$addr" || continue
        NETWORK=""; PREFIX=""
        eval "$(ipcalc.sh "$addr/$mask" 2>/dev/null | grep -E '^(NETWORK|PREFIX)=')"
        [ -n "$NETWORK" ] && [ -n "$PREFIX" ] || continue
        echo "$n $dev $addr $NETWORK/$PREFIX"
    done
}

# dropbear's port, or nothing when SSH from the private WAN network is turned off
ssh_port() {
    [ "$(uci -q get mwadmin.@main[0].wan_ssh)" = "0" ] && return 0
    local p; p=$(uci -q get dropbear.@dropbear[0].Port); [ -n "$p" ] || p=22
    echo "$p"
}

rules() {
    local lan port ssh n dev addr net
    [ "$(uci -q get mwadmin.@main[0].wan_panel)" = "0" ] && return 0
    lan=$(uci -q get network.lan.ipaddr); lan=${lan%%/*}
    [ -n "$lan" ] || return 0                       # access point / node: the panel already is on the upstream network
    port=$(uci -q get mwadmin.@main[0].port); [ -n "$port" ] || port=8080
    ssh=$(ssh_port)
    private_wans | while read -r n dev addr net; do
        echo "iifname \"$dev\" ip saddr $net ip daddr $addr tcp dport { 80, $port } dnat to $lan comment \"panel from $n ($net)\""
        [ -n "$ssh" ] && echo "iifname \"$dev\" ip saddr $net ip daddr $addr tcp dport $ssh dnat to $lan comment \"ssh from $n ($net)\""
    done
}

# fw4 rejects anything from the WAN zone it has no rule for, redirected or not (it only adds its own "accept
# redirected" when the firewall config has port forwards). So one rule goes INTO fw4, through its include folder:
# at the top of input_wan, accept connections that were redirected (ct status dnat) to the panel's LAN address and
# ports. Only this script redirects to those, so nothing else is opened. Written only when it changes; fw4 reloads
# then (about a second; it keeps the include across every later reload and restart).
INC_DIR=/usr/share/nftables.d/chain-pre/input_wan
INC=$INC_DIR/50-mwwanpanel.nft
set_include() {     # $1 = rule text, or "" to remove
    local old=""
    [ -f "$INC" ] && old=$(cat "$INC")
    [ "$old" = "$1" ] && return 0
    if [ -n "$1" ]; then mkdir -p "$INC_DIR"; echo "$1" > "$INC"; else rm -f "$INC"; fi
    fw4 -q reload >/dev/null 2>&1 || /etc/init.d/firewall reload >/dev/null 2>&1
}

clear_table() { nft delete table ip $T 2>/dev/null; rm -f "$STATE"; set_include ""; }

apply() {
    local r f lan port ssh
    r=$(rules)
    if [ -z "$r" ]; then clear_table; return 0; fi
    lan=$(uci -q get network.lan.ipaddr); lan=${lan%%/*}
    port=$(uci -q get mwadmin.@main[0].port); [ -n "$port" ] || port=8080
    ssh=$(ssh_port)
    set_include "ct status dnat ip daddr $lan tcp dport { 80, $port${ssh:+, $ssh} } counter accept comment \"!mwadmin: panel from the private WAN network\""
    f=/tmp/mwadmin/wanpanel.nft
    mkdir -p /tmp/mwadmin
    {
        echo "table ip $T"
        echo "delete table ip $T"
        echo "table ip $T {"
        echo "  chain pre {"
        echo "    type nat hook prerouting priority dstnat - 5; policy accept;"
        echo "$r" | sed 's/^/    /'
        echo "  }"
        echo "}"
    } > "$f"
    if nft -f "$f" 2>/tmp/mwadmin/wanpanel.err; then
        echo "$r" | sed -n 's/.*ip daddr \([0-9.]*\).*comment "panel from \([^ ]*\) (\(.*\))".*/\2 \1 \3/p' > "$STATE"
        logger -t mwadmin "panel open on the private WAN address(es): $(tr '\n' ';' < "$STATE")"
    else
        logger -t mwadmin "wanpanel: could not load the rules: $(head -c 300 /tmp/mwadmin/wanpanel.err)"
        return 1
    fi
}

status() {
    if nft list table ip $T >/dev/null 2>&1 && [ -s "$STATE" ]; then
        while read -r n addr net; do echo "open: http://$addr/ (from $net, via $n)"; done < "$STATE"
        [ -n "$(ssh_port)" ] && echo "ssh: open on the same address(es), port $(ssh_port)"
    else
        echo "closed: no WAN has a private address (or it is turned off, or this is an access point / node)"
    fi
}

L=/tmp/mwadmin/wanpanel.lock
case "$1" in
    apply|clear)
        mkdir -p /tmp/mwadmin
        lock "$L" 2>/dev/null                    # several WANs come up at once at boot: one run at a time
        if [ "$1" = apply ]; then apply; rc=$?; else clear_table; rc=0; fi
        lock -u "$L" 2>/dev/null
        exit $rc ;;
    status) status ;;
    rules)  rules ;;
    *) echo "usage: $0 apply|clear|status|rules" >&2; exit 2 ;;
esac
