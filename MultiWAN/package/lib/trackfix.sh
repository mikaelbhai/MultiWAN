#!/bin/sh
# trackfix.sh <wanN> - a line whose network blocks ping must not look broken.
#
# mwan3 decides a line is up when ping targets answer through it (track_ip). On a fresh install (Dec 1 2026) line 2's
# network blocked almost all ping while HTTPS worked fine, so the line flapped online / offline and was fixed by hand
# by adding the line's own gateway as a target. This does the same by itself, only when it is really that case:
#   none of the line's targets answer ping through it, BUT https://www.google.com/generate_204 works through it, AND
#   the line's gateway answers ping  ->  the gateway goes in front of the targets, and 1 answer is enough.
# Trade-off (said in the event): the line then counts as up while its modem / upstream router answers, even if that
# box has lost its own internet; the other checks and the website still show it. Undo: remove the gateway from the
# line's health-check addresses in the panel (or uci mwan3.<line>.track_ip).
# Called 30 s after a line is plugged in (hotplug 95-mwadmin-portdetect) and when a line goes offline (events.sh,
# at most every 30 minutes per line).
. /usr/lib/mwadmin/common.sh

iface="$1"
case "$iface" in wan1|wan2|wan3) ;; *) exit 0 ;; esac
/etc/init.d/mwan3 enabled 2>/dev/null || exit 0
[ "$(uci -q get mwan3.$iface)" = "interface" ] || exit 0
st=$(ifstatus "$iface" 2>/dev/null) || exit 0
dev=$(printf '%s' "$st" | jsonfilter -e '@.l3_device' 2>/dev/null)
gw=$(printf '%s' "$st" | jsonfilter -e '@.route[@.target="0.0.0.0"].nexthop' 2>/dev/null | head -n1)
[ -n "$dev" ] && [ -n "$gw" ] || exit 0
targets=$(uci -q get mwan3.$iface.track_ip)
[ -n "$targets" ] || exit 0
case " $targets " in *" $gw "*) exit 0 ;; esac                  # already checks its gateway

ok=0
for t in $targets; do ping -I "$dev" -c 2 -W 2 "$t" >/dev/null 2>&1 && { ok=1; break; }; done
[ $ok -eq 1 ] && exit 0                                          # ping works on this line: nothing to fix
code=$(curl -s -m 12 --connect-timeout 6 --interface "$dev" -o /dev/null -w '%{http_code}' https://www.google.com/generate_204 2>/dev/null)
[ "$code" = "204" ] || exit 0                                    # the line really has no internet: leave the checks alone
ping -I "$dev" -c 2 -W 2 "$gw" >/dev/null 2>&1 || exit 0          # the gateway does not answer either: nothing better to check

uci -q delete mwan3.$iface.track_ip
for t in $gw $targets; do uci add_list mwan3.$iface.track_ip="$t"; done
r=$(uci -q get mwan3.$iface.reliability)
[ -n "$r" ] && [ "$r" -gt 1 ] && uci set mwan3.$iface.reliability=1
uci commit mwan3
label=$(uci -q get mwan3.$iface.label); [ -n "$label" ] || label="$iface"
sh /usr/lib/mwadmin/events.sh add line warn "Line $label ($iface) blocks ping, which the router uses to check its lines, so it kept looking broken. It now also checks the line's gateway ($gw). If that modem or router loses its own internet, this check alone will not notice." >/dev/null 2>&1
log "trackfix: $iface ping blocked, https works; added gateway $gw to its health checks"
/etc/init.d/mwan3 restart >/dev/null 2>&1
