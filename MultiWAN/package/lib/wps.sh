#!/bin/sh
# wps.sh - WPS push button for the main Wi-Fi (sourced by api.sh; "wps.sh install" runs as a background job).
#
# A device joins the main Wi-Fi without typing the password: press the WPS button on the router (or "Connect a device"
# in the panel), then the WPS button on the device, within 2 minutes. The guest network never gets WPS.
#
# What it needs:
# - the full Wi-Fi software. Routers ship wpad-basic-*, which has no WPS at all. "Turn on" swaps it for the full
#   wpad of the same kind (mbedtls/openssl/wolfssl; it also does WPA3 and mesh). Both packages are downloaded first,
#   so a failed swap puts the old one back from RAM. The Wi-Fi drops for about half a minute during the swap.
# - wps_pushbutton=1 on every main access point (network lan, mode ap). OpenWrt then writes the WPS settings and
#   /etc/rc.button/wps (hostapd-common: /etc/rc.wps/40-wps_ap) starts WPS on a short press of the router's button.
# - WPA2 (or WPA2/WPA3 mixed) and a visible network name: WPS does not work with WPA3 only or a hidden name.
#
#   GET  /wifi/wps        -> {supported, on, active, result, problem, button, installing}
#   POST /wifi/wps {on}   -> on=1: install if needed (background job, /job), then turn on; on=0: turn off
#   POST /wifi/wps/start  -> listen for a device for 2 minutes

. /usr/lib/mwadmin/common.sh

WPS_PKG_DIR=/tmp/mwadmin-wpad

wps_aps() {          # the main access points: uci section ids
    local s
    for s in $(uci -q show wireless | sed -n "s/^wireless\.\([a-zA-Z0-9_]*\)=wifi-iface$/\1/p"); do
        [ "$(uci -q get wireless.$s.mode)" = "ap" ] || continue
        [ "$(uci -q get wireless.$s.network)" = "lan" ] || continue
        echo "$s"
    done
}

wps_bin() { for b in /usr/sbin/wpad /usr/sbin/hostapd; do [ -f "$b" ] && { echo "$b"; return; }; done; }
# the full build has the WPS commands; the basic one has none of them
wps_supported() { local b; b=$(wps_bin); [ -n "$b" ] && grep -q "wps_start" "$b" 2>/dev/null; }

wps_on() { local s; for s in $(wps_aps); do [ "$(uci -q get wireless.$s.wps_pushbutton)" = "1" ] && { echo 1; return; }; done; echo 0; }

wps_problem() {      # why WPS cannot work with the current Wi-Fi settings (empty: it can)
    local s on=0
    [ -n "$(wps_aps)" ] || { echo "This router has no Wi-Fi of its own on the home network."; return; }
    for s in $(wps_aps); do
        [ "$(uci -q get wireless.$s.disabled)" = "1" ] || [ "$(uci -q get wireless.$(uci -q get wireless.$s.device).disabled)" = "1" ] || on=1
        case "$(uci -q get wireless.$s.encryption)" in
            sae)      echo "WPS does not work with WPA3 only. Choose WPA2 or WPA2/WPA3 mixed for the Wi-Fi."; return ;;
            ''|none|owe) echo "The Wi-Fi has no password, so WPS is not needed."; return ;;
        esac
        [ "$(uci -q get wireless.$s.hidden)" = "1" ] && { echo "WPS does not work while the Wi-Fi name is hidden."; return; }
    done
    [ "$on" = "1" ] || echo "The Wi-Fi is off."
}

wps_objs() { ubus -S list 'hostapd.*' 2>/dev/null | grep -v '^hostapd$'; }

wps_set() {          # 1|0: the push button on every main access point, then the Wi-Fi reloads
    local s
    for s in $(wps_aps); do
        if [ "$1" = "1" ]; then uci set wireless.$s.wps_pushbutton='1'; else uci -q delete wireless.$s.wps_pushbutton; fi
    done
    uci commit wireless
    wifi reload >/dev/null 2>&1
}

# ---- the package swap (background job; its output is the job log) --------------------------------------------------
wps_install() {
    local cur want pm
    if wps_supported; then echo "The Wi-Fi software already has WPS."; wps_set 1; echo "WPS is on."; return 0; fi
    if command -v apk >/dev/null 2>&1; then pm=apk; else pm=opkg; fi
    if [ $pm = apk ]; then cur=$(apk info 2>/dev/null | grep -E '^wpad-(basic|mesh|mini)' | head -n1)
    else cur=$(opkg list-installed 2>/dev/null | sed -n 's/^\(wpad-[a-z-]*\) - .*/\1/p' | grep -E '^wpad-(basic|mesh|mini)' | head -n1); fi
    case "$cur" in *openssl*) want=wpad-openssl ;; *wolfssl*) want=wpad-wolfssl ;; *) want=wpad-mbedtls ;; esac
    echo "Installed: ${cur:-none}. Installing: $want."
    rm -rf "$WPS_PKG_DIR"; mkdir -p "$WPS_PKG_DIR"
    echo "Downloading the package lists..."
    if [ $pm = apk ]; then
        apk update >/dev/null 2>&1 || { echo "Could not download the package lists. Is the router online? Nothing was changed."; return 1; }
        apk fetch -o "$WPS_PKG_DIR" "$want" >/dev/null 2>&1 || { echo "Could not download $want. Nothing was changed."; return 1; }
        [ -z "$cur" ] || apk fetch -o "$WPS_PKG_DIR" "$cur" >/dev/null 2>&1 || { echo "Could not download a spare copy of $cur. Nothing was changed."; return 1; }
    else
        opkg update >/dev/null 2>&1 || { echo "Could not download the package lists. Is the router online? Nothing was changed."; return 1; }
        ( cd "$WPS_PKG_DIR" && opkg download "$want" >/dev/null 2>&1 ) || { echo "Could not download $want. Nothing was changed."; return 1; }
        [ -z "$cur" ] || ( cd "$WPS_PKG_DIR" && opkg download "$cur" >/dev/null 2>&1 ) || { echo "Could not download a spare copy of $cur. Nothing was changed."; return 1; }
    fi
    echo "Swapping the Wi-Fi software (the Wi-Fi drops for about half a minute)..."
    local ok=0
    if [ $pm = apk ]; then
        { [ -z "$cur" ] || apk del "$cur" >/dev/null 2>&1; } && apk add "$want" >/dev/null 2>&1 && ok=1
        if [ $ok = 0 ] && [ -n "$cur" ]; then
            echo "Installing $want failed. Putting $cur back."
            apk add "$cur" >/dev/null 2>&1 || apk add --allow-untrusted "$WPS_PKG_DIR"/"$cur"-[0-9]*.apk >/dev/null 2>&1
        fi
    else
        { [ -z "$cur" ] || opkg remove "$cur" >/dev/null 2>&1; } && opkg install "$want" >/dev/null 2>&1 && ok=1
        if [ $ok = 0 ] && [ -n "$cur" ]; then
            echo "Installing $want failed. Putting $cur back."
            opkg install "$cur" >/dev/null 2>&1 || opkg install "$WPS_PKG_DIR"/"$cur"_*.ipk >/dev/null 2>&1
        fi
    fi
    /etc/init.d/wpad enable >/dev/null 2>&1
    /etc/init.d/wpad restart >/dev/null 2>&1
    sleep 2
    [ $ok = 1 ] && wps_supported && wps_set 1 || wifi up >/dev/null 2>&1
    rm -rf "$WPS_PKG_DIR"
    if [ $ok = 1 ] && wps_supported; then
        log "WPS: Wi-Fi software changed to $want, WPS on"
        echo "Done. WPS is on: press the WPS button on the router, then on the device, within 2 minutes."
        return 0
    fi
    log "WPS: installing $want failed"
    echo "WPS could not be turned on. The Wi-Fi runs as before."
    return 1
}

# ---- API --------------------------------------------------------------------------------------------------------------
api_wifi_wps_get() {
    local o st active=0 result="" peer="" button=0 installing=0
    for o in $(wps_objs); do
        st=$(ubus -S call "$o" wps_status 2>/dev/null) || continue
        case "$st" in *'"pbc_status":"Active"'*) active=1 ;; esac
        case "$st" in *'"last_wps_result":"Success"'*) result=success ;; *'"last_wps_result":"Failed"'*) [ -n "$result" ] || result=failed ;; esac
        [ -n "$peer" ] || peer=$(printf '%s' "$st" | sed -n 's/.*"peer_address":"\([0-9a-fA-F:]*\)".*/\1/p')
    done
    [ -d /sys/firmware/devicetree/base/keys/wps ] || ls /sys/firmware/devicetree/base/*keys*/*wps* >/dev/null 2>&1 && button=1
    [ -f "$JOB_DIR/title" ] && grep -q "WPS" "$JOB_DIR/title" 2>/dev/null && job_running && installing=1
    json_ok "$(jbool supported "$(wps_supported && echo 1 || echo 0)"),$(jbool on "$(wps_on)"),$(jbool active "$active"),$(jstr result "$result"),$(jstr peer "$peer"),$(jstr problem "$(wps_problem)"),$(jbool button "$button"),$(jbool installing "$installing")"
}

api_wifi_wps_set() {
    local on p
    on=$(bodyval on)
    case "$on" in
        0)  wps_set 0; log "WPS turned off"; json_ok "$(jstr message 'WPS is off.')" ;;
        1)  p=$(wps_problem); [ -n "$p" ] && { json_error "$p"; return; }
            if wps_supported; then
                wps_set 1; log "WPS turned on"
                json_ok "$(jstr message 'WPS is on. Press the WPS button on the router, then on the device.')"
            else
                job_start "Turning on WPS (new Wi-Fi software)" "sh /usr/lib/mwadmin/wps.sh install" || return
                json_ok "$(jbool job 1),$(jstr message 'Installing the Wi-Fi software that has WPS. The Wi-Fi drops for about half a minute.')"
            fi ;;
        *)  json_error "on must be 0 or 1." ;;
    esac
}

api_wifi_wps_start() {
    local o n=0 p
    p=$(wps_problem); [ -n "$p" ] && { json_error "$p"; return; }
    wps_supported || { json_error "Turn on WPS first."; return; }
    [ "$(wps_on)" = "1" ] || { json_error "Turn on WPS first."; return; }
    for o in $(wps_objs); do ubus -S call "$o" wps_start >/dev/null 2>&1 && n=$((n + 1)); done
    [ $n -gt 0 ] || { json_error "The Wi-Fi did not accept WPS. Wait a moment after turning it on and try again."; return; }
    json_ok "$(jstr message 'Now press the WPS button on the device (or choose WPS in its Wi-Fi settings) within 2 minutes.')"
}

case "${0##*/}" in
    wps.sh)
        case "$1" in
            install) wps_install ;;
        esac ;;
esac
