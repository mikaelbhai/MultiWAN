#!/bin/sh
# /usr/lib/mwadmin/routefix.sh <interface> <device> - mwan3's per-line routing table must have a default route.
#
# Found on a fresh EA8100 install (Dec 1 2026): devices had no internet while the router itself did. mwan3 sends a
# line's traffic through that line's own routing table; the table had no default route, so every packet hit mwan3's
# "unreachable" rule. Why: while a line's cable (re)links, the kernel keeps its routes marked "dead linkdown"; mwan3
# 2.12 copies them into the line's table with those words and "ip route" refuses them ('"dead" is garbage'). Whether
# the table ends up right is a race (reproduced with "ifup wan1"), most often on a static line.
#
# Called by /etc/hotplug.d/iface/17-mwan3-routefix after every line comes up: wait (at most 40 s) for the link and for
# mwan3 to build the table; if the line's table still has no default route, copy the line's routes from the main table
# with "dead" / "linkdown" taken out, and say so in the system log (mwan3-routefix).

iface="$1"; dev="$2"
[ -n "$iface" ] && [ -n "$dev" ] || exit 0
/etc/init.d/mwan3 enabled 2>/dev/null || exit 0           # Router 2 / access point / node modes have no mwan3

. /lib/functions.sh
. /lib/mwan3/common.sh 2>/dev/null
. /lib/mwan3/mwan3.sh 2>/dev/null
command -v mwan3_get_iface_id >/dev/null 2>&1 || exit 0
config_load mwan3
id=""; mwan3_get_iface_id id "$iface"
case "$id" in ''|0|*[!0-9]*) exit 0 ;; esac               # not a line mwan3 manages

i=0
while [ $i -lt 40 ]; do
    if [ "$(cat "/sys/class/net/$dev/carrier" 2>/dev/null)" = "1" ] && ! ip -4 route show dev "$dev" 2>/dev/null | grep -qE 'linkdown|dead'; then break; fi
    i=$((i + 1)); sleep 1
done
sleep 5                                                    # mwan3 builds the table itself first; step in only when it did not

ip -4 route show table "$id" 2>/dev/null | grep -q '^default' && exit 0
ip -4 route show dev "$dev" 2>/dev/null | grep -q '^default' || exit 0     # no default for this line in the main table either

ip -4 route show dev "$dev" 2>/dev/null | sed -e 's/ dead//g' -e 's/ linkdown//g' | while read -r r; do
    # shellcheck disable=SC2086
    ip -4 route replace $r dev "$dev" table "$id" 2>/dev/null
done
if ip -4 route show table "$id" 2>/dev/null | grep -q '^default'; then
    logger -t mwan3-routefix "$iface ($dev): mwan3 table $id had no default route; copied the line's routes from the main table"
else
    logger -t mwan3-routefix "$iface ($dev): mwan3 table $id has no default route and copying did not help"
fi
