#!/bin/sh
# connect.sh - join this router to a Baytaar website with a one-time key.
#
#   sh connect.sh join <website> <key> [replace]
#   sh connect.sh status
#
# <website> is just the name, e.g. mikaelbhai.com (https:// and any path are
# ignored). The key is your account's API key: sign in on the website, press
# "Add a router", and the same key works on as many routers as you like; each
# one shows up as its own router in your account. (A one-time key made with
# cli.php new-key also works.)
#
# What happens: the router sends the key over HTTPS to the website's
# enroll.php. The website answers with this router's own token and the
# addresses of its upload and HTTPS channel. The router stores them, turns on
# the upload (events, activity) and the HTTPS channel the website uses to
# reach this router's panel, and restarts those two services. The SSH tunnel
# is NOT needed: the HTTPS channel carries every panel call (slower, but it
# works from any network). Nothing else on the router changes.
#
# A router that already has a token keeps it unless "replace" is given, so a
# stray call cannot silently move it to another website.
#
# Also reachable from the panel API: POST /connect {site, key, replace}, GET /connect.

. /usr/lib/mwadmin/common.sh

CN_TOKEN=/etc/mwadmin/portal_token

cn_cacert() {
    local b=/tmp/mwadmin-cabundle.pem
    [ -s "$b" ] || cat /etc/ssl/certs/ca-certificates.crt /usr/lib/mwadmin/le-intermediates.pem > "$b" 2>/dev/null
    printf '%s' "$b"
}

# A stable id for this router (not its MAC itself): the website uses it to recognise the router,
# so joining twice (a reset, a re-run) gives the same router back instead of a duplicate.
cn_device_id() {
    local mac
    mac=$(cat /sys/class/net/br-lan/address 2>/dev/null)
    [ -n "$mac" ] || mac=$(cat /sys/class/net/eth0/address 2>/dev/null)
    [ -n "$mac" ] || mac=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
    printf 'd%s' "$(printf 'baytaar-router:%s' "$mac" | md5sum | cut -c1-31)"
}

cn_status() {
    local url host last
    url=$(uget mwadmin.sync.url)
    host=$(printf '%s' "$url" | sed -e 's#^[a-zA-Z]*://##' -e 's#/.*$##')
    last=$(cat /tmp/mwadmin-push.last 2>/dev/null)
    json_ok "$(jbool connected "$([ -s "$CN_TOKEN" ] && echo 1 || echo 0)"),$(jstr site "$host"),$(jstr router_name "$(uget mwadmin.sync.router_name)"),$(jnum router_id "$(uget mwadmin.sync.router_id)"),$(jnum web_level "$(uget mwadmin.sync.web_level)"),$(jnum last_upload "$last"),$(jbool uploads_failing "$([ -s /tmp/mwadmin-push.fail ] && echo 1 || echo 0)")"
}

cn_join() {
    local site="$1" key="$2" replace="$3" host ca body resp url p token base rid rname err wlevel rc
    host=$(printf '%s' "$site" | sed -e 's#^[a-zA-Z]*://##' -e 's#/.*$##' | tr 'A-Z' 'a-z')
    valid_host "$host" || { json_error "That does not look like a website name."; return 1; }
    printf '%s' "$key" | grep -qE '^[A-Za-z0-9_-]{16,80}$' || { json_error "That key does not look right."; return 1; }
    if [ -s "$CN_TOKEN" ] && [ "$replace" != "replace" ] && [ "$replace" != "1" ]; then
        json_error "This router is already connected to a website. Add 'replace' to move it."; return 1
    fi
    ca=$(cn_cacert)
    body=$(printf '{"key":"%s","device_id":"%s","hostname":"%s","board":"%s","version":"%s"}' "$key" "$(cn_device_id)" \
        "$(json_escape "$(uget system.@system[0].hostname)")" \
        "$(json_escape "$(cat /tmp/sysinfo/board_name 2>/dev/null)")" \
        "$(json_escape "$(cat /etc/mwadmin/fw_version 2>/dev/null)")")
    resp=""; rc=0
    # the website's folder may be /router/ today or the root later: try both
    for p in router ""; do
        url="https://$host/${p:+$p/}enroll.php"
        resp=$(curl -s -m 25 --connect-timeout 8 --cacert "$ca" -H 'Content-Type: application/json' -d "$body" "$url" 2>/dev/null); rc=$?
        printf '%s' "$resp" | grep -q '"ok":true' && break
        err=$(printf '%s' "$resp" | jsonfilter -e '@.error' 2>/dev/null)
        [ -n "$err" ] && break              # the website answered and said no: do not try the other path
        resp=""
    done
    if ! printf '%s' "$resp" | grep -q '"ok":true'; then
        if [ -n "$err" ]; then json_error "$err"
        else
            # say which part failed, so a failed install can be told apart from a wrong key
            case "$rc" in
                6)  json_error "Could not look up $host (DNS; curl 6). Does this router have internet?" ;;
                7|28) json_error "Could not connect to https://$host/ (curl $rc). Does this router have internet?" ;;
                35|51|58|60|77) json_error "Could not check https://$host/'s certificate (curl $rc). The router's clock says $(date '+%Y-%m-%d %H:%M'); https needs the right time." ;;
                *)  json_error "Could not reach https://$host/ (no answer from enroll.php, curl $rc). Check the name and that this router has internet." ;;
            esac
        fi
        return 1
    fi
    token=$(printf '%s' "$resp" | jsonfilter -e '@.token' 2>/dev/null)
    base=$(printf '%s' "$resp" | jsonfilter -e '@.base' 2>/dev/null)
    rid=$(printf '%s' "$resp" | jsonfilter -e '@.router_id' 2>/dev/null)
    rname=$(printf '%s' "$resp" | jsonfilter -e '@.name' 2>/dev/null)
    wlevel=$(printf '%s' "$resp" | jsonfilter -e '@.web_level' 2>/dev/null)
    printf '%s' "$token" | grep -qE '^[a-f0-9]{48,128}$' || { json_error "The website's answer was not understood."; return 1; }
    case "$base" in https://"$host"/*) ;; *) json_error "The website named an address outside itself; refusing."; return 1 ;; esac
    base="${base%/}"

    ( umask 077; printf '%s' "$token" > "$CN_TOKEN.new" ) && mv "$CN_TOKEN.new" "$CN_TOKEN"
    [ "$(uget mwadmin.sync)"  = "sync" ]  || uci set mwadmin.sync='sync'
    [ "$(uget mwadmin.relay)" = "relay" ] || uci set mwadmin.relay='relay'
    uci set mwadmin.sync.enabled='1'
    uci set mwadmin.sync.url="$base/ingest.php"
    uci set mwadmin.sync.router_id="$rid"
    uci set mwadmin.sync.router_name="$rname"
    uci set mwadmin.sync.web_level="${wlevel:-0}"          # how new the website's side of the contract is (see caps.sh)
    uci set mwadmin.relay.enabled='1'
    uci set mwadmin.relay.url="$base"
    uci commit mwadmin
    log "connected to $host as router $rid ($rname)"
    /etc/init.d/mwrelay restart >/dev/null 2>&1
    /etc/init.d/mwevents restart >/dev/null 2>&1
    sleep 3
    sh /usr/lib/mwadmin/events.sh push >/dev/null 2>&1
    json_ok "$(jstr message "Connected to $host as '$rname'. The website can now reach this router's panel over HTTPS.")$(printf ',%s,%s' "$(jstr site "$host")" "$(jnum router_id "$rid")")"
}

# ---- Join by QR code -----------------------------------------------------------------------------------------------
# The panel shows a QR code; the owner scans it with a phone, the website opens (link.php's #link=CODE page) and they
# press Connect, signed in. Meanwhile the router asks link.php every 3 s; once approved it receives a new API key
# (valid 24 hours, handed out once) and joins with it like a typed key. The secret that fetches the key never leaves
# the router; the code in the QR alone cannot. State: /tmp/mwadmin/qrlink.state (waiting / joined / expired / failed).
CN_QR=/tmp/mwadmin/qrlink
cn_link_post() {     # $1 host, $2 json body -> the answer of whichever link.php answers (root first, then /router/)
    local p resp
    for p in "" router; do
        resp=$(curl -s -m 20 --connect-timeout 8 --cacert "$(cn_cacert)" -H 'Content-Type: application/json' -d "$2" "https://$1/${p:+$p/}link.php" 2>/dev/null)
        printf '%s' "$resp" | jsonfilter -e '@.ok' >/dev/null 2>&1 && { printf '%s' "$resp"; return 0; }
    done
    return 1
}

cn_qr_start() {
    local host="$1" resp code secret url exp
    [ -n "$host" ] || host=$(uget mwadmin.sync.url | sed -e 's#^[a-zA-Z]*://##' -e 's#/.*$##')
    [ -n "$host" ] || host="baytaar.com"
    host=$(printf '%s' "$host" | sed -e 's#^[a-zA-Z]*://##' -e 's#/.*$##' | tr 'A-Z' 'a-z')
    valid_host "$host" || { json_error "That does not look like a website name."; return 1; }
    resp=$(cn_link_post "$host" "$(printf '{"action":"start","label":"%s"}' "$(json_escape "$(uget system.@system[0].hostname)")")") || {
        json_error "Could not reach https://$host/ for a sign-in code. Does this router have internet?"; return 1; }
    [ "$(printf '%s' "$resp" | jsonfilter -e '@.ok')" = "true" ] || { json_error "$(printf '%s' "$resp" | jsonfilter -e '@.error')"; return 1; }
    code=$(printf '%s' "$resp" | jsonfilter -e '@.code'); secret=$(printf '%s' "$resp" | jsonfilter -e '@.secret')
    url=$(printf '%s' "$resp" | jsonfilter -e '@.url'); exp=$(printf '%s' "$resp" | jsonfilter -e '@.expires_in')
    printf '%s' "$secret" | grep -qE '^[a-f0-9]{48}$' || { json_error "The website's answer was not understood."; return 1; }
    case "$url" in https://"$host"/*) ;; *) json_error "The website named an address outside itself; refusing."; return 1 ;; esac
    mkdir -p /tmp/mwadmin
    ( umask 077; printf '%s %s %s\n' "$host" "$secret" "$(( $(date +%s) + ${exp:-600} ))" > "$CN_QR" )
    echo "waiting" > "$CN_QR.state"
    # the waiting happens in the background (the panel asks /connect/qr for the state)
    if command -v setsid >/dev/null; then ( setsid sh /usr/lib/mwadmin/connect.sh qrpoll </dev/null >/dev/null 2>&1 & ) >/dev/null 2>&1
    else ( sh /usr/lib/mwadmin/connect.sh qrpoll </dev/null >/dev/null 2>&1 & ) >/dev/null 2>&1; fi
    json_ok "$(jstr code "$code"),$(jstr url "$url"),$(jnum expires_in "${exp:-600}"),$(jstr site "$host")"
}

cn_qr_poll() {
    local host secret until resp state key msg
    read -r host secret until < "$CN_QR" 2>/dev/null || return 1
    while [ "$(date +%s)" -lt "$until" ] && [ -f "$CN_QR" ]; do
        # a newer QR code replaced this one: stop
        [ "$(cut -d' ' -f2 "$CN_QR" 2>/dev/null)" = "$secret" ] || return 0
        resp=$(cn_link_post "$host" "{\"action\":\"poll\",\"secret\":\"$secret\"}")
        state=$(printf '%s' "$resp" | jsonfilter -e '@.state' 2>/dev/null)
        case "$state" in
            approved)
                key=$(printf '%s' "$resp" | jsonfilter -e '@.key')
                msg=$(cn_join "$host" "$key" replace)
                rm -f "$CN_QR"
                if printf '%s' "$msg" | grep -q '"ok":true'; then echo "joined $(printf '%s' "$msg" | jsonfilter -e '@.message')" > "$CN_QR.state"
                else echo "failed $(printf '%s' "$msg" | jsonfilter -e '@.error')" > "$CN_QR.state"; fi
                return 0 ;;
            expired) break ;;
        esac
        sleep 3
    done
    rm -f "$CN_QR"; echo "expired" > "$CN_QR.state"
}

cn_qr_status() {
    local s; s=$(cat "$CN_QR.state" 2>/dev/null)
    json_ok "$(jstr state "${s%% *}"),$(jstr message "$([ "${s#* }" != "$s" ] && printf '%s' "${s#* }")")"
}

# ---- A join that could not finish during the install -----------------------------------------------------------------
# The installer leaves "<site> <key> <until>" in /etc/mwadmin/join_pending when the join failed (no internet time yet,
# the website briefly away...). The minute loop of events.sh calls this every 5 minutes until it works, the key
# expires (24 hours), or the router is already joined; the outcome goes into the event log.
CN_PENDING=/etc/mwadmin/join_pending
cn_pending() {
    local site key until msg
    [ -s "$CN_PENDING" ] || return 0
    read -r site key until < "$CN_PENDING"
    if [ -s "$CN_TOKEN" ] || [ "$(date +%s)" -gt "${until:-0}" ]; then rm -f "$CN_PENDING"; return 0; fi
    msg=$(cn_join "$site" "$key" 2>&1)
    if printf '%s' "$msg" | grep -q '"ok":true'; then
        rm -f "$CN_PENDING"
        sh /usr/lib/mwadmin/events.sh add sys info "Joined the website $site (it could not during the install)" >/dev/null 2>&1
    else
        case "$(printf '%s' "$msg" | jsonfilter -e '@.error' 2>/dev/null)" in
            *"key is wrong"*|*"does not look right"*|*"already has"*)        # the website said no: trying again will not help
                rm -f "$CN_PENDING"
                sh /usr/lib/mwadmin/events.sh add sys warn "Could not join $site: $(printf '%s' "$msg" | jsonfilter -e '@.error')" >/dev/null 2>&1 ;;
        esac
    fi
}

# API entry points (api.sh sources this file)
api_connect_get()  { cn_status; }
api_connect_post() { cn_join "$(bodyval site)" "$(bodyval key)" "$(bodyval replace)"; }
api_connect_qr_post() { cn_qr_start "$(bodyval site)"; }
api_connect_qr_get()  { cn_qr_status; }

case "${0##*/}" in
    connect.sh)
        case "$1" in
            join)   shift; cn_join "$1" "$2" "$3" ;;
            status) cn_status ;;
            qrpoll) cn_qr_poll ;;
            pending) cn_pending ;;
            *)      echo "usage: connect.sh join <website> <key> [replace] | status" >&2; exit 1 ;;
        esac ;;
esac
