#!/bin/sh
# wifisimple.sh - the router's Wi-Fi as one network (sourced by api.sh): GET / POST /wifi/simple
#
# The main Wi-Fi is every access point on the home network (network "lan", mode "ap": not the guest network, not a
# mesh link). Both bands carry the same name and password. 5 GHz always stays on while the Wi-Fi is on (2.4 GHz on a
# router without 5 GHz); 2.4 GHz can be switched off. The main switch turns every main access point off and, when it
# is turned on again, brings back the bands as they were (it remembers whether 2.4 GHz was on: mwadmin.wifisimple.b24).
#
#   GET  /wifi/simple -> {on, ssid, key, keep: "5g"|"2g", bands: [{band, present, on, ids}]}
#   POST /wifi/simple {ssid?, key?, on?: 0|1, b24?: 0|1}

ws_main_aps() {      # "<iface id> <band>" per main access point
    local s dev band
    for s in $(uci -q show wireless | sed -n "s/^wireless\.\([a-zA-Z0-9_]*\)=wifi-iface$/\1/p"); do
        [ "$(uci -q get wireless.$s.mode)" = "ap" ] || continue
        [ "$(uci -q get wireless.$s.network)" = "lan" ] || continue
        dev=$(uci -q get wireless.$s.device)
        band=$(uci -q get wireless.$dev.band)
        [ -n "$band" ] || case "$(uci -q get wireless.$dev.hwmode)" in 11a) band=5g ;; *) band=2g ;; esac
        echo "$s $band"
    done
}

ws_keep_band() { ws_main_aps | grep -q " 5g$" && echo 5g || echo 2g; }

ws_band_on() {       # 1 when any main access point of band $1 is on
    ws_main_aps | while read -r s b; do
        [ "$b" = "$1" ] && [ "$(uci -q get wireless.$s.disabled)" != "1" ] && { echo 1; return; }
    done
}

api_wifi_simple_get() {
    local first s b ssid key keep on any=0 bands="" ids
    keep=$(ws_keep_band)
    first=$(ws_main_aps | head -n1 | cut -d' ' -f1)
    ssid=$(uci -q get wireless.$first.ssid); key=$(uci -q get wireless.$first.key)
    for b in 5g 2g; do
        ids=$(ws_main_aps | awk -v b="$b" '$2 == b { printf "%s%s", (n++ ? " " : ""), $1 }')
        on=$([ "$(ws_band_on "$b")" = "1" ] && echo 1 || echo 0)
        [ "$on" = "1" ] && any=1
        bands="$bands${bands:+,}{$(jstr band "$b"),$(jbool present "$([ -n "$ids" ] && echo 1 || echo 0)"),$(jbool on "$on"),$(jstr ids "$ids")}"
    done
    json_ok "$(jbool on "$any"),$(jstr ssid "$ssid"),$(jstr key "$key"),$(jstr encryption "$(uci -q get wireless.$first.encryption)"),$(jstr keep "$keep"),$(jbool b24_saved "$(uci -q get mwadmin.wifisimple.b24 || echo 1)"),\"bands\":[$bands]"
}

api_wifi_simple_set() {
    local ssid key on b24 keep s b changed="" msg
    ssid=$(bodyval ssid); key=$(bodyval key); on=$(bodyval on); b24=$(bodyval b24)
    [ -n "$(ws_main_aps)" ] || { json_error "This router has no Wi-Fi of its own on the home network."; return; }
    keep=$(ws_keep_band)
    if [ -n "$ssid" ]; then
        [ ${#ssid} -gt 32 ] && { json_error "The Wi-Fi name may be at most 32 characters."; return; }
    fi
    if [ -n "$key" ]; then
        [ ${#key} -lt 8 ] && { json_error "The Wi-Fi password needs at least 8 characters."; return; }
        [ ${#key} -gt 63 ] && { json_error "The Wi-Fi password may be at most 63 characters."; return; }
    fi
    [ "$(uci -q get mwadmin.wifisimple)" = "wifisimple" ] || uci set mwadmin.wifisimple=wifisimple

    # name and password: the same on every main access point (both bands)
    ws_main_aps | while read -r s b; do
        [ -n "$ssid" ] && uci set wireless.$s.ssid="$ssid"
        if [ -n "$key" ]; then
            uci set wireless.$s.key="$key"
            case "$(uci -q get wireless.$s.encryption)" in ''|none|owe) uci set wireless.$s.encryption=psk2 ;; esac
        fi
    done
    [ -n "$ssid$key" ] && changed="name or password"

    if [ "$on" = "0" ]; then
        # off: remember whether 2.4 GHz was on, then every main access point off
        if [ "$(ws_band_on 5g)$(ws_band_on 2g)" != "" ]; then
            uci set mwadmin.wifisimple.b24="$([ "$(ws_band_on 2g)" = "1" ] && echo 1 || echo 0)"
        fi
        ws_main_aps | while read -r s b; do uci set wireless.$s.disabled=1; done
        changed="${changed:+$changed, }Wi-Fi off"
    elif [ "$on" = "1" ]; then
        # on: the band that always stays on, and 2.4 GHz as it was
        b24=${b24:-$(uci -q get mwadmin.wifisimple.b24 || echo 1)}
        ws_main_aps | while read -r s b; do
            if [ "$b" = "$keep" ] || { [ "$b" = "2g" ] && [ "$b24" = "1" ]; }; then uci set wireless.$s.disabled=0
            else uci set wireless.$s.disabled=1; fi
        done
        changed="${changed:+$changed, }Wi-Fi on"
    elif [ -n "$b24" ]; then
        [ "$keep" = "2g" ] && { json_error "2.4 GHz is this router's only band, so it stays on."; return; }
        uci set mwadmin.wifisimple.b24="$([ "$b24" = "1" ] && echo 1 || echo 0)"
        if [ "$(ws_band_on 5g)" = "1" ]; then           # only while the Wi-Fi is on; off, it is just remembered
            ws_main_aps | while read -r s b; do [ "$b" = "2g" ] && uci set wireless.$s.disabled="$([ "$b24" = "1" ] && echo 0 || echo 1)"; done
        fi
        changed="${changed:+$changed, }2.4 GHz $([ "$b24" = "1" ] && echo on || echo off)"
    fi
    [ -n "$changed" ] || { json_error "Nothing to change."; return; }
    uci commit wireless; uci commit mwadmin
    log "Wi-Fi changed from the website or panel: $changed"
    ( sleep 1; wifi reload ) >/dev/null 2>&1 &
    json_ok "$(jstr message "Saved ($changed). The Wi-Fi restarts for a few seconds; phones reconnect by themselves.")"
}
