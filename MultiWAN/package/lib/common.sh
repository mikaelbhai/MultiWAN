#!/bin/sh
# common.sh — shared helpers for the MultiWAN admin app.
# Sourced by the CGI handlers, the port detector, and the mode switcher.

MW_ROOT="/usr/lib/mwadmin"
MW_RUN="/tmp/mwadmin"            # tmpfs: live state, rewritten constantly
MW_STATE="/etc/mwadmin"          # flash: persisted results, written rarely
MW_PROFILES="$MW_STATE/profiles"

mkdir -p "$MW_RUN/ports" "$MW_RUN/locks" "$MW_STATE/portdata" "$MW_PROFILES" 2>/dev/null

# Devices really on the LAN right now, one MAC per line. The ARP table alone is not enough: it remembers a device
# that left ("STALE") for a long time, and those were counted as connected (found 2026-11-27: 8 "connected", 2 real).
# A device counts when its neighbour entry is live (REACHABLE / DELAY / PROBE), or when it sent traffic through a
# bridge port in the last 5 minutes (the bridge's own table), or when it is associated with this router's Wi-Fi.
mw_active_macs() {
    {
        ip -4 neigh show dev br-lan 2>/dev/null | awk '$0 ~ /REACHABLE|DELAY|PROBE|PERMANENT/ { for (i = 1; i <= NF; i++) if ($i == "lladdr") print tolower($(i + 1)) }'
        hexdump -v -e '16/1 "%02x " "\n"' /sys/class/net/br-lan/brforward 2>/dev/null | awk '$8 == "00" { print $1 ":" $2 ":" $3 ":" $4 ":" $5 ":" $6 }'
        for i in $(ls /sys/class/net 2>/dev/null | grep -E '^phy[0-9]+-ap'); do
            iwinfo "$i" assoclist 2>/dev/null | awk 'toupper($1) ~ /^([0-9A-F][0-9A-F]:){5}[0-9A-F][0-9A-F]$/ { print tolower($1) }'
        done
    } | sort -u
}

# Memory profile. A router with 128 MB of memory (under ~200 MB: /tmp is then only ~60 MB) runs the same software with
# smaller RAM caches and earlier clean-up; everything else, the website connection included, is the same (docs/14).
# MW_LIM_* are the limits every RAM cache uses.
MW_MEM_KB=$(awk '/^MemTotal:/ { print $2 }' /proc/meminfo 2>/dev/null)
if [ "${MW_MEM_KB:-0}" -gt 0 ] && [ "${MW_MEM_KB:-0}" -lt 200000 ]; then
    MW_LOWMEM=1
    MW_LIM_DNSLOG=2000000; MW_LIM_DNSLOG2=4000000; MW_LIM_SPOOL=1000000; MW_LIM_DET=1500; MW_LIM_MAP=2500; MW_LIM_GUARD=45
else
    MW_LOWMEM=0
    MW_LIM_DNSLOG=8000000; MW_LIM_DNSLOG2=16000000; MW_LIM_SPOOL=3000000; MW_LIM_DET=4000; MW_LIM_MAP=6000; MW_LIM_GUARD=60
fi

# ---------------------------------------------------------------------------
# JSON emission
# ---------------------------------------------------------------------------
# Escapes the characters JSON forbids in a string, plus control characters.
# Everything user- or network-derived (SSIDs, ISP names, hostnames, log lines)
# goes through this before reaching the browser.
#
# BusyBox sed takes ":a;N;$!ba;..." as one label name and reads [\x00-\x1f]
# as a range of ordinary characters, so the old one-sed version dropped
# capital letters and digits from any multi-line text. Single-line text with
# no control characters (nearly every call) keeps the one-fork fast path.
JE_NL='
'
JE_TAB=$(printf '\t')
json_escape() {
    case "$1" in
        *"$JE_NL"*|*[[:cntrl:]]*)
            printf '%s' "$1" | tr -d '\000-\010\013\014\016-\037\015' | \
                sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e "s/$JE_TAB/\\\\t/g" | \
                awk 'NR > 1 { printf "\\n" } { printf "%s", $0 }' ;;
        *)
            printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' ;;
    esac
}

jstr() { printf '"%s":"%s"' "$1" "$(json_escape "$2")"; }

# Numbers must not be quoted, but must also never emit invalid JSON if the
# source was empty or non-numeric.
jnum() {
    local v="$2"
    case "$v" in
        ''|*[!0-9.-]*) v="null" ;;
    esac
    [ -z "$v" ] && v="null"
    printf '"%s":%s' "$1" "$v"
}

jbool() {
    case "$2" in
        1|true|yes|on) printf '"%s":true' "$1" ;;
        *)             printf '"%s":false' "$1" ;;
    esac
}

json_error() {
    printf '{"ok":false,%s}\n' "$(jstr error "$1")"
}

json_ok() {
    if [ -n "$1" ]; then
        printf '{"ok":true,%s}\n' "$1"
    else
        printf '{"ok":true}\n'
    fi
}

# ---------------------------------------------------------------------------
# UCI helpers
# ---------------------------------------------------------------------------
uget() { uci -q get "$1" 2>/dev/null; }
uget_d() { local v; v=$(uci -q get "$1" 2>/dev/null); [ -n "$v" ] && printf '%s' "$v" || printf '%s' "$2"; }
# This router's own home-network address. In AP mode and Mode 3 the home network is a DHCP client, so there is no
# network.lan.ipaddr: use the address br-lan actually has (what the panel listens on, see init.d/mwadmin).
# The DHCP address comes from netifd first: br-lan can carry other addresses too (an old alias), and the first of
# those is not the one the other router's devices can reach.
mw_lan_addr() { local i; i=$(uci -q get network.lan.ipaddr 2>/dev/null); i="${i%%/*}"
    [ -n "$i" ] || i=$(ubus call network.interface.lan status 2>/dev/null | jsonfilter -e '@["ipv4-address"][0].address' 2>/dev/null)
    [ -n "$i" ] || i=$(ip -4 -o addr show dev br-lan 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)
    printf '%s' "$i"; }

# Where the panel really listens (init.d/mwadmin wrote it): the first IPv4 address uhttpd has for the panel port, else
# mw_lan_addr. The website relay, the SSH tunnel and the after-update check all use this, so they can never ask a
# different address than the panel's (Router-2, Dec 2 2026: panel on an old address, every website call failed).
mw_panel_addr() { local p a; p=$(uci -q get mwadmin.@main[0].port 2>/dev/null); [ -n "$p" ] || p=8080
    a=$(uci -q get uhttpd.mwadmin.listen_http 2>/dev/null | tr ' ' '\n' | sed -n "s/^\([0-9][0-9.]*\):$p\$/\1/p" | head -n1)
    [ "$a" = 0.0.0.0 ] && a=127.0.0.1
    [ -n "$a" ] || a=$(mw_lan_addr)
    printf '%s' "$a"; }

# Does the panel answer at that address? Any HTTP answer counts (even "not signed in"); no answer at all does not.
mw_panel_answers() { local a p c; a=$(mw_panel_addr); p=$(uci -q get mwadmin.@main[0].port 2>/dev/null); [ -n "$p" ] || p=8080
    [ -n "$a" ] || return 1
    c=$(curl -s -m "${1:-8}" -o /dev/null -w '%{http_code}' "http://$a:$p/cgi-bin/mwadmin/status" 2>/dev/null)
    [ -n "$c" ] && [ "$c" != 000 ]; }

# The panel does not answer: restart it, at most once every 10 minutes (a stamp in RAM). <why> goes to the log and
# the router's events. True when it answers again afterwards.
mw_panel_heal() { local st=/tmp/mwadmin/panel_heal_at now last; now=$(date +%s); last=$(cat "$st" 2>/dev/null || echo 0)
    [ $((now - last)) -ge 600 ] || return 1
    mkdir -p /tmp/mwadmin; echo "$now" > "$st"
    logger -t mwadmin "the panel did not answer at $(mw_panel_addr) ($1); restarting it"
    sh /usr/lib/mwadmin/events.sh add sys warn "The router's panel stopped answering ($1), so the router restarted it by itself" >/dev/null 2>&1
    /etc/init.d/mwadmin restart >/dev/null 2>&1
    local w=0; while [ $w -lt 20 ]; do mw_panel_answers 3 && return 0; sleep 2; w=$((w + 2)); done
    return 1; }

# ---------------------------------------------------------------------------
# Input validation
# ---------------------------------------------------------------------------
# The CGI passes user input into shell contexts. Everything that will be
# interpolated is validated against a strict allowlist first — reject rather
# than sanitise, so an unexpected input fails loudly instead of being silently
# mangled into something that still executes.

valid_port() {
    case "$1" in
        wan|lan1|lan2|lan3|lan4) return 0 ;;
        *) return 1 ;;
    esac
}

valid_iface() {
    case "$1" in
        wan1|wan2|wan3|lan|guest) return 0 ;;
        *) return 1 ;;
    esac
}

valid_ipv4() {
    local ip="$1" o1 o2 o3 o4
    case "$ip" in
        *[!0-9.]*|"") return 1 ;;
    esac
    IFS=. read -r o1 o2 o3 o4 extra <<EOF
$ip
EOF
    [ -n "$extra" ] && return 1
    for o in "$o1" "$o2" "$o3" "$o4"; do
        [ -z "$o" ] && return 1
        [ "$o" -gt 255 ] 2>/dev/null && return 1
    done
    return 0
}

# Hostname or IP, for ping/traceroute targets. Deliberately strict: letters,
# digits, dot, hyphen only. No spaces, no shell metacharacters, no semicolons.
valid_host() {
    case "$1" in
        ""|*[!a-zA-Z0-9.-]*) return 1 ;;
        -*) return 1 ;;
        *) [ ${#1} -le 253 ] ;;
    esac
}

valid_int() {
    case "$1" in
        ""|*[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

# ---------------------------------------------------------------------------
# Locking — prevents two speed tests racing on the same uplink
# ---------------------------------------------------------------------------
lock_acquire() {
    local name="$1" f="$MW_RUN/locks/$1.lock"
    if mkdir "$f" 2>/dev/null; then
        echo $$ > "$f/pid"
        return 0
    fi
    # Reap a lock whose owner died, otherwise a crashed test blocks the port
    # until reboot.
    local pid
    pid=$(cat "$f/pid" 2>/dev/null)
    if [ -n "$pid" ] && [ ! -d "/proc/$pid" ]; then
        rm -rf "$f"
        mkdir "$f" 2>/dev/null && { echo $$ > "$f/pid"; return 0; }
    fi
    return 1
}

lock_release() { rm -rf "$MW_RUN/locks/$1.lock"; }

log() { logger -t mwadmin "$*"; }

# `mwan3 status` takes over a second on this CPU and nearly every page asks
# for it (often twice per request). One reading is shared by all requests
# for 5 seconds.
# Router 2 mode runs without mwan3 (one line, nothing to fail over to), so there is no real status to read.
# This writes the same text `mwan3 status` would, for the one line: online when its port has a link and an
# address. Everything that parses the status (dashboard, website, line state) then works unchanged.
mwan3_router2_text() {
    local d; d=$(uci -q get network.wan1.device)
    if [ -n "$d" ] && [ "$(cat "/sys/class/net/$d/carrier" 2>/dev/null)" = "1" ] && [ -n "$(ip -4 -o addr show dev "$d" 2>/dev/null)" ]; then
        printf 'Interface status:\n interface wan1 is online and tracking is active (Router 2: one line, not tracked)\n\nCurrent ipv4 policies:\nprio_failover:\n wan1 (100%%)\n\n'
    else
        printf 'Interface status:\n interface wan1 is offline and tracking is down (Router 2: no link or no address)\n\n'
    fi
}

mwan3_status_cached() {
    local f="$MW_RUN/mwan3.status" now then
    now=$(cut -d. -f1 /proc/uptime)
    if [ -s "$f" ]; then
        then=$(head -n1 "$f")
        case "$then" in ''|*[!0-9]*) then=0 ;; esac
        if [ $((now - then)) -ge 0 ] && [ $((now - then)) -lt 5 ]; then sed 1d "$f"; return; fi
    fi
    { echo "$now"; if [ "$(cat /etc/mwadmin/mode 2>/dev/null)" = "router2" ]; then mwan3_router2_text; else mwan3 status 2>/dev/null; fi; } > "$f.$$" && mv "$f.$$" "$f"
    sed 1d "$f"
}
