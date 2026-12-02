#!/bin/sh
# relay.sh - the router side of the website's HTTPS fallback channel.
#
# The website normally reaches this router through the SSH tunnel (mwremote).
# On a line that blocks outgoing SSH, it queues the call instead and this
# loop picks it up over ordinary HTTPS (port 443), replays it against this
# router's own admin API and posts the answer back. Only paths under
# /cgi-bin/mwadmin/ are ever replayed.

. /usr/lib/mwadmin/common.sh
# curl_any: tries the normal route, then each other online line
. /usr/lib/mwadmin/netfall.sh

CAB=/tmp/mwadmin-cabundle.pem
BASE=$(uget_d mwadmin.relay.url "https://mikaelbhai.com/router")
TOK=$(cat /etc/mwadmin/portal_token 2>/dev/null)
PORT=$(uget_d mwadmin.@main[0].port 8080)

answer() {   # id method path body
    local id="$1" method="$2" path="$3" body="$4" d="/tmp/mwrelay.$1" lan code ctype disp enc rc
    case "$path" in /cgi-bin/mwadmin/*) ;; *) return ;; esac
    mkdir -p "$d"
    [ "$method" = "POST" ] && printf '%s' "$body" > "$d/in"
    call() {
        # where the panel really listens (common.sh mw_panel_addr). Not network.lan.ipaddr alone: empty in AP mode /
        # Mode 3. Not mw_lan_addr alone: after an update the panel can still be on an older address until it
        # restarts, and then every website call failed (Router-2, Dec 2 2026).
        lan=$(mw_panel_addr)
        rm -f "$d/h" "$d/out"
        if [ "$method" = "POST" ]; then
            curl -s -m 120 -D "$d/h" -o "$d/out" -X POST -H 'Content-Type: application/json' --data-binary @"$d/in" "http://$lan:$PORT$path"
        else
            curl -s -m 120 -D "$d/h" -o "$d/out" "http://$lan:$PORT$path"
        fi
    }
    call; rc=$?
    # Nothing listens there (curl 7: could not connect): the panel is down or on another address. Restart it once
    # (common.sh mw_panel_heal, at most every 10 minutes) and ask again, instead of failing every website call until
    # someone restarts the router. A slow answer (timeout) is not a reason to restart anything.
    if [ "$rc" = 7 ] && mw_panel_heal "the website could not reach it"; then
        call
    fi
    code=$(sed -n '1s/^HTTP[^ ]* \([0-9]*\).*/\1/p' "$d/h"); [ -z "$code" ] && code=502
    enc() { printf '%s' "$1" | tr -d '\r' | sed 's/%/%25/g; s/ /%20/g; s/"/%22/g; s/;/%3B/g; s/=/%3D/g; s/&/%26/g; s/+/%2B/g; s#/#%2F#g'; }
    ctype=$(enc "$(sed -n 's/^[Cc]ontent-[Tt]ype: *//p' "$d/h" | head -n1)")
    disp=$(enc "$(sed -n 's/^[Cc]ontent-[Dd]isposition: *//p' "$d/h" | head -n1)")
    touch "$d/out"
    curl_any -s -m 60 --connect-timeout 8 --cacert "$CAB" -X POST -H 'Content-Type: application/octet-stream' --data-binary @"$d/out" \
        "$BASE/relay.php?token=$TOK&id=$id&code=$code&ctype=$ctype&disp=$disp" >/dev/null 2>&1
    rm -rf "$d"
}

[ -n "$TOK" ] || { logger -t mwrelay "no portal token; HTTPS channel not started"; sleep 60; exit 1; }
[ -s "$CAB" ] || cat /etc/ssl/certs/ca-certificates.crt /usr/lib/mwadmin/le-intermediates.pem > "$CAB" 2>/dev/null

# run every call in a relay.php answer; prints how many there were
take_calls() {
    local r="$1" n=0 id m p bd
    while id=$(printf '%s' "$r" | jsonfilter -e "@.calls[$n].id" 2>/dev/null) && [ -n "$id" ]; do
        m=$(printf '%s' "$r" | jsonfilter -e "@.calls[$n].method")
        p=$(printf '%s' "$r" | jsonfilter -e "@.calls[$n].path")
        bd=$(printf '%s' "$r" | jsonfilter -e "@.calls[$n].body")
        # detached from this function's output: it is read through $(...), which would otherwise wait for every answer
        ( answer "$id" "$m" "$p" "$bd" ) </dev/null >/dev/null 2>&1 &
        n=$((n + 1))
    done
    echo "$n"
}

# How it waits for calls:
#  * wake file (website that names one in its answers): read a small static file every 2 s, and ask relay.php only
#    when that file changed (a call is queued) or once a minute (so the website knows this router is there). A static
#    file costs the web server nothing; the old way held a PHP worker per router all the time and slowed the website.
#  * long wait (older website): relay.php holds the request up to 20 s, then again.
WAKE=""; LAST=""; BEAT=0
while true; do
    [ "$(uget_d mwadmin.relay.enabled 1)" = "1" ] || { sleep 60; continue; }
    if [ -z "$WAKE" ]; then
        r=$(curl_any -s -m 35 --connect-timeout 8 --cacert "$CAB" "$BASE/relay.php?token=$TOK&wait=0" 2>/dev/null)
        case "$r" in *'"ok":true'*) ;; *) sleep 10; continue ;; esac
        take_calls "$r" >/dev/null
        BEAT=$(date +%s)
        w=$(printf '%s' "$r" | jsonfilter -e '@.wake' 2>/dev/null)
        if printf '%s' "$w" | grep -qE '^relay-wake/[a-f0-9]{32}\.txt$'; then
            WAKE="$w"; logger -t mwrelay "website channel: watching its wake file (no PHP worker held)"
        else
            # an older website: the long wait, as before
            r=$(curl_any -s -m 35 --connect-timeout 8 --cacert "$CAB" "$BASE/relay.php?token=$TOK" 2>/dev/null)
            case "$r" in *'"ok":true'*) take_calls "$r" >/dev/null ;; *) sleep 10 ;; esac
        fi
        continue
    fi
    now=$(date +%s)
    w=$(curl -s -m 8 --connect-timeout 5 --cacert "$CAB" "$BASE/$WAKE?t=$now" 2>/dev/null | head -c 64)
    case "$w" in [0-9]*) ;; *) w="" ;; esac                 # an error page is not a wake stamp
    if { [ -n "$w" ] && [ "$w" != "$LAST" ]; } || [ $((now - BEAT)) -ge 50 ]; then
        r=$(curl_any -s -m 35 --connect-timeout 8 --cacert "$CAB" "$BASE/relay.php?token=$TOK&wait=0" 2>/dev/null)
        case "$r" in
            *'"ok":true'*)
                BEAT=$now; [ -n "$w" ] && LAST="$w"
                printf '%s' "$r" | grep -q '"wake"' || { WAKE=""; continue; }      # the website went back to an old copy
                [ "$(take_calls "$r")" -gt 0 ] && continue                       # maybe more queued: ask again now
                ;;
            *) sleep 10; continue ;;
        esac
    fi
    sleep 2
done
