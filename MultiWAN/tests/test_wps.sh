#!/bin/bash
PKG="${PKG:-$(cd "$(dirname "$0")/../package" && pwd)}"
# Test lib/wps.sh with stub uci / ubus / apk / wifi / logger (GNU tools on the PC, not BusyBox).
T=$(cd "$(dirname "$0")" && pwd)
LIB=$PKG/lib
W=$T/wps_work; [ -n "$T" ] && [ -d "$W" ] && find "$W" -mindepth 1 -delete; mkdir -p "$W/bin" "$W/sbin" "$W/job"
export W
# ---- stubs
cat > "$W/bin/uci" <<'EOF'
#!/bin/bash
[ "$1" = "-q" ] && shift
f=$W/uci.txt; touch "$f"
case "$1" in
  get) v=$(grep "^$2=" "$f" | tail -n1); [ -n "$v" ] || exit 1; v=${v#*=}; echo "${v//\'/}" ;;
  set) k=${2%%=*}; v=${2#*=}; grep -v "^$k=" "$f" > "$f.t"; mv "$f.t" "$f"; echo "$k=$v" >> "$f" ;;
  delete) grep -v "^$2=" "$f" > "$f.t"; mv "$f.t" "$f" ;;
  show) grep "^$2\." "$f" | sed "s/=\(.*\)/='\1'/; s/='\([a-z-]*\)'$/=\1/" ;;
  commit) echo "commit $2" >> "$W/actions" ;;
esac
EOF
cat > "$W/bin/ubus" <<'EOF'
#!/bin/bash
[ "$1" = "-S" ] && shift
case "$1" in
  list) [ -f "$W/hostapd_up" ] && printf 'hostapd\nhostapd.phy0-ap0\nhostapd.phy1-ap0\n' ;;
  call) echo "ubus $2 $3" >> "$W/actions"
        case "$3" in
          wps_status) [ -f "$W/full" ] || exit 3; cat "$W/wps_status_$2" 2>/dev/null || echo '{"pbc_status":"Disabled","last_wps_result":"None"}' ;;
          wps_start) [ -f "$W/full" ] && [ "$2" = hostapd.phy1-ap0 ] || exit 2 ;;
        esac ;;
esac
EOF
cat > "$W/bin/apk" <<'EOF'
#!/bin/bash
echo "apk $*" >> "$W/actions"
case "$1" in
  info) cat "$W/installed" ;;
  update) [ -f "$W/offline" ] && exit 1; exit 0 ;;
  fetch) [ -f "$W/offline" ] && exit 1; d=$3; shift 3; for p in "$@"; do touch "$d/$p-1.0.apk"; done ;;
  del) grep -v "^$2$" "$W/installed" > "$W/i.t"; mv "$W/i.t" "$W/installed"; rm -f "$W/sbin/wpad" ;;
  add) p=$2; [ "$p" = "--allow-untrusted" ] && p=$(basename "$3" | sed 's/-[0-9].*//')
       [ "$p" = wpad-mbedtls ] && [ -f "$W/addfails" ] && exit 1
       echo "$p" >> "$W/installed"
       if [ "$p" = wpad-mbedtls ]; then echo "x wps_start y" > "$W/sbin/wpad"; touch "$W/full"; else echo "basic" > "$W/sbin/wpad"; rm -f "$W/full"; fi ;;
esac
EOF
printf '#!/bin/bash\necho "wifi $*" >> "$W/actions"\ntouch "$W/hostapd_up"\n' > "$W/bin/wifi"
printf '#!/bin/bash\necho "$*" >> "$W/log.txt"\n' > "$W/bin/logger"
printf '#!/bin/bash\nexit 0\n' > "$W/bin/sleep"
chmod +x "$W/bin/"*
export PATH="$W/bin:$PATH"
# wps.sh with router paths made local; common.sh helpers stubbed
sed -e "s#^\. /usr/lib/mwadmin/common.sh#. $W/common.sh#" -e "s#/usr/sbin/wpad#$W/sbin/wpad#g" -e "s#/usr/sbin/hostapd#$W/sbin/hostapd#g" \
    -e "s#/etc/init.d/wpad#echo wpad#g" -e "s#/sys/firmware/devicetree/base#$W/dt#g" "$LIB/wps.sh" > "$W/wps.sh"
cat > "$W/common.sh" <<EOF
log() { logger -t mwadmin "\$*"; }
jstr() { printf '"%s":"%s"' "\$1" "\$2"; }
jbool() { [ "\$2" = 1 ] && printf '"%s":true' "\$1" || printf '"%s":false' "\$1"; }
json_ok() { printf '{"ok":true,%s}\n' "\$1"; }
json_error() { printf '{"ok":false,"error":"%s"}\n' "\$1"; }
bodyval() { eval "echo \\\$BODY_\$1"; }
JOB_DIR=$W/job
job_running() { [ -f "$W/job/running" ]; }
MW_RUN=$W/run
lock_acquire() { mkdir "\$MW_RUN/locks/\$1.lock" 2>/dev/null; }
lock_release() { rm -rf "\$MW_RUN/locks/\$1.lock"; }
job_start() { echo "job \$1 :: \$2" >> "$W/actions"; printf '%s' "\$1" > "$W/job/title"; return 0; }
EOF
fail=0
check() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; echo "   got: $OUT"; fail=1; fi; }
run() { OUT=$( cd "$W" && ( . "$W/wps.sh"; "$@" ) 2>&1 ); }
reset_uci() {
  cat > "$W/uci.txt" <<'EOF'
wireless.radio0=wifi-device
wireless.radio0.band=2g
wireless.radio0.disabled=1
wireless.radio1=wifi-device
wireless.radio1.band=5g
wireless.default_radio0=wifi-iface
wireless.default_radio0.device=radio0
wireless.default_radio0.mode=ap
wireless.default_radio0.network=lan
wireless.default_radio0.encryption=psk2
wireless.default_radio1=wifi-iface
wireless.default_radio1.device=radio1
wireless.default_radio1.mode=ap
wireless.default_radio1.network=lan
wireless.default_radio1.encryption=psk2
wireless.guest=wifi-iface
wireless.guest.device=radio1
wireless.guest.mode=ap
wireless.guest.network=guest
wireless.guest.encryption=psk2
EOF
}
reset_uci; echo wpad-basic-mbedtls > "$W/installed"; echo basic > "$W/sbin/wpad"; touch "$W/hostapd_up"; mkdir -p "$W/dt/keys/wps"

run api_wifi_wps_get
check "basic Wi-Fi software: not supported, off, button seen" '[[ $OUT == *"\"supported\":false"* && $OUT == *"\"on\":false"* && $OUT == *"\"button\":true"* && $OUT == *"\"problem\":\"\""* ]]'

BODY_on=1 run api_wifi_wps_set
check "turn on with basic software starts the install job" '[[ $OUT == *"\"job\":true"* ]] && grep -q "job Turning on WPS.*wps.sh install" "$W/actions"'

: > "$W/actions"; run wps_install
check "install: swaps wpad-basic-mbedtls for wpad-mbedtls" 'grep -qx wpad-mbedtls "$W/installed" && ! grep -qx wpad-basic-mbedtls "$W/installed"'
check "install: both packages downloaded before anything removed" '[ "$(grep -n "apk fetch" "$W/actions" | tail -n1 | cut -d: -f1)" -lt "$(grep -n "apk del" "$W/actions" | cut -d: -f1)" ]'
check "install: push button on both main access points, not guest" '[ "$(grep -c "wps_pushbutton=1" "$W/uci.txt")" = 2 ] && ! grep -q "guest.wps_pushbutton" "$W/uci.txt"'
check "install: Wi-Fi reloaded and logged" 'grep -q "wifi reload" "$W/actions" && grep -q "changed to wpad-mbedtls" "$W/log.txt"'
check "install: says done" '[[ $OUT == *"Done. WPS is on"* ]]'

run api_wifi_wps_get
check "after install: supported and on" '[[ $OUT == *"\"supported\":true"* && $OUT == *"\"on\":true"* ]]'

: > "$W/actions"; run api_wifi_wps_start
check "start with Wi-Fi on: accepted (wps_go runs it in the background)" '[[ $OUT == *"\"ok\":true"* && $OUT == *"Now press the WPS button"* ]]'

echo '{"pbc_status":"Active","last_wps_result":"None"}' > "$W/wps_status_hostapd.phy1-ap0"
run api_wifi_wps_get
check "status: waiting for a device" '[[ $OUT == *"\"active\":true"* ]]'
echo '{"pbc_status":"Timed-out","last_wps_result":"Success","peer_address":"aa:bb:cc:dd:ee:ff"}' > "$W/wps_status_hostapd.phy1-ap0"
run api_wifi_wps_get
check "status: the last device joined" '[[ $OUT == *"\"active\":false"* && $OUT == *"\"result\":\"success\""* && $OUT == *"aa:bb:cc:dd:ee:ff"* ]]'

BODY_on=0 run api_wifi_wps_set
check "turn off: push button removed" '[[ $OUT == *"WPS is off"* ]] && ! grep -q wps_pushbutton "$W/uci.txt"'
: > "$W/actions"; BODY_on=1 run api_wifi_wps_set
check "turn on again with full software: no job, straight on" '[[ $OUT == *"WPS is on"* ]] && ! grep -q "^job" "$W/actions" && grep -q "wps_pushbutton=1" "$W/uci.txt"'

# problems
reset_uci; echo "wireless.default_radio1.encryption=sae" >> "$W/uci.txt"
BODY_on=1 run api_wifi_wps_set
check "WPA3 only: refused with a reason" '[[ $OUT == *"WPA3 only"* && $OUT == *"\"ok\":false"* ]]'
reset_uci; echo "wireless.default_radio1.hidden=1" >> "$W/uci.txt"
run api_wifi_wps_start
check "hidden name: start refused" '[[ $OUT == *"hidden"* ]]'
# Wi-Fi off: WPS turns on 5 GHz for itself
wifi_off() { reset_uci; printf '%s\n' "wireless.default_radio0.wps_pushbutton=1" "wireless.default_radio1.wps_pushbutton=1" "wireless.radio1.disabled=1" "wireless.default_radio1.disabled=1" "wireless.default_radio0.disabled=1" >> "$W/uci.txt"; rm -f "$W/hostapd_up" "$W/run/wps_woke"; rm -rf "$W/run/locks"; : > "$W/actions"; }
wifi_off
run api_wifi_wps_get
check "Wi-Fi off: no problem, wifi_on false" '[[ $OUT == *"\"problem\":\"\""* && $OUT == *"\"wifi_on\":false"* ]]'
run api_wifi_wps_start
check "Wi-Fi off: start accepted, says it turns on 5 GHz" '[[ $OUT == *"\"ok\":true"* && $OUT == *"turning on 5 GHz"* ]]'
echo '{"pbc_status":"Timed-out","last_wps_result":"None"}' > "$W/wps_status_hostapd.phy1-ap0"
wifi_off; run wps_go
check "go, nobody joined: 5 GHz was turned on, WPS started" 'grep -q "turned on 5g for WPS" "$W/log.txt" && grep -q "ubus hostapd.phy1-ap0 wps_start" "$W/actions"'
check "go, nobody joined: radio and network off again, 2.4 GHz never touched" 'grep -qx "wireless.radio1.disabled=1" "$W/uci.txt" && grep -qx "wireless.default_radio1.disabled=1" "$W/uci.txt" && grep -qx "wireless.default_radio0.disabled=1" "$W/uci.txt" && grep -q "no device joined" "$W/log.txt" && [ ! -f "$W/run/locks/wps.lock/pid" ]'
echo '{"pbc_status":"Timed-out","last_wps_result":"Success"}' > "$W/wps_status_hostapd.phy1-ap0"
wifi_off; run wps_go
check "go, a device joined: 5 GHz stays on" 'grep -qx "wireless.radio1.disabled=0" "$W/uci.txt" && grep -qx "wireless.default_radio1.disabled=0" "$W/uci.txt" && grep -q "stays on" "$W/log.txt"'
check "go, a device joined: 2.4 GHz stays off" 'grep -qx "wireless.default_radio0.disabled=1" "$W/uci.txt"'
reset_uci; printf '%s\n' "wireless.default_radio0.wps_pushbutton=1" "wireless.default_radio1.wps_pushbutton=1" >> "$W/uci.txt"; touch "$W/hostapd_up"; : > "$W/actions"; : > "$W/log.txt"
run wps_go
check "go with Wi-Fi on: nothing turned on or off" '! grep -q "wifi reload" "$W/actions" && ! grep -q "turned on" "$W/log.txt" && grep -q "wps_start" "$W/actions"'
# the router button
wifi_off; ( cd "$W" && SEEN=0 bash "$W/wps.sh" button >/dev/null 2>&1 ); rc=$?
check "button with WPS on (Wi-Fi off): ours handles it" '[ $rc = 0 ]'
reset_uci; ( cd "$W" && bash "$W/wps.sh" button >/dev/null 2>&1 ); rc=$?
check "button with WPS off: left to the stock script" '[ $rc = 1 ]'
sh -n $PKG/etc/rc.wps-mwadmin && echo "PASS sh -n rc.wps-mwadmin" || { echo "FAIL sh -n rc.wps"; fail=1; }
rm -f "$W/wps_status_hostapd.phy1-ap0"; touch "$W/hostapd_up"

# install failures
reset_uci; echo wpad-basic-mbedtls > "$W/installed"; echo basic > "$W/sbin/wpad"; rm -f "$W/full"
touch "$W/offline"; : > "$W/actions"; run wps_install
check "offline: nothing removed" '! grep -q "apk del" "$W/actions" && grep -qx wpad-basic-mbedtls "$W/installed" && [[ $OUT == *"Nothing was changed"* ]]'
rm -f "$W/offline"; touch "$W/addfails"; : > "$W/actions"; run wps_install
check "add fails: old software put back, Wi-Fi up, no push button" 'grep -qx wpad-basic-mbedtls "$W/installed" && grep -q "wifi up" "$W/actions" && ! grep -q wps_pushbutton "$W/uci.txt" && [[ $OUT == *"runs as before"* ]]'
rm -f "$W/addfails"

# mesh router: wpad-mesh-mbedtls becomes the full one too
reset_uci; echo wpad-mesh-mbedtls > "$W/installed"; : > "$W/actions"; run wps_install
check "mesh software swapped for full (keeps mesh)" 'grep -q "apk del wpad-mesh-mbedtls" "$W/actions" && grep -qx wpad-mbedtls "$W/installed"'

for f in wps.sh api.sh sysadmin.sh; do sh -n "$LIB/$f" && echo "PASS sh -n $f" || { echo "FAIL sh -n $f"; fail=1; }; done
exit $fail
