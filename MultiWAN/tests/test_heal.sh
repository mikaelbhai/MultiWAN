#!/bin/bash
PKG="${PKG:-$(cd "$(dirname "$0")/../package" && pwd)}"
# Tests: common.sh mw_panel_addr / mw_panel_heal, relay.sh answer() self-repair, fw.sh fw_install (check + undo).
T=$(cd "$(dirname "$0")" && pwd)
W=$T/heal_work; [ -d "$W" ] && find "$W" -mindepth 1 -delete; mkdir -p "$W/bin" "$W/ifaces"
export W
pass=0; fail=0
ok() { if [ "$1" = "$2" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: $3 (got '$1', want '$2')"; fi; }

cat > "$W/bin/uci" <<'EOF'
#!/bin/bash
[ "$1" = "-q" ] && shift
case "$1" in get) v=$(awk -v k="$2=" 'index($0,k)==1' "$W/uci.txt" 2>/dev/null | tail -n1); [ -n "$v" ] || exit 1; echo "${v#*=}" ;; esac
EOF
cat > "$W/bin/ubus" <<'EOF'
#!/bin/bash
i=${2#network.interface.}; [ -f "$W/ifaces/$i.json" ] && cat "$W/ifaces/$i.json" || exit 4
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
printf '#!/bin/bash\nexit 0\n' > "$W/bin/sleep"
# curl: answers only when the address it is asked is in $W/listening; -w prints the code; -D/-o are written
cat > "$W/bin/curl" <<'EOF'
#!/bin/bash
h=""; o=""; wfmt=""; url=""
while [ $# -gt 0 ]; do
    case "$1" in -D) h=$2; shift ;; -o) o=$2; shift ;; -w) wfmt=$2; shift ;; -m|-X|-H|--data-binary) shift ;; -*) ;; *) url=$1 ;; esac
    shift
done
echo "$url" >> "$W/curl.txt"
a=${url#http://}; a=${a%%:*}
if grep -qx "$a" "$W/listening" 2>/dev/null; then
    [ -n "$h" ] && printf 'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n' > "$h"
    [ -n "$o" ] && [ "$o" != /dev/null ] && echo '{"ok":true}' > "$o"
    [ -n "$wfmt" ] && printf 200
    exit 0
fi
[ -n "$wfmt" ] && printf 000
exit 7
EOF
# the panel service: "restart" moves the panel to $W/moveto (when set) and makes it answer there
cat > "$W/mwadmin_init" <<'EOF'
#!/bin/bash
echo "mwadmin $1" >> "$W/actions"
if [ -s "$W/moveto" ]; then
    a=$(cat "$W/moveto")
    sed -i '/^uhttpd.mwadmin.listen_http=/d' "$W/uci.txt"; echo "uhttpd.mwadmin.listen_http=$a:8080 $a:80" >> "$W/uci.txt"
    echo "$a" > "$W/listening"
fi
EOF
printf '#!/bin/bash\necho "event $*" >> "$W/actions"\n' > "$W/events.sh"
chmod +x "$W/bin/"* "$W/mwadmin_init"
export PATH="$W/bin:$PATH"

# --- common.sh helpers (paths pointed at the test folder) ---
sed -n '/^mw_lan_addr() {/,/^    return 1; }$/p' "$PKG/lib/common.sh" \
  | sed "s#/tmp/mwadmin#$W/run#g; s#/etc/init.d/mwadmin#$W/mwadmin_init#g; s#sh /usr/lib/mwadmin/events.sh#bash $W/events.sh#g" > "$W/c.sh"
. "$W/c.sh"
type mw_panel_heal >/dev/null 2>&1; ok $? 0 "helpers extracted"

echo "uhttpd.mwadmin.listen_http=192.168.20.73:8080 192.168.20.73:80" > "$W/uci.txt"
ok "$(mw_panel_addr)" 192.168.20.73 "panel address from uhttpd"
echo "uhttpd.mwadmin.listen_http=[::1]:8080 192.168.1.254:80 192.168.1.254:8080" > "$W/uci.txt"
ok "$(mw_panel_addr)" 192.168.1.254 "IPv6 and port 80 entries skipped"
printf 'mwadmin.@main[0].port=8443\nuhttpd.mwadmin.listen_http=10.0.0.1:8080 10.0.0.2:8443\n' > "$W/uci.txt"
ok "$(mw_panel_addr)" 10.0.0.2 "custom panel port"
echo "uhttpd.mwadmin.listen_http=0.0.0.0:8080" > "$W/uci.txt"
ok "$(mw_panel_addr)" 127.0.0.1 "all addresses: ask 127.0.0.1"
echo "network.lan.ipaddr=192.168.2.1/24" > "$W/uci.txt"
ok "$(mw_panel_addr)" 192.168.2.1 "no panel entry yet: the LAN address"
: > "$W/uci.txt"; echo 192.168.20.73 > "$W/brlan"
ok "$(mw_panel_addr)" 192.168.20.73 "nothing configured: br-lan"
rm -f "$W/brlan"

echo "uhttpd.mwadmin.listen_http=192.168.20.73:8080" > "$W/uci.txt"; echo 192.168.20.73 > "$W/listening"
mw_panel_answers; ok $? 0 "answers where it listens"
: > "$W/listening"
mw_panel_answers; ok $? 1 "no answer"

# the Router-2 case: panel listens on the old alias, which nothing can reach; a restart moves it
echo "uhttpd.mwadmin.listen_http=192.168.1.254:8080 192.168.1.254:80" > "$W/uci.txt"; : > "$W/listening"
echo 192.168.20.73 > "$W/moveto"; rm -f "$W/actions"
mw_panel_heal "test"; ok $? 0 "heal: restart brings it back"
ok "$(grep -c 'mwadmin restart' "$W/actions")" 1 "heal restarted the panel once"
grep -q "event add sys warn" "$W/actions"; ok $? 0 "heal adds an event"
grep -q "restarting it" "$W/log.txt"; ok $? 0 "heal logged"
: > "$W/listening"; rm -f "$W/actions"
mw_panel_heal "again"; ok $? 1 "heal: not again within 10 minutes"
[ -f "$W/actions" ]; ok $? 1 "no second restart"
echo $(( $(date +%s) - 700 )) > "$W/run/panel_heal_at"
mw_panel_heal "later"; ok $? 0 "heal allowed again after 10 minutes"
rm -f "$W/moveto"; : > "$W/listening"; echo $(( $(date +%s) - 700 )) > "$W/run/panel_heal_at"
mw_panel_heal "stuck"; ok $? 1 "heal: restart did not help"

# --- relay.sh answer(): a call that finds nothing listening heals once and asks again ---
sed -n '/^answer() {/,/^}/p' "$PKG/lib/relay.sh" > "$W/r.sh"
. "$W/r.sh"
PORT=8080; BASE=https://example.invalid/router; TOK=t; CAB=/dev/null
curl_any() { local a; for a in "$@"; do case "$a" in *relay.php*) echo "$a" >> "$W/posted" ;; esac; done; }
HEALS=0
mw_panel_heal() { HEALS=$((HEALS+1)); echo 192.168.20.73 > "$W/moveto"; "$W/mwadmin_init" restart; return 0; }
echo "uhttpd.mwadmin.listen_http=192.168.1.254:8080 192.168.1.254:80" > "$W/uci.txt"; : > "$W/listening"; rm -f "$W/posted" "$W/curl.txt"
( answer 11 GET /cgi-bin/mwadmin/status "" ; echo "$HEALS" > "$W/heals" )
ok "$(cat "$W/heals")" 1 "relay: healed once"
grep -q "code=200" "$W/posted"; ok $? 0 "relay: the website got the real answer after the heal"
ok "$(grep -c 'http://192.168.1.254:8080' "$W/curl.txt")" 1 "relay: first asked the old address"
ok "$(grep -c 'http://192.168.20.73:8080' "$W/curl.txt")" 1 "relay: then the new one"
# panel fine: no heal
rm -f "$W/posted"; HEALS=0
( answer 12 GET /cgi-bin/mwadmin/status "" ; echo "$HEALS" > "$W/heals" )
ok "$(cat "$W/heals")" 0 "relay: no heal when the panel answers"
grep -q "code=200" "$W/posted"; ok $? 0 "relay: answer passed on"
# heal refused (too soon): the website gets the failure, no second call
mw_panel_heal() { HEALS=$((HEALS+1)); return 1; }
: > "$W/listening"; rm -f "$W/posted" "$W/curl.txt"; HEALS=0
( answer 13 GET /cgi-bin/mwadmin/status "" ; echo "$HEALS" > "$W/heals" )
ok "$(cat "$W/heals")" 1 "relay: heal asked"
grep -q "code=502" "$W/posted"; ok $? 0 "relay: failure passed on when heal refused"
ok "$(wc -l < "$W/curl.txt" | tr -d ' ')" 1 "relay: only one call when heal refused"
# a path outside the panel is never replayed
rm -f "$W/posted"; ( answer 14 GET /etc/passwd "" ); [ -f "$W/posted" ]; ok $? 1 "relay: other paths ignored"

# --- fw.sh fw_install: check after the update, undo when the panel stops answering ---
awk '/^FW_ROOT=/{on=1} on{print} on && /^fw_install\(\)/{inst=1} inst && /^}$/{exit}' "$PKG/lib/fw.sh" > "$W/f.sh"
grep -q '^fw_install()' "$W/f.sh"; ok $? 0 "fw functions extracted"
R=$W/root; FW_DIR=$W/fwdir; FW_VERFILE=$R/etc/mwadmin/fw_version
log() { echo "$*" >> "$W/log.txt"; }
fw_current() { cat "$FW_VERFILE" 2>/dev/null || echo unknown; }
fw_state() { printf '%s\t%s\n' "$1" "$2" > "$W/state"; }
FW_ROOT=$R MW_INITD=$W/initd
. "$W/f.sh"
mkdir -p "$W/initd"; cp "$W/mwadmin_init" "$W/initd/mwadmin"
PANEL_OK=1
mw_panel_answers() { [ -f "$W/panel_ok" ]; }
mw_panel_addr() { echo 192.168.20.73; }

setup_tree() {   # the installed version 1.0 and an unpacked package 2.0
    rm -rf "$R" "$FW_DIR"; mkdir -p "$R/usr/lib/mwadmin" "$R/etc/mwadmin" "$FW_DIR/new/lib" "$FW_DIR/new/hotplug"
    echo old-relay > "$R/usr/lib/mwadmin/relay.sh"
    printf '#!/bin/sh\necho "setup $1" >> "%s/actions"; echo "$1" > "%s/etc/mwadmin/fw_version"\n' "$W" "$R" > "$R/usr/lib/mwadmin/setup.sh"
    printf '#!/bin/sh\necho "event $*" >> "%s/actions"\n' "$W" > "$R/usr/lib/mwadmin/events.sh"
    echo 1.0 > "$FW_VERFILE"
    echo new-relay > "$FW_DIR/new/lib/relay.sh"
    printf '#!/bin/sh\necho "setup $1" >> "%s/actions"; echo "$1" > "%s/etc/mwadmin/fw_version"\n' "$W" "$R" > "$FW_DIR/new/lib/setup.sh"
    echo new-hotplug > "$FW_DIR/new/hotplug/94"
    printf 'lib/relay.sh|/usr/lib/mwadmin/relay.sh|755\nlib/setup.sh|/usr/lib/mwadmin/setup.sh|755\nhotplug/94|/etc/hotplug.d/iface/94-mwlanaddr|644\n' > "$FW_DIR/new/files.txt"
    # apply.sh: copy every file to FW_ROOT, then the new setup.sh; APPLY_FAIL makes it stop after the first file
    cat > "$FW_DIR/new/apply.sh" <<EOF
#!/bin/sh
n=0
while IFS='|' read -r s d m; do
    mkdir -p "\$(dirname "$R\$d")"; cp "\$s" "$R\$d"; n=\$((n+1))
    [ -f "$W/apply_fail" ] && exit 1
done < files.txt
sh "$R/usr/lib/mwadmin/setup.sh" "\$1"
EOF
    rm -f "$W/actions" "$W/apply_fail"
}

# 1. a good update: kept
setup_tree; touch "$W/panel_ok"
fw_install 2.0
ok "$(cut -f1 "$W/state")" ok "good update: ok"
ok "$(cat "$R/usr/lib/mwadmin/relay.sh")" new-relay "good update: new files in place"
ok "$(cat "$FW_VERFILE")" 2.0 "good update: version 2.0"
[ -d "$FW_DIR/old" ]; ok $? 1 "good update: copy removed afterwards"

# 2. the panel stops answering after the update: undone
setup_tree; touch "$W/panel_ok"
cat > "$FW_DIR/new/apply.sh.wrap" <<EOF
EOF
# the panel answers before installing, not after: apply.sh removes the marker
sed -i "s#^sh \"$R/usr/lib/mwadmin/setup.sh\"#rm -f \"$W/panel_ok\"; &#" "$FW_DIR/new/apply.sh"
fw_install 2.0
ok "$(cut -f1 "$W/state")" failed "broken update: failed"
cut -f2 "$W/state" | grep -q "went back to version 1.0 by itself"; ok $? 0 "broken update: says it went back"
ok "$(cat "$R/usr/lib/mwadmin/relay.sh")" old-relay "broken update: old file back"
[ -f "$R/etc/hotplug.d/iface/94-mwlanaddr" ]; ok $? 1 "broken update: added file removed"
ok "$(cat "$FW_VERFILE")" 1.0 "broken update: version 1.0 again"
grep -q "^setup 1.0" "$W/actions"; ok $? 0 "broken update: the old setup ran"
ok "$(grep -c 'mwadmin restart' "$W/actions")" 2 "broken update: panel restarted once to try, once after undo"
grep -q "event add sys warn Software update undone" "$W/actions"; ok $? 0 "broken update: event"

# 3. installing stops part way: undone
setup_tree; touch "$W/panel_ok" "$W/apply_fail"
fw_install 2.0
ok "$(cut -f1 "$W/state")" failed "part-way: failed"
cut -f2 "$W/state" | grep -q "failed part way, so the router went back to version 1.0"; ok $? 0 "part-way: message"
ok "$(cat "$R/usr/lib/mwadmin/relay.sh")" old-relay "part-way: old file back"

# 4. the panel did not answer before either: not the update's fault, kept
setup_tree; rm -f "$W/panel_ok"
fw_install 2.0
ok "$(cut -f1 "$W/state")" ok "panel already down: update kept"
ok "$(cat "$R/usr/lib/mwadmin/relay.sh")" new-relay "panel already down: new files stay"

# 5. the panel answers only after the check restarts it: kept
setup_tree; touch "$W/panel_ok"
sed -i "s#^sh \"$R/usr/lib/mwadmin/setup.sh\"#rm -f \"$W/panel_ok\"; &#" "$FW_DIR/new/apply.sh"
printf '#!/bin/bash\necho "mwadmin $1" >> "$W/actions"; touch "$W/panel_ok"\n' > "$W/initd/mwadmin"; chmod +x "$W/initd/mwadmin"
fw_install 2.0
ok "$(cut -f1 "$W/state")" ok "restart fixes it: kept"
ok "$(grep -c 'mwadmin restart' "$W/actions")" 1 "restart fixes it: one restart"

for f in "$PKG/lib/common.sh" "$PKG/lib/relay.sh" "$PKG/lib/tunnel.sh" "$PKG/lib/fw.sh" "$PKG/init.d/mwadmin"; do
    sh -n "$f"; ok $? 0 "syntax $(basename "$f")"
done
echo "PASS $pass FAIL $fail"
