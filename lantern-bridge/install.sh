#!/bin/sh
# Install LANTern Bridge on an OpenWrt router. Run as root, from this folder.
#
#   sh install.sh                      find the USB drive and install
#   sh install.sh --usb /mnt/sda1      say which mounted drive to use
#   sh install.sh --dns-name           also make "lantern-bridge" resolve to this router
#   sh install.sh --uninstall [--purge]   remove it ( --purge also deletes the stored files )
#
# It changes: /usr/lib/lantern-bridge, /usr/bin/lbctl, /etc/init.d/lantern-bridge,
# /etc/lantern-bridge (about 25 KB of the router's flash in all), and the folder
# "lantern-bridge" on the USB drive. It does not touch the firewall, the network
# or Wi-Fi settings. Nothing is restarted except its own service.

set -e
HERE=$(cd "$(dirname "$0")" && pwd)
USB=; DNS=0; REMOVE=0; PURGE=0
while [ $# -gt 0 ]; do
	case $1 in
		--usb) USB=$2; shift;;
		--dns-name) DNS=1;;
		--uninstall) REMOVE=1;;
		--purge) PURGE=1;;
		*) echo "unknown option $1"; exit 2;;
	esac
	shift
done
say() { printf '%s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run as root"
[ -f /etc/openwrt_release ] || die "this is not OpenWrt"

lan_ip() { uci -q get network.lan.ipaddr | cut -d/ -f1; }

if [ $REMOVE = 1 ]; then
	/etc/init.d/lantern-bridge stop 2>/dev/null || true
	/etc/init.d/lantern-bridge disable 2>/dev/null || true
	[ $PURGE = 1 ] && [ -f /etc/lantern-bridge/conf ] && { . /etc/lantern-bridge/conf; [ -n "$ROOT" ] && rm -rf "$ROOT"; }
	rm -rf /usr/lib/lantern-bridge /usr/bin/lbctl /etc/init.d/lantern-bridge /etc/lantern-bridge /tmp/lantern-bridge
	uci -q del_list dhcp.@dnsmasq[0].address="/lantern-bridge/$(lan_ip)" && uci commit dhcp && /etc/init.d/dnsmasq reload || true
	say "removed.$([ $PURGE = 1 ] || echo ' The files on the USB drive were kept; --purge deletes them.')"
	exit 0
fi

# ---- 1. packages -----------------------------------------------------------
have() { command -v "$1" >/dev/null 2>&1; }
pkg_installed() { if have apk; then apk info -e "$1" >/dev/null 2>&1; else opkg status "$1" 2>/dev/null | grep -q '^Status:.*installed'; fi; }
pkg_install() {
	if have apk; then apk add "$@"; else opkg update >/dev/null && opkg install "$@"; fi
}
have uhttpd || { say "installing: uhttpd"; pkg_install uhttpd || die "could not install uhttpd (is the router online?)"; }
# The media server: darkhttpd (about 30 KB) where the release has it. OpenWrt 25.12 does not
# package it, so lighttpd (about 660 KB with its one library) is used there instead.
if ! have darkhttpd && ! have lighttpd; then
	say "installing: darkhttpd"
	if ! pkg_install darkhttpd 2>/dev/null; then
		say "darkhttpd is not packaged for this release; installing lighttpd instead"
		pkg_install lighttpd || die "could not install a media server (is the router online?)"
	fi
fi
# lighttpd's own service would take port 80 and /www: only our service may run it.
if [ -x /etc/init.d/lighttpd ]; then
	/etc/init.d/lighttpd stop 2>/dev/null || true
	/etc/init.d/lighttpd disable 2>/dev/null || true
fi

# ---- 2. the drive ----------------------------------------------------------
if [ -z "$USB" ]; then
	# The first mounted block device that is not the router's own flash.
	USB=$(awk '$1 ~ /^\/dev\/(sd|mmcblk)/ && $2 ~ /^\/mnt\// {print $2; exit}' /proc/mounts)
fi
if [ -z "$USB" ] || ! grep -q " $USB " /proc/mounts; then
	cat >&2 <<MSG
error: no USB drive is mounted.
Install the USB packages once, plug the drive in, and mount it:
  opkg install kmod-usb-storage kmod-usb3 block-mount kmod-fs-ext4 e2fsprogs   (apk add ... on 25.x)
  mkfs.ext4 -L bridge /dev/sda1        # ERASES the drive; ext4 stores files over 4 GB, FAT32 cannot
  block detect | uci import fstab && uci set fstab.@mount[0].enabled=1 && uci commit fstab && /etc/init.d/fstab restart
then run this again. See README.md, section 2.
MSG
	exit 1
fi
[ "$(df "$USB" | awk 'NR==2{print $1}')" != "$(df / | awk 'NR==2{print $1}')" ] || die "$USB is the router's own flash; use a USB drive"
FS=$(awk -v m="$USB" '$2==m{print $3}' /proc/mounts)
case $FS in
	vfat|fat|msdos) say "warning: $USB is FAT ($FS): a single file cannot be over 4 GB, so most films will not fit. ext4 is recommended.";;
esac
ROOT=$USB/lantern-bridge
say "drive: $USB ($FS), $(df -h "$USB" | awk 'NR==2{print $4}') free"

# ---- 3. files --------------------------------------------------------------
[ -d "$HERE/files" ] || die "run this from the lantern-bridge folder (files/ is missing)"
/etc/init.d/lantern-bridge stop 2>/dev/null || true
KEEP_CONF=
[ -f /etc/lantern-bridge/conf ] && { cp /etc/lantern-bridge/conf /tmp/lb-conf.keep; KEEP_CONF=1; }
KEEP_KEY=
[ -f /etc/lantern-bridge/admin.key ] && { cp /etc/lantern-bridge/admin.key /tmp/lb-key.keep; KEEP_KEY=1; }
cp -a "$HERE/files/." /
[ -n "$KEEP_CONF" ] && mv /tmp/lb-conf.keep /etc/lantern-bridge/conf
[ -n "$KEEP_KEY" ] && mv /tmp/lb-key.keep /etc/lantern-bridge/admin.key
chmod 755 /usr/bin/lbctl /etc/init.d/lantern-bridge /usr/lib/lantern-bridge/www/cgi-bin/lb /usr/lib/lantern-bridge/lb.sh

# The drive's location is the one setting the installer owns.
grep -v '^ROOT=' /etc/lantern-bridge/conf 2>/dev/null > /tmp/lb-conf.new || : > /tmp/lb-conf.new
printf "ROOT='%s'\n" "$ROOT" >> /tmp/lb-conf.new
mv /tmp/lb-conf.new /etc/lantern-bridge/conf

if [ ! -s /etc/lantern-bridge/admin.key ]; then
	head -c 32 /dev/urandom | sha256sum | cut -c1-24 > /etc/lantern-bridge/admin.key   # no od on 25.12
	chmod 600 /etc/lantern-bridge/admin.key
fi

mkdir -p "$ROOT/pub/f" "$ROOT/state/dev" "$ROOT/state/used"

# ---- 4. optional: a name clients below can find ----------------------------
if [ $DNS = 1 ]; then
	ip=$(lan_ip); [ -n "$ip" ] || die "cannot read this router's LAN address"
	uci -q del_list dhcp.@dnsmasq[0].address="/lantern-bridge/$ip" 2>/dev/null || true
	uci add_list dhcp.@dnsmasq[0].address="/lantern-bridge/$ip"
	uci commit dhcp
	/etc/init.d/dnsmasq reload
fi

# ---- 5. start --------------------------------------------------------------
/etc/init.d/lantern-bridge enable
/etc/init.d/lantern-bridge start
sleep 1
ip=$(lan_ip)
if wget -q -O - "http://127.0.0.1:7991/cgi-bin/lb?op=info" 2>/dev/null | grep -q '"name"'; then
	st="running"
else
	st="NOT answering - run: logread | grep lantern-bridge"
fi
cat <<MSG

LANTern Bridge: $st
  panel         http://${ip:-<router>}:7991/
  media         http://${ip:-<router>}:7990/f/
  owner key     $(cat /etc/lantern-bridge/admin.key)       (lbctl key shows it again)
  stored on     $ROOT
  new devices   wait for approval:  lbctl devices   then   lbctl approve <id> 50G
MSG
