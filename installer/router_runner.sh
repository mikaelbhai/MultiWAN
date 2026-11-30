#!/bin/sh
# Baytaar installer, on the router: every step in order, detached from the PC's connection (the network step changes the
# router's address, which drops the PC's connection; this keeps going). Written to the router by the Windows installer
# together with config/ (the stage scripts and mwan.env), install.env (website, key, router password, name) and fw.tar.gz.
#
# Progress: /tmp/baytaar-install/status (and, once the panel is installed, /www/mwadmin/install-status.txt so the PC can
# read it at the router's new address). The log is /tmp/baytaar-install/log.

D=/tmp/baytaar-install
S="$D/status"; L="$D/log"
cd "$D" || exit 1
. ./install.env

pub() { [ -d /www/mwadmin ] && { cat "$S"; [ -s "$D/result" ] && cat "$D/result"; } > /www/mwadmin/install-status.txt 2>/dev/null; }
st()  { echo "$1" > "$S"; echo "=== $(date '+%H:%M:%S') $1" >> "$L"; pub; }
note() { echo "$1" >> "$D/result"; pub; }
fail() { echo "failed: $1" > "$S"; echo "=== FAILED: $1" >> "$L"; pub; rm -f "$D/install.env"
         /etc/init.d/mwadmin restart >/dev/null 2>&1; exit 1; }     # so the PC can read the failure at the current address

. ./config/mwan.env

# RESUME=<stage> in install.env: start at that stage (a stopped install goes on where it stopped; the stages before it
# are already done). Empty: everything from the start.
due() { [ -z "$RESUME" ] && return 0; [ "$RESUME" = "$1" ] && { RESUME=""; return 0; }; return 1; }

# 1. internet on the main line, as it will be set (a fresh OpenWrt has DHCP on the WAN port)
if due internet; then
st "internet"
case "$WAN1_PROTO" in
    static)
        uci set network.wan.proto='static'; uci set network.wan.ipaddr="$WAN1_IPADDR"; uci set network.wan.netmask="$WAN1_NETMASK"
        uci set network.wan.gateway="$WAN1_GATEWAY"; uci -q delete network.wan.dns
        for d in $WAN1_DNS; do uci add_list network.wan.dns="$d"; done
        uci commit network; ifup wan ;;
    pppoe)
        uci set network.wan.proto='pppoe'; uci set network.wan.username="$WAN1_PPPOE_USER"; uci set network.wan.password="$WAN1_PPPOE_PASS"
        uci commit network; ifup wan ;;
esac
ok=0; i=0
while [ $i -lt 45 ]; do
    if ping -c1 -W2 1.1.1.1 >/dev/null 2>&1 && nslookup downloads.openwrt.org >/dev/null 2>&1; then ok=1; break; fi
    i=$((i + 1)); sleep 2
done
[ $ok -eq 1 ] || fail "no internet on the WAN port (is the modem's cable in the router's internet port?)"
fi

# 2. the packages MultiWAN needs
if due packages; then
st "packages"
sh ./config/00-packages.sh >> "$L" 2>&1 || fail "installing packages (see the log)"
fi

# 3. the Baytaar software (checked on the PC against the website's checksum)
if due software; then
st "software"
mkdir -p fw && tar xzf fw.tar.gz -C fw >> "$L" 2>&1 || fail "unpacking the Baytaar software"
( cd fw && sh ./apply.sh "$FW_VERSION" ) >> "$L" 2>&1 || fail "installing the Baytaar software"
if [ -n "$ROUTER_NAME" ]; then uci set system.@system[0].hostname="$ROUTER_NAME"; uci commit system; fi
fi

# 4. (joining the website account comes at the end, step 5c: by then the router has had time to get the internet time,
#    which https needs, and every setting is in place)

# 5. the router's own settings, stage by stage (the network stage changes the address: the PC's connection drops here)
# Ports come from this router itself (hwdetect.sh reads /etc/board.json), so any model OpenWrt supports gets its own
# port names: the internet port, then LAN ports for the second and third lines. Appended last, so it wins.
if due network; then
if [ -f /usr/lib/mwadmin/hwdetect.sh ]; then
    { echo; echo "# --- this router's own ports (hwdetect.sh) ---"; sh /usr/lib/mwadmin/hwdetect.sh env "${LINES:-2}"; } >> ./config/mwan.env
    echo "ports: $(grep -E '^PORT_|^PORTS_LAN' ./config/mwan.env | tail -4 | tr '\n' ' ')" >> "$L"
    . ./config/mwan.env
fi
st "network";  sh ./config/10-network.sh     >> "$L" 2>&1 || fail "network settings"
sleep 5; /etc/init.d/mwadmin restart >/dev/null 2>&1          # the panel (and the progress file) now answer at the new address
pub
fi
if due firewall; then st "firewall"; sh ./config/20-firewall.sh    >> "$L" 2>&1 || fail "firewall settings"; fi
if due dhcp;     then st "dhcp";     sh ./config/50-system-dhcp.sh >> "$L" 2>&1 || fail "address and name settings"; fi
if due wifi;     then st "wifi";     sh ./config/40-wireless.sh    >> "$L" 2>&1 || fail "Wi-Fi settings"; fi
if due lines;    then st "lines";    sh ./config/30-mwan3.sh       >> "$L" 2>&1 || fail "internet line settings"; fi

# 5b. Mode 2 (behind a main router), when chosen: the same switch as the panel's Operating mode. It keeps a profile of
# the main-router setup and undoes itself after 90 s unless confirmed, so it is confirmed only when the internet
# works in Mode 2; otherwise the router goes back to Mode 1 by itself (a working router either way).
if due mode && [ "${MODE:-router}" = "router2" ]; then
    st "mode"
    r=$(sh /usr/lib/mwadmin/modeswitch.sh to-router2 1 "${LAN_IP:-192.168.3.1}" 255.255.255.0 1 2>&1)
    echo "mode switch: $r" >> "$L"
    case "$r" in
        *'"ok":true'*|*'"ok": true'*)
            sleep 20                                   # the switch restarts the network after 2 s
            ok=0; i=0
            while [ $i -lt 25 ]; do
                ping -c1 -W2 1.1.1.1 >/dev/null 2>&1 && { ok=1; break; }
                i=$((i + 1)); sleep 2
            done
            if [ $ok -eq 1 ]; then
                sh /usr/lib/mwadmin/modeswitch.sh confirm >> "$L" 2>&1
                note "mode=router2"
            else
                note "mode=failed: no internet in Mode 2, so it went back to Mode 1"
                sleep 60                               # let the undo timer finish before going on
            fi ;;
        *) note "mode=failed: $(printf '%s' "$r" | sed -n 's/.*"error": *"\([^"]*\)".*/\1/p' | head -c 200)" ;;
    esac
    /etc/init.d/mwadmin restart >/dev/null 2>&1; pub
fi

# 5c. join the website account with the key. These routers have no battery clock and https needs the right time, so
# first wait (at most 90 s) for the internet time, then try up to 6 times. If it still fails, the router keeps the key
# and tries again by itself every 5 minutes for 24 hours (connect.sh pending); the reason goes to the result either way.
if due website && [ -n "$WEB_SITE" ] && [ -n "$WEB_KEY" ]; then
    st "website"
    i=0
    while [ ! -f /tmp/mwadmin/clock_ok ] && [ "$(date +%Y)" -lt 2026 ] && [ $i -lt 45 ]; do i=$((i + 1)); sleep 2; done
    joined=0; n=0; msg=""
    while [ $n -lt 6 ]; do
        msg=$(sh /usr/lib/mwadmin/connect.sh join "$WEB_SITE" "$WEB_KEY" 2>&1)
        echo "join ($((n + 1))): $msg" >> "$L"
        if printf '%s' "$msg" | grep -q '"ok":true'; then joined=1; break; fi
        case "$msg" in *"key is wrong"*|*"does not look right"*|*"already has"*) break ;; esac   # the website said no
        n=$((n + 1)); sleep 10
    done
    if [ $joined -eq 1 ]; then note "website=joined"
    else
        reason=$(printf '%s' "$msg" | jsonfilter -e '@.error' 2>/dev/null)
        note "website=failed: ${reason:-no answer from the website}"
        case "$msg" in
            *"key is wrong"*|*"does not look right"*|*"already has"*) ;;
            *) ( umask 077; printf '%s %s %s\n' "$WEB_SITE" "$WEB_KEY" "$(( $(date +%s) + 86400 ))" > /etc/mwadmin/join_pending )
               note "website=retrying" ;;
        esac
    fi
fi

# the router's name, again: 50-system-dhcp.sh sets its own default name ("multiwan") after the software stage did
if [ -n "$ROUTER_NAME" ]; then uci set system.@system[0].hostname="$ROUTER_NAME"; uci commit system; fi

# 6. the router password (last, so nothing above needed it)
st "password"
printf '%s\n%s\n' "$ROUTER_PASSWORD" "$ROUTER_PASSWORD" | passwd root >> "$L" 2>&1 || fail "setting the router password"
# a password the installer made up: the panel asks the owner for their own one at the first sign-in
if [ "$PW_CHOOSE" = "1" ]; then mkdir -p /etc/mwadmin; touch /etc/mwadmin/password_pending; fi

# 7. done: keep a copy of the log on flash, forget the secrets, restart cleanly on the new address
cp "$L" /root/baytaar-install.log 2>/dev/null
rm -f "$D/install.env"
st "done"
sleep 3
reboot
