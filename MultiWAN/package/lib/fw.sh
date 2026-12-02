#!/bin/sh
# fw.sh — "Upgrade" button: bring this router's Baytaar software up to the
# newest build published on the management website.
#
# The website serves <base>/baytaar-fw.tar.gz: every script and page of the
# router software, plus apply.sh which puts them in place. Which build to
# install, and its SHA-256, arrive with the Upgrade request itself, which
# comes through the router's authenticated link to the website. The download
# is then checked against that checksum, so a tampered or damaged file is
# refused no matter how it was fetched. It is unpacked to RAM and apply.sh is
# run. Settings, the guest list and the block list are not touched. This
# upgrades the Baytaar software, not the OpenWrt system underneath it.
#
# Sourced by api.sh (/fw endpoints); "fw.sh run" does the actual upgrade.

. /usr/lib/mwadmin/common.sh

FW_DIR="$MW_RUN/fw"
FW_STATE="$FW_DIR/state"            # running|ok|failed <TAB> epoch <TAB> message
FW_VERFILE=/etc/mwadmin/fw_version

# Where updates come from. Moving to the new website (Dec 2 2026): every router looks at FW_NEW once an hour and
# keeps using FW_OLD while nothing proper is there. The first time FW_NEW has a version that is not older than this
# router's own or than FW_OLD's, and its package can be downloaded, the router writes FW_NEW to mwadmin.fw.url and
# never looks at FW_OLD again (fw_probe stops at once when mwadmin.fw.url is set). A set mwadmin.fw.url always wins.
FW_OLD="https://mikaelbhai.com/router/fw"
FW_NEW="https://baytaar.com/router/fw"
fw_base()    { uget_d mwadmin.fw.url "$FW_OLD"; }
fw_current() { cat "$FW_VERFILE" 2>/dev/null || echo "unknown"; }

fw_cabundle() {
    local b=/tmp/mwadmin-cabundle.pem
    [ -s "$b" ] || cat /etc/ssl/certs/ca-certificates.crt /usr/lib/mwadmin/le-intermediates.pem > "$b" 2>/dev/null
    echo "$b"
}
fw_older() {     # <a> <b>: true when version a is older than version b
    [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n -k4,4n | tail -n1)" = "$2" ]
}
fw_verof() {     # <base>: the version its version.json names, empty when there is none
    local v
    v=$(curl -fsS -m 15 --cacert "$(fw_cabundle)" "$1/version.json?t=$(date +%s)" 2>/dev/null | jsonfilter -e '@.version' 2>/dev/null)
    case "$v" in ''|*[!0-9.]*) return ;; esac
    echo "$v"
}
fw_probe() {     # [now]: once an hour unless "now"
    [ -n "$(uget mwadmin.fw.url)" ] && return 0
    local stamp="$MW_RUN/fw_probe_at" t; t=$(date +%s)
    if [ "$1" != "now" ] && [ -f "$stamp" ] && [ $((t - $(cat "$stamp" 2>/dev/null || echo 0))) -lt 3600 ]; then return 0; fi
    mkdir -p "$MW_RUN"; echo "$t" > "$stamp"
    local new old cur
    new=$(fw_verof "$FW_NEW"); [ -n "$new" ] || return 0
    cur=$(fw_current)
    [ "$cur" != "unknown" ] && fw_older "$new" "$cur" && return 0
    old=$(fw_verof "$FW_OLD")
    [ -n "$old" ] && fw_older "$new" "$old" && return 0
    curl -kfsS -m 60 -r 0-1023 -o /dev/null "$FW_NEW/baytaar-fw.tar.gz?v=$new" 2>/dev/null || return 0
    [ "$(uget mwadmin.fw)" = "fw" ] || uci set mwadmin.fw='fw'
    uci set mwadmin.fw.url="$FW_NEW"
    uci commit mwadmin
    log "software updates now come from $FW_NEW (version $new is there)"
}

fw_state() { mkdir -p "$FW_DIR"; printf '%s\t%s\t%s\n' "$1" "$(date +%s)" "$2" > "$FW_STATE"; }

# --- undo an update that cuts the router off (Dec 2 2026: an update left Router-2's panel where the website could not
# reach it, and only a power cut fixed it). Before installing, every file the new version replaces is copied to RAM;
# afterwards the panel must answer where the website asks it (common.sh mw_panel_answers). If it does not, even after
# one restart of the panel, the copied files go back and the router runs its previous version again.
# FW_ROOT and MW_INITD exist for the tests only.
FW_ROOT="${FW_ROOT:-}"
MW_INITD="${MW_INITD:-/etc/init.d}"
fw_backup() {    # <unpacked package>: copy what it would replace; names of files it would add go to old.added
    local src dst mode
    rm -rf "$FW_DIR/old"; mkdir -p "$FW_DIR/old" || return 1
    : > "$FW_DIR/old.added"
    while IFS='|' read -r src dst mode; do
        [ -n "$dst" ] || continue
        if [ -f "$FW_ROOT$dst" ]; then
            mkdir -p "$FW_DIR/old$(dirname "$dst")" && cp -p "$FW_ROOT$dst" "$FW_DIR/old$dst" || return 1
        else
            echo "$dst" >> "$FW_DIR/old.added"
        fi
    done < "$1/files.txt"
}
fw_restore() {   # put the copied files back (each swapped in whole), remove the ones the new version added
    local f
    ( cd "$FW_DIR/old" && find . -type f ) | while read -r f; do
        f="${f#.}"
        mkdir -p "$FW_ROOT$(dirname "$f")"
        cp -p "$FW_DIR/old$f" "$FW_ROOT$f.new" && mv "$FW_ROOT$f.new" "$FW_ROOT$f"
    done
    while read -r f; do [ -n "$f" ] && rm -f "$FW_ROOT$f"; done < "$FW_DIR/old.added"
}
fw_verify() {    # the panel answers within about a minute (setup.sh may restart it a few seconds after it ends), or
                 # after one restart of it
    local w=0
    sleep 8
    while [ $w -lt 60 ]; do mw_panel_answers 5 && return 0; sleep 5; w=$((w + 5)); done
    log "after the update the panel did not answer at $(mw_panel_addr); restarting it once"
    "$MW_INITD/mwadmin" restart >/dev/null 2>&1
    w=0
    while [ $w -lt 30 ]; do mw_panel_answers 5 && return 0; sleep 5; w=$((w + 5)); done
    return 1
}
fw_undo() {      # <previous version> <why>
    log "software update undone ($2); going back to $1"
    fw_restore
    sh "$FW_ROOT/usr/lib/mwadmin/setup.sh" "$1" >/dev/null 2>&1
    "$MW_INITD/mwadmin" restart >/dev/null 2>&1
    sh "$FW_ROOT/usr/lib/mwadmin/events.sh" add sys warn "Software update undone: $2. The router went back to version $1." >/dev/null 2>&1
}
fw_install() {   # <version>: install the unpacked package, check, undo when needed; sets the state
    local want="$1" prev before=0
    prev=$(fw_current)
    # only an update that BREAKS the panel is undone: when the panel did not answer before either, it is not the
    # update's fault and nothing is undone
    mw_panel_answers 5 && before=1
    if ! fw_backup "$FW_DIR/new"; then
        rm -rf "$FW_DIR/old" "$FW_DIR/old.added"
        fw_state failed "There was no room to keep a copy of the current version, so nothing was changed."
        return 1
    fi
    if ( cd "$FW_DIR/new" && sh ./apply.sh "$want" ) >"$FW_DIR/apply.log" 2>&1; then
        fw_state running "Installed version $want. Checking that the router can still be reached."
        if [ "$before" = 0 ] || fw_verify; then
            fw_state ok "Now running version $want."
            log "software upgraded to $want"
        else
            fw_undo "$prev" "with version $want the router's panel stopped answering"
            fw_state failed "Version $want was installed, but then the router's panel stopped answering, so the router went back to version $prev by itself."
        fi
    else
        fw_undo "$prev" "installing version $want failed part way"
        fw_state failed "Installing version $want failed part way, so the router went back to version $prev. Press Upgrade again."
        log "software upgrade to $want FAILED"
    fi
    rm -rf "$FW_DIR/old" "$FW_DIR/old.added"
}

fw_run() {       # <version> <sha256>
    local want="$1" sum="$2" got
    mkdir -p "$FW_DIR"
    lock_acquire fw || exit 0
    fw_state running "Downloading version $want."
    rm -rf "$FW_DIR/new" "$FW_DIR/fw.tar.gz"
    # -k: the file is trusted by its checksum, not by the web server's certificate.
    # ?v=: past any cache on the way (version.json is fetched fresh, so a cached older package never matches its
    # checksum: "did not match its checksum" on a new router, Dec 1 2026). A slow or cut download is tried a second time.
    local try=0
    while :; do
        try=$((try + 1))
        rm -f "$FW_DIR/fw.tar.gz"
        if curl -kfsS -m 300 -o "$FW_DIR/fw.tar.gz" "$(fw_base)/baytaar-fw.tar.gz?v=$want&t=$(date +%s)" 2>/dev/null; then
            got=$(sha256sum "$FW_DIR/fw.tar.gz" | cut -d' ' -f1)
            [ "$got" = "$sum" ] && break
        else
            got=""
        fi
        [ $try -ge 2 ] && break
        fw_state running "Downloading version $want again (the first download was incomplete)."
        sleep 5
    done
    if [ -z "$got" ]; then
        fw_state failed "The download failed. Nothing was changed."; lock_release fw; exit 1
    fi
    if [ "$got" != "$sum" ]; then
        rm -f "$FW_DIR/fw.tar.gz"
        fw_state failed "The download did not match its checksum. Nothing was changed."; lock_release fw; exit 1
    fi
    mkdir -p "$FW_DIR/new"
    if ! tar -xzf "$FW_DIR/fw.tar.gz" -C "$FW_DIR/new" 2>/dev/null || [ ! -f "$FW_DIR/new/apply.sh" ]; then
        fw_state failed "The package could not be unpacked. Nothing was changed."; lock_release fw; exit 1
    fi
    fw_state running "Installing version $want."
    fw_install "$want"
    rm -rf "$FW_DIR/new" "$FW_DIR/fw.tar.gz"
    lock_release fw
}

api_software_get() {
    local st ts msg
    if [ -s "$FW_STATE" ]; then
        IFS='	' read -r st ts msg < "$FW_STATE"
    fi
    # a run that died without finishing must not look "running" for ever
    if [ "$st" = "running" ] && [ ! -d "$MW_RUN/locks/fw.lock" ]; then st="failed"; msg="The upgrade stopped unexpectedly. Press Upgrade again."; fi
    json_ok "$(jstr current "$(fw_current)"),$(jstr state "${st:-idle}"),$(jnum state_ts "$ts"),$(jstr message "$msg"),$(jstr system "$(. /etc/openwrt_release 2>/dev/null; echo "OpenWrt $DISTRIB_RELEASE")")"
}

# The router's own panel asks "is there a newer build?" directly. Unlike an
# upgrade started from the website, nothing vouches for the checksum here, so
# this request verifies the website's certificate properly (no -k).
api_software_check() {
    local b j ver sum notes cur
    fw_probe now
    b=$(fw_cabundle)
    j=$(curl -fsS -m 15 --cacert "$b" "$(fw_base)/version.json?t=$(date +%s)" 2>/dev/null)
    [ -n "$j" ] || { json_error "Could not reach $(fw_base) to check for updates."; return; }
    ver=$(printf '%s' "$j" | jsonfilter -e '@.version' 2>/dev/null)
    sum=$(printf '%s' "$j" | jsonfilter -e '@.sha256' 2>/dev/null)
    notes=$(printf '%s' "$j" | jsonfilter -e '@.notes' 2>/dev/null)
    case "$ver" in ''|*[!0-9.]*) json_error "The update server sent no valid version."; return ;; esac
    cur=$(fw_current)
    # versions end in YYYYMMDDHHMM; only a NEWER build counts as an update
    local newer=0
    [ "$cur" = "unknown" ] && newer=1
    [ "$cur" != "unknown" ] && [ "$(printf '%s\n%s\n' "$cur" "$ver" | sort -t. -k1,1n -k2,2n -k3,3n -k4,4n | tail -n1)" = "$ver" ] && [ "$ver" != "$cur" ] && newer=1
    json_ok "$(jstr current "$cur"),$(jstr latest "$ver"),$(jstr sha256 "$sum"),$(jstr notes "$notes"),$(jbool update_available "$newer"),$(jstr source "$(fw_base)")"
}

api_software_upgrade() {
    local ver sum
    ver=$(bodyval version); sum=$(bodyval sha256)
    case "$ver" in ''|*[!0-9.]*) json_error "Missing version."; return ;; esac
    printf '%s' "$sum" | grep -qE '^[0-9a-f]{64}$' || { json_error "Missing checksum."; return; }
    [ -d "$MW_RUN/locks/fw.lock" ] && { json_ok "$(jstr message 'An upgrade is already running.')"; return; }
    mkdir -p "$FW_DIR"
    fw_state running "Starting."
    ( setsid sh /usr/lib/mwadmin/fw.sh run "$ver" "$sum" >/dev/null 2>&1 & ) &
    json_ok "$(jstr message 'Upgrade started. It takes about a minute. The router stays online.')"
}

case "${0##*/}" in
    fw.sh)
        case "$1" in
            run)   fw_run "$2" "$3" ;;
            probe) fw_probe "$2" ;;
        esac ;;
esac
