#!/bin/sh
# lb.sh - everything the router does for LANTern Bridge. Sourced by the CGI
# (www/cgi-bin/lb) and by lbctl, so the two can never disagree about a rule.
#
# The router stores, counts and says yes or no. It never hashes, transcodes,
# thumbnails, indexes or relays anything: the clients do all of that and the
# result arrives as a plain file. BusyBox ash only: no arrays, no [[ ]], and
# nothing that needs a package beyond what OpenWrt ships.

LB_CONF=${LB_CONF:-/etc/lantern-bridge}
NAME="LANTern Bridge"
ROOT=/mnt/usb/lantern-bridge
DEFAULT_QUOTA=21474836480   # per device, bytes (20 GiB)
TOTAL_CAP=0                 # all devices together, bytes; 0 = the whole drive
RESERVE_MB=512              # never fill the drive past this much free
AUTO_APPROVE=0              # 1 = every new device may store at once
MAX_DEVICES=64
MAX_CHUNK=67108864          # one request body, bytes
[ -r "$LB_CONF/conf" ] && . "$LB_CONF/conf"
[ -n "$LB_ROOT" ] && ROOT=$LB_ROOT
RAM=${LB_RAM:-/tmp/lantern-bridge}
[ -r "$LB_CONF/ports" ] && . "$LB_CONF/ports"
MEDIA_PORT=${MEDIA_PORT:-7990}

now() { date +%s; }
is_num() { case $1 in ''|*[!0-9]*) return 1;; esac; return 0; }

# 10G 500M 2T 64K 123 -> bytes. Whole numbers only.
parse_size() {
	_s=$1
	case $_s in
		*[Tt]) _n=${_s%?}; _m=1099511627776;;
		*[Gg]) _n=${_s%?}; _m=1073741824;;
		*[Mm]) _n=${_s%?}; _m=1048576;;
		*[Kk]) _n=${_s%?}; _m=1024;;
		*) _n=$_s; _m=1;;
	esac
	is_num "$_n" || return 1
	echo $((_n * _m))
}

# Free text that ends up in a sourced file or in JSON: no control characters,
# quotes or backslashes, so neither parser can be talked into anything.
clean_text() {
	printf '%s' "$1" | tr -d '\000-\037\177"\\'"'" | cut -c1-"${2:-60}"
}

valid_id() {
	case $1 in ''|*[!A-Za-z0-9_-]*) return 1;; esac
	[ ${#1} -ge 8 ] && [ ${#1} -le 64 ]
}

# A path below a device's own folder. Nothing hidden, nothing that climbs, and
# nothing a browser would run if it were served from the media port.
valid_path() {
	_p=$1
	[ -n "$_p" ] && [ ${#_p} -le 240 ] || return 1
	case $_p in /*|*//*|*/|*'\'*|.*|*/.*) return 1;; esac
	[ "$(printf '%s' "$_p" | tr -d '\001-\037\177')" = "$_p" ] || return 1
	[ "$(printf '%s' "$_p" | tr -cd / | wc -c)" -le 6 ] || return 1
	_e=$(printf '%s' "${_p##*.}" | tr 'A-Z' 'a-z')
	case $_e in
		html|htm|xhtml|svg|svgz|js|mjs|xml|xsl|xslt|php|cgi|sh|swf) return 1;;
	esac
	return 0
}

urldecode() {
	printf '%b' "$(printf '%s' "$1" | sed 's/+/ /g; s/%\([0-9A-Fa-f][0-9A-Fa-f]\)/\\x\1/g')"
}

# q key -> the decoded value of ?key=
q() {
	set -f; _o=$IFS; IFS='&'   # a query string is data, never a glob
	for _kv in $QUERY_STRING; do
		case $_kv in "$1="*) IFS=$_o; set +f; urldecode "${_kv#*=}"; return 0;; esac
	done
	IFS=$_o; set +f
	return 1
}

# Random hex, up to 64 digits ($1 bytes). OpenWrt 25.12's BusyBox has no od: a hash of random bytes works everywhere.
rand_hex() { head -c 32 /dev/urandom | sha256sum | cut -c1-$(( $1 * 2 )); }
# A file's size in bytes, from its directory entry. Never "wc -c < file": BusyBox reads every byte (44 s for
# 143 MB on a USB drive), so each upload chunk would re-read the whole film. 0 when there is no file.
fsize() { [ -f "$1" ] && ls -ln "$1" | awk '{ print $5 }' || echo 0; }
hash_of() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }

# ---- devices ---------------------------------------------------------------
# One small file per device, written only when its owner or the admin changes
# something. "Last seen" lives in RAM so the USB drive is not written to every
# time a phone looks in.

dev_file() { echo "$ROOT/state/dev/$1"; }

dev_load() {
	d_name=; d_state=; d_quota=0; d_th=; d_first=0
	[ -f "$(dev_file "$1")" ] || return 1
	. "$(dev_file "$1")"
	return 0
}

dev_save() {
	mkdir -p "$ROOT/state/dev" "$ROOT/state/used"
	printf "d_name='%s'\nd_state='%s'\nd_quota='%s'\nd_th='%s'\nd_first='%s'\n" \
		"$d_name" "$d_state" "$d_quota" "$d_th" "$d_first" > "$(dev_file "$1").new" &&
		mv "$(dev_file "$1").new" "$(dev_file "$1")"
}

seen() { mkdir -p "$RAM"; now > "$RAM/seen.$1"; }
seen_at() { cat "$RAM/seen.$1" 2>/dev/null || echo 0; }

used_of() { cat "$ROOT/state/used/$1" 2>/dev/null || echo 0; }
set_used() { mkdir -p "$ROOT/state/used"; [ "$2" -lt 0 ] && set -- "$1" 0; echo "$2" > "$ROOT/state/used/$1"; }

quota_of() { [ "${d_quota:-0}" -gt 0 ] && echo "$d_quota" || echo "$DEFAULT_QUOTA"; }

total_used() {
	cat "$ROOT"/state/used/* 2>/dev/null | awk '{s+=$1} END{printf "%.0f", s}'
}
fs_free() { df -k "$ROOT" | awk 'NR==2{printf "%.0f", $4*1024}'; }
fs_size() { df -k "$ROOT" | awk 'NR==2{printf "%.0f", $2*1024}'; }

# Bytes this device may still add right now: the smallest of its own quota, the
# shared cap and what the drive can spare.
room_for() {
	_r=$(( $(quota_of) - $(used_of "$1") ))
	if [ "$TOTAL_CAP" -gt 0 ]; then
		_t=$(( TOTAL_CAP - $(total_used) ))
		[ $_t -lt $_r ] && _r=$_t
	fi
	_f=$(( $(fs_free) - RESERVE_MB * 1048576 ))
	[ $_f -lt $_r ] && _r=$_f
	[ $_r -lt 0 ] && _r=0
	echo $_r
}

# ---- locks -----------------------------------------------------------------
# mkdir is atomic. A lock names its owner so a CGI killed half way (power, a
# timeout) cannot wedge a device for good: a pid that is gone is stolen.
lock() {
	mkdir -p "$ROOT/state"
	_n=0; _still=0; _last=
	while ! mkdir "$ROOT/state/lock.$1" 2>/dev/null; do
		_pid=$(cat "$ROOT/state/lock.$1/pid" 2>/dev/null)
		if [ -z "$_pid" ] || [ ! -d "/proc/$_pid" ]; then
			rm -rf "$ROOT/state/lock.$1"; continue
		fi
		# An upload whose file has not grown for 10 s belongs to a client that is
		# gone (uhttpd would wait minutes for the rest): end its read, and that
		# request cuts its chunk off and lets go (cgi-bin/lb, put).
		_lf=$(cat "$ROOT/state/lock.$1/file" 2>/dev/null)
		if [ -n "$_lf" ]; then
			_sz=$(fsize "$_lf")
			if [ "$_sz" = "$_last" ]; then _still=$((_still + 1)); else _still=0; _last=$_sz; fi
			[ $_still -ge 10 ] && kill "$(cat "$ROOT/state/lock.$1/child" 2>/dev/null)" 2>/dev/null
		fi
		_n=$((_n + 1)); [ $_n -gt 40 ] && return 1
		sleep 1
	done
	echo $$ > "$ROOT/state/lock.$1/pid"
	LB_LOCKED="$LB_LOCKED $1"
}
unlock() { rm -rf "$ROOT/state/lock.$1"; }
unlock_all() { for _l in $LB_LOCKED; do unlock "$_l"; done; LB_LOCKED=; }

# ---- the catalogue ---------------------------------------------------------
# One tab-separated line per thing a client has said is worth listing:
#   id  device-name  path  size  mtime  kind  title  seconds  thumb
# The client wrote the title, the length and the picture. The router only keeps
# the list, so a library of thousands costs it one small file.
CATALOG() { echo "$ROOT/state/catalog.tsv"; }

catalog_drop() { # id path
	[ -f "$(CATALOG)" ] || return 0
	awk -F'\t' -v i="$1" -v p="$2" '!($1==i && $3==p)' "$(CATALOG)" > "$(CATALOG).new" &&
		mv "$(CATALOG).new" "$(CATALOG)"
}

# ---- JSON out --------------------------------------------------------------
# Every value is a number or text that went through clean_text / valid_id, so
# nothing here needs escaping.
dev_json() { # id
	dev_load "$1" || return 1
	printf '{"id":"%s","name":"%s","state":"%s","quota":%s,"used":%s,"seen":%s}' \
		"$1" "$d_name" "$d_state" "$(quota_of)" "$(used_of "$1")" "$(seen_at "$1")"
}

devices_json() {
	_c=
	printf '['
	for _f in "$ROOT"/state/dev/*; do
		[ -f "$_f" ] || continue
		case $_f in *.new) continue;; esac
		_id=${_f##*/}
		printf '%s' "$_c"; dev_json "$_id"; _c=,
	done
	printf ']'
}

summary_json() {
	printf '{"name":"%s","free":%s,"size":%s,"used":%s,"reserve":%s,"defaultQuota":%s,"totalCap":%s,"autoApprove":%s}' \
		"$NAME" "$(fs_free)" "$(fs_size)" "$(total_used)" "$((RESERVE_MB * 1048576))" \
		"$DEFAULT_QUOTA" "$TOTAL_CAP" "$AUTO_APPROVE"
}

# ---- settings --------------------------------------------------------------
set_conf() { # KEY VALUE   (flash is written only when the value changes)
	case $1 in NAME|DEFAULT_QUOTA|TOTAL_CAP|RESERVE_MB|AUTO_APPROVE|MAX_DEVICES) ;; *) return 1;; esac
	_v=$(clean_text "$2" 40)
	mkdir -p "$LB_CONF"
	[ "$(eval echo "\$$1")" = "$_v" ] && return 0
	[ -f "$LB_CONF/conf" ] && grep -v "^$1=" "$LB_CONF/conf" > "$LB_CONF/conf.new"
	[ -f "$LB_CONF/conf.new" ] || : > "$LB_CONF/conf.new"
	printf "%s='%s'\n" "$1" "$_v" >> "$LB_CONF/conf.new"
	mv "$LB_CONF/conf.new" "$LB_CONF/conf"
	eval "$1=\$_v"
}

# ---- actions both the CGI and lbctl use -----------------------------------
act_approve() { # id [quota-bytes]
	valid_id "$1" && dev_load "$1" || return 1
	d_state=ok
	[ -n "$2" ] && { is_num "$2" || return 1; d_quota=$2; }
	dev_save "$1"
}
act_block() { valid_id "$1" && dev_load "$1" || return 1; d_state=blocked; dev_save "$1"; }
act_quota() { valid_id "$1" && dev_load "$1" || return 1; is_num "$2" || return 1; d_quota=$2; dev_save "$1"; }

# Forget a device: its record and, with $2 = files, everything it stored.
act_forget() {
	valid_id "$1" || return 1
	rm -f "$(dev_file "$1")" "$RAM/seen.$1"
	if [ "$2" = files ]; then
		rm -rf "$ROOT/pub/f/$1"; rm -f "$ROOT/state/used/$1"
		awk -F'\t' -v i="$1" '$1!=i' "$(CATALOG)" > "$(CATALOG).new" 2>/dev/null && mv "$(CATALOG).new" "$(CATALOG)"
	fi
}

# Count again from the files themselves, for when a drive was edited by hand.
act_recount() {
	for _d in "$ROOT"/pub/f/*; do
		[ -d "$_d" ] || continue
		_id=${_d##*/}
		find "$_d" -type f | while IFS= read -r _x; do fsize "$_x"; done |
			awk '{s+=$1} END{printf "%.0f\n", s}' > "$ROOT/state/used/$_id"
	done
}

# ---- guests ----------------------------------------------------------------
# The LANTern guest page is served from here, so a browser that opens the router
# is a guest of it exactly as it is of a computer running LANTern. A guest is a
# device like any other: the same state file, quota and approval, so the owner
# manages guests and phones in one list. What differs is how it proves itself:
# a cookie the router set when it joined, not a token a program keeps.

# The router's id as the guest page sees it. Made at install, never changes.
router_id() { cat "$LB_CONF/id" 2>/dev/null || hash_of "$NAME" | cut -c1-32; }

# The guest cookie's value, if there is one and it is 32 hex digits.
cookie_token() {
	set -f; _o=$IFS; IFS=';'
	for _c in $HTTP_COOKIE; do
		_c=${_c# }
		case $_c in lantern_guest=*)
			IFS=$_o; set +f; _t=${_c#lantern_guest=}
			case $_t in ''|*[!0-9a-f]*) return 1;; esac
			[ ${#_t} -eq 32 ] && { echo "$_t"; return 0; }
			return 1;;
		esac
	done
	IFS=$_o; set +f; return 1
}
guest_id() { echo "g$(hash_of "id$1" | cut -c1-24)"; }

# ---- the library the guest page reads --------------------------------------
# Plain files, rewritten when the list changes and served as they are, so
# opening the library costs the router nothing. The addresses in it name the
# router "lantern-bridge"; the page swaps in whatever name it was opened by.
publish_index() {
	_w="$ROOT/web"
	mkdir -p "$_w/media" || return 1
	printf '[{"mode":"media","name":"%s","slug":"media"}]
' "$NAME" > "$_w/shares.json.new" && mv "$_w/shares.json.new" "$_w/shares.json"
	LC_ALL=C awk -F'	' -v port="$MEDIA_PORT" '
		function enc(s,   i, c, o) {
			o = ""
			for (i = 1; i <= length(s); i++) {
				c = substr(s, i, 1)
				if (c ~ /[A-Za-z0-9._~\/-]/) o = o c
				else o = o sprintf("%%%02X", ord[c])
			}
			return o
		}
		function esc(s) { gsub(/"/, "\\\"", s); return s }
		BEGIN { for (i = 1; i < 256; i++) ord[sprintf("%c", i)] = i; printf "["; sep = "" }
		$6 == "video" || $6 == "audio" {
			base = "http://lantern-bridge:" port "/f/" $1 "/"
			printf "%s{\"id\":\"bridge:%s:%s\",\"title\":\"%s\",\"shareId\":\"bridge\",\"relPath\":\"%s\",", sep, $1, esc($3), esc($7), esc($3)
			printf "\"durationSec\":%d,\"sizeBytes\":%.0f,\"kind\":\"film\",\"genres\":[],\"addedAt\":%.0f,\"progressSec\":0,", $8, $4, $5 * 1000
			printf "\"streamUrl\":\"%s%s\"", base, enc($3)
			if ($9 != "") printf ",\"posterUrl\":\"%s%s\"", base, enc($9)
			printf "}"; sep = ","
		}
		END { print "]" }' "$(CATALOG)" > "$_w/media/index.json.new" 2>/dev/null || printf '[]
' > "$_w/media/index.json.new"
	mv "$_w/media/index.json.new" "$_w/media/index.json"
}
