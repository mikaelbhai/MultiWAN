#!/bin/sh
# linehold.sh - a line that keeps dropping is held back until it has stayed up for a while.
#
# Why (Dec 8 2026, 67.1): the fast line (wan1) dropped about 250 times a day, often every 20 to 30 s: the ISP's
# gateway stopped answering while the cable link stayed up. mwan3 took it back after 3 good seconds, so traffic kept
# being handed to a line that dropped again moments later, and every drop cut all the connections on it. The slow
# line (wan2) had no drops at all. Owner: keep using the fast line, with the stability of the slow one.
#
# What it does: when a line comes back after 2 or more drops in the last 30 minutes, it is held: mwan3 keeps testing
# it, but no policy may use it (its mwan3 hotplug state says "offline"), so connections stay on the steady line.
# Once it has stayed up for the hold time it is released and gets new connections again. Each recent drop doubles
# the hold: 2 drops 1 minute, 3 drops 2, 4 drops 4, 5 drops 8, then 16, capped at 30 minutes. A line that settles
# down needs no hold again once its drops are older than 30 minutes.
#
# Never makes things worse: no line is held while no other line is up, and a held line is released at once when
# the other lines go down. Connections already on a line are never moved (mwan3 keeps a connection on its line).
#
#   linehold.sh event <connected|disconnected|ifup> <wanN>   from /etc/mwan3.user, which runs under mwan3's own lock
#                                                             (answers 10 when the line is now held)
#   linehold.sh watch <wanN>      background: releases the line when its time is up (takes mwan3's lock itself)
#   linehold.sh left <wanN>       seconds of hold left (0 = not held), for the dashboard
#
# Settings (uci, optional): mwadmin.linehold.enabled (1), .first (60 s), .max (1800 s), .window (1800 s).

LH_DIR=${LH_DIR:-/tmp/mwadmin/linehold}
LH_TRACK=${LH_TRACK:-/var/run/mwan3track}      # mwan3track's status files: <wanN>/STATUS = online / offline / ...
LH_STATE=${LH_STATE:-/var/run/mwan3/iface_state} # what mwan3 policies obey: <wanN> = online / offline

lh_now() { date +%s; }
lh_get() { local v; v=$(uci -q get "mwadmin.linehold.$1"); case "$v" in ''|*[!0-9]*) echo "$2" ;; *) echo "$v" ;; esac; }
lh_log() { logger -t mwadmin "linehold: $*"; }
lh_event() { sh /usr/lib/mwadmin/events.sh add sys "$1" "$2" >/dev/null 2>&1; }

# mwan3 itself (overridden by the tests): rebuild the policies from the hotplug states
lh_policies() {
    ( . /lib/functions.sh; . /lib/functions/network.sh; . /lib/mwan3/mwan3.sh; mwan3_init; mwan3_set_policies_iptables ) >/dev/null 2>&1
}
# mwan3's lock, as its own hotplug script takes it (only the background release needs it: /etc/mwan3.user already
# runs inside it, and taking it there would wait forever)
# Never waits forever (Dec 9 2026, 67.1 trial): a watcher started from a shell that held this lock inherited it, then
# waited for it itself. The line stayed held, and its waiting flock, orphaned, kept mwan3's lock, so mwan3 could not
# switch lines any more. Now the lock is tried once a second, and after LH_LOCK_TRIES (60) the release goes ahead.
lh_lock() {
    local n=0
    exec 1000>"${LH_LOCKF:-/var/lock/procd_mwan3.lock}"
    until flock -n 1000; do
        n=$((n + 1))
        [ "$n" -ge "${LH_LOCK_TRIES:-60}" ] && { lh_log "mwan3 lock still busy after $n s, going ahead"; return 0; }
        sleep 1
    done
}
lh_unlock() { exec 1000>&-; }
# the watcher keeps none of the caller's open files (above all no lock it may hold)
lh_spawn() {
    setsid sh /usr/lib/mwadmin/linehold.sh watch "$1" </dev/null >/dev/null 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- 1000>&- &
}

lh_tracker() { cat "$LH_TRACK/$1/STATUS" 2>/dev/null; }
lh_state() { cat "$LH_STATE/$1" 2>/dev/null; }
lh_set_state() { mkdir -p "$LH_STATE"; echo "$2" > "$LH_STATE/$1"; }

# drops of <wanN> within the window (and the list trimmed to it)
lh_drops() {
    local f="$LH_DIR/$1.drops" since
    since=$(( $(lh_now) - $(lh_get window 1800) ))
    [ -f "$f" ] || { echo 0; return; }
    awk -v s="$since" '$1 >= s' "$f" > "$f.new" && mv "$f.new" "$f"
    wc -l < "$f" | tr -d ' '
}

# another line that policies may use right now?
lh_other_up() {
    local w
    for w in wan1 wan2 wan3; do
        [ "$w" = "$1" ] && continue
        [ "$(lh_state "$w")" = online ] && return 0
    done
    return 1
}

lh_hold_for() {   # drops -> seconds
    local n="$1" s first max
    first=$(lh_get first 60); max=$(lh_get max 1800)
    s=$first
    while [ "$n" -gt 2 ] && [ "$s" -lt "$max" ]; do s=$((s * 2)); n=$((n - 1)); done
    [ "$s" -gt "$max" ] && s=$max
    echo "$s"
}

lh_left() {
    local u; u=$(cat "$LH_DIR/$1.until" 2>/dev/null) || { echo 0; return; }
    u=$((u - $(lh_now))); [ "$u" -gt 0 ] && echo "$u" || echo 0
}

# give a held line back to the policies (caller holds mwan3's lock)
lh_release() {
    [ -f "$LH_DIR/$1.until" ] || return 0
    rm -f "$LH_DIR/$1.until"
    [ "$(lh_tracker "$1")" = online ] || return 0
    lh_set_state "$1" online
    lh_policies
    lh_log "$1 released: $2"
}

lh_on_connected() {
    local w="$1" n s m
    mkdir -p "$LH_DIR"
    [ "$(lh_get enabled 1)" = 1 ] || return 0
    n=$(lh_drops "$w")
    [ "$n" -ge 2 ] || { rm -f "$LH_DIR/$w.until"; return 0; }
    lh_other_up "$w" || { rm -f "$LH_DIR/$w.until"; lh_log "$w back, not held: no other line is up"; return 0; }
    s=$(lh_hold_for "$n")
    echo $(( $(lh_now) + s )) > "$LH_DIR/$w.until"
    lh_set_state "$w" offline
    lh_policies
    lh_log "$w back after $n drops in 30 min: held for $s s, until it stays up that long"
    m=$((s / 60)); [ "$m" -ge 1 ] || m=1
    lh_event info "$w came back, but it dropped $n times in the last 30 minutes. It is held for $m min and gets new connections again only if it stays up that long."
    lh_spawn "$w"
    return 10
}

lh_on_disconnected() {
    local w="$1" x
    mkdir -p "$LH_DIR"
    lh_now >> "$LH_DIR/$w.drops"
    rm -f "$LH_DIR/$w.until"
    # nothing left to carry the traffic: a held line is better than none
    lh_other_up "$w" && return 0
    for x in wan1 wan2 wan3; do
        [ "$x" = "$w" ] && continue
        [ -f "$LH_DIR/$x.until" ] && lh_release "$x" "$w went down and no other line was up"
    done
    return 0
}

# mwan3 set the line's state again from its tracker (an interface coming up, mwan3 restarting): keep the hold
lh_on_ifup() {
    local w="$1"
    [ "$(lh_left "$w")" -gt 0 ] || return 0
    if lh_other_up "$w"; then lh_set_state "$w" offline; lh_policies; return 10; fi
    rm -f "$LH_DIR/$w.until"
}

# One watcher per line (a lock on fd 9). A watcher that finds no hold lets go of the lock and then looks once more:
# a new hold written in that moment is then picked up by it or by the watcher started for it, never by neither.
lh_watch() {
    local w="$1" until="$LH_DIR/$1.until" st
    mkdir -p "$LH_DIR"
    while [ -f "$until" ]; do
        exec 9>"$LH_DIR/$w.watch"
        flock -n 9 || return 0
        while [ -f "$until" ]; do
            sleep "${LH_TICK:-5}"
            [ -f "$until" ] || break
            st=$(lh_tracker "$w")
            # mwan3 stopped: nothing to hold against any more
            [ -n "$st" ] || { rm -f "$until"; break; }
            if ! lh_other_up "$w"; then
                lh_lock; lh_release "$w" "no other line is up"; lh_unlock
                break
            fi
            # Released only while the tracker says online. "disconnecting" or "connecting" can still go either way,
            # and "offline" ends the hold through the disconnected event.
            if [ "$st" = online ] && [ "$(lh_left "$w")" -le 0 ]; then
                lh_lock; lh_release "$w" "stayed up for the whole hold"; lh_unlock
                lh_event info "$w stayed up for the whole hold, so it carries new connections again."
                break
            fi
        done
        exec 9>&-
    done
}

case "${0##*/}" in
    linehold.sh)
        case "$1" in
            event)
                case "$3" in wan1|wan2|wan3) ;; *) exit 0 ;; esac
                case "$2" in
                    connected)    lh_on_connected "$3" ;;
                    disconnected) lh_on_disconnected "$3" ;;
                    ifup)         lh_on_ifup "$3" ;;
                esac ;;
            watch) lh_watch "$2" ;;
            left)  lh_left "$2" ;;
        esac ;;
esac
