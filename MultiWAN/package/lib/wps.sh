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
# - the Wi-Fi may be off: pressing WPS then turns on the 5 GHz Wi-Fi for it (wps_wake), and off again if no device
#   joined. The router's button goes through /etc/rc.wps/30-mwadmin ("wps.sh button"), ahead of the stock script.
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

wps_problem() {      # why WPS cannot work with the current Wi-Fi settings (empty: it can). Wi-Fi off is no problem:
    local s           # WPS turns the 5 GHz Wi-Fi on for itself (wps_wake)
    [ -n "$(wps_aps)" ] || { echo "This router has no Wi-Fi of its own on the home network."; return; }
    for s in $(wps_aps); do
        case "$(uci -q get wireless.$s.encryption)" in
            sae)      echo "WPS does not work with WPA3 only. Choose WPA2 or WPA2/WPA3 mixed for the Wi-Fi."; return ;;
            ''|none|owe) echo "The Wi-Fi has no password, so WPS is not needed."; return ;;
        esac
        [ "$(uci -q get wireless.$s.hidden)" = "1" ] && { echo "WPS does not work while the Wi-Fi name is hidden."; return; }
    done
}

wps_objs() { ubus -S list 'hostapd.*' 2>/dev/null | grep -v '^hostapd$'; }

# ---- Wi-Fi off: WPS turns on the 5 GHz Wi-Fi for itself ---------------------------------------------------------------
# Pressing WPS (the router's button or "Connect a device") while the main Wi-Fi is off turns on its 5 GHz access point
# (2.4 GHz on a router without 5 GHz): the radio and the network, whichever was off. If a device joins, it stays on.
# If none joins within the 2 minutes, what was turned on goes off again. What was changed: $WPS_WOKE (RAM).
WPS_WOKE="$MW_RUN/wps_woke"

wps_band() {         # <iface section> -> 5g|2g
    local dev b
    dev=$(uci -q get wireless.$1.device); b=$(uci -q get wireless.$dev.band)
    [ -n "$b" ] || case "$(uci -q get wireless.$dev.hwmode)" in 11a) b=5g ;; *) b=2g ;; esac
    echo "$b"
}
wps_live() {         # 1 when a main access point is on (it and its radio)
    local s
    for s in $(wps_aps); do
        [ "$(uci -q get wireless.$s.disabled)" = "1" ] && continue
        [ "$(uci -q get wireless.$(uci -q get wireless.$s.device).disabled)" = "1" ] && continue
        echo 1; return
    done
    echo 0
}
wps_wake() {         # true when it turned something on
    [ "$(wps_live)" = "1" ] && return 1
    local s dev want=2g
    for s in $(wps_aps); do [ "$(wps_band "$s")" = "5g" ] && want=5g; done
    mkdir -p "$MW_RUN"; : > "$WPS_WOKE"
    for s in $(wps_aps); do
        [ "$(wps_band "$s")" = "$want" ] || continue
        dev=$(uci -q get wireless.$s.device)
        [ "$(uci -q get wireless.$dev.disabled)" = "1" ] && { uci set wireless.$dev.disabled='0'; echo "$dev" >> "$WPS_WOKE"; }
        [ "$(uci -q get wireless.$s.disabled)" = "1" ] && { uci set wireless.$s.disabled='0'; echo "$s" >> "$WPS_WOKE"; }
    done
    [ -s "$WPS_WOKE" ] || return 1
    uci commit wireless
    wifi reload >/dev/null 2>&1
    log "WPS: the Wi-Fi was off; turned on $want for WPS"
    return 0
}
wps_unwake() {       # nobody joined: off again, what wps_wake turned on
    [ -s "$WPS_WOKE" ] || return 0
    local x
    for x in $(cat "$WPS_WOKE"); do uci set wireless.$x.disabled='1'; done
    uci commit wireless
    wifi reload >/dev/null 2>&1
    rm -f "$WPS_WOKE"
    log "WPS: no device joined; the Wi-Fi is off again"
}
wps_joined() {       # 1 when the last WPS try on any access point succeeded
    local o
    for o in $(wps_objs); do
        case "$(ubus -S call "$o" wps_status 2>/dev/null)" in *'"last_wps_result":"Success"'*) echo 1; return ;; esac
    done
    echo 0
}
wps_fire() {         # wps_start on every access point that has WPS; true when one took it
    local o n=0
    for o in $(wps_objs); do ubus -S call "$o" wps_start >/dev/null 2>&1 && n=$((n + 1)); done
    [ $n -gt 0 ]
}
wps_go() {           # background (button or panel): wake the Wi-Fi if needed, start WPS, put it back if nobody joined
    mkdir -p "$MW_RUN/locks"
    # a second press while one is running: the Wi-Fi is already on, just listen again
    lock_acquire wps || { wps_fire; return 0; }
    local woke=0 i=0
    wps_wake && woke=1
    until wps_fire; do                       # after a wake the access point needs some seconds to come up
        i=$((i + 2)); [ $i -gt 40 ] && break
        sleep 2
    done
    if [ $woke = 1 ]; then
        sleep 125                            # WPS listens for 2 minutes
        while [ "$(ubus -S list 'hostapd.*' 2>/dev/null | while read -r o; do ubus -S call "$o" wps_status 2>/dev/null; done | grep -c '"pbc_status":"Active"')" -gt 0 ]; do
            i=$((i + 5)); [ $i -gt 400 ] && break     # pressed again meanwhile: wait for that one too
            sleep 5
        done
        if [ "$(wps_joined)" = "1" ]; then rm -f "$WPS_WOKE"; log "WPS: a device joined; the Wi-Fi stays on"
        else wps_unwake; fi
    fi
    lock_release wps
}
wps_ready() { wps_supported && [ "$(wps_on)" = "1" ] && [ -z "$(wps_problem)" ]; }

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
    json_ok "$(jbool supported "$(wps_supported && echo 1 || echo 0)"),$(jbool on "$(wps_on)"),$(jbool active "$active"),$(jstr result "$result"),$(jstr peer "$peer"),$(jstr problem "$(wps_problem)"),$(jbool button "$button"),$(jbool installing "$installing"),$(jbool wifi_on "$(wps_live)")"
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
    local p live
    p=$(wps_problem); [ -n "$p" ] && { json_error "$p"; return; }
    wps_supported || { json_error "Turn on WPS first."; return; }
    [ "$(wps_on)" = "1" ] || { json_error "Turn on WPS first."; return; }
    live=$(wps_live)
    ( setsid sh /usr/lib/mwadmin/wps.sh go </dev/null >/dev/null 2>&1 & ) &
    if [ "$live" = "1" ]; then
        json_ok "$(jstr message 'Now press the WPS button on the device (or choose WPS in its Wi-Fi settings) within 2 minutes.')"
    else
        json_ok "$(jstr message 'The Wi-Fi was off: turning on 5 GHz for WPS (a few seconds). Then press WPS on the device within 2 minutes.')"
    fi
}

case "${0##*/}" in
    wps.sh)
        case "$1" in
            install) wps_install ;;
            go)      wps_go ;;
            # the router's WPS button (/etc/rc.wps/30-mwadmin): ours when WPS is on, so it also works with the Wi-Fi off
            button)  wps_ready || exit 1
                     ( setsid sh /usr/lib/mwadmin/wps.sh go </dev/null >/dev/null 2>&1 & ) &
                     exit 0 ;;
        esac ;;
esac
