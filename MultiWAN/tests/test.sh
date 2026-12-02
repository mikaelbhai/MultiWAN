#!/bin/bash
PKG="${PKG:-$(cd "$(dirname "$0")/../package" && pwd)}"
# Test fw_probe from fw.sh with stub curl / uci / jsonfilter / logger.
T=$(cd "$(dirname "$0")" && pwd)
SRC=$PKG/lib/fw.sh
W=$T/work; rm -rf "$W"; mkdir -p "$W/bin"
export W
cat > "$W/bin/curl" <<'EOF'
#!/bin/bash
# responses: $W/site/<host-path>/<file> ; missing file = fail
url=""; out=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift ;; -m|-r|--cacert) shift ;; -*) ;; *) url="$1" ;; esac; shift; done
echo "$url" >> "$W/curl.log"
p=${url#https://}; p=${p%%\?*}
[ -f "$W/site/$p" ] || exit 22
if [ -n "$out" ]; then cat "$W/site/$p" > "$out"; else cat "$W/site/$p"; fi
EOF
cat > "$W/bin/uci" <<'EOF'
#!/bin/bash
[ "$1" = "-q" ] && shift
f=$W/uci.txt; touch "$f"
case "$1" in
  get) v=$(grep "^$2=" "$f" | tail -n1); [ -n "$v" ] || exit 1; echo "${v#*=}" ;;
  set) echo "$2" | tr -d "'" >> "$f" ;;
  commit) echo commit >> "$W/commits" ;;
esac
EOF
cat > "$W/bin/jsonfilter" <<'EOF'
#!/bin/bash
sed -n 's/.*"version": *"\([^"]*\)".*/\1/p'
EOF
cat > "$W/bin/logger" <<'EOF'
#!/bin/bash
echo "$*" >> "$W/log.txt"
EOF
chmod +x "$W/bin/"*
export PATH="$W/bin:$PATH"
# fw.sh with the router paths made local
sed -e "s#^\. /usr/lib/mwadmin/common.sh#uget() { uci -q get \"\$1\" 2>/dev/null; }; uget_d() { local v; v=\$(uci -q get \"\$1\" 2>/dev/null); [ -n \"\$v\" ] \&\& printf '%s' \"\$v\" || printf '%s' \"\$2\"; }; log() { logger -t mwadmin \"\$*\"; }; MW_RUN=$W/run#" \
    -e "s#^FW_VERFILE=.*#FW_VERFILE=$W/fw_version#" -e "s#/tmp/mwadmin-cabundle.pem#$W/ca.pem#" "$SRC" > "$W/fw.sh"
fail=0
check() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1"; fail=1; fi; }
probe() { rm -f "$W/curl.log"; ( . "$W/fw.sh"; fw_probe "$@" ); }
base() { ( . "$W/fw.sh"; fw_base ); }
ver() { mkdir -p "$W/site/$1"; echo "{\"version\": \"$2\", \"sha256\": \"x\"}" > "$W/site/$1/version.json"; }
NEW=baytaar.com/router/fw; OLD=mikaelbhai.com/router/fw
echo 1.1.0.202612012236 > "$W/fw_version"
ver $OLD 1.1.0.202612021200; echo pkg > "$W/site/$OLD/baytaar-fw.tar.gz"

probe now
check "nothing at the new address: stays on the old one" '[ "$(base)" = "https://mikaelbhai.com/router/fw" ] && [ ! -f "$W/commits" ]'
check "the old address is used for updates" 'grep -q "^https://mikaelbhai.com/router/fw" <<< "$(base)"'

probe
check "within the hour: no second look" '[ ! -s "$W/curl.log" ]'

ver $NEW 1.1.0.202611201615; echo pkg > "$W/site/$NEW/baytaar-fw.tar.gz"
probe now
check "new address older than this router: no switch" '[ ! -f "$W/commits" ]'

ver $NEW 1.1.0.202612012236
probe now
check "new address older than the old one: no switch" '[ ! -f "$W/commits" ]'

ver $NEW 1.1.0.202612021200; rm "$W/site/$NEW/baytaar-fw.tar.gz"
probe now
check "package missing at the new address: no switch" '[ ! -f "$W/commits" ]'

echo pkg > "$W/site/$NEW/baytaar-fw.tar.gz"
probe now
check "everything there: switched" '[ "$(base)" = "https://baytaar.com/router/fw" ] && [ -f "$W/commits" ]'
check "switch logged" 'grep -q "now come from https://baytaar.com/router/fw" "$W/log.txt"'

rm -rf "$W/site/$NEW"
probe now
check "after the switch: never looks again, even with now" '[ ! -s "$W/curl.log" ] && [ "$(base)" = "https://baytaar.com/router/fw" ]'

# old site down entirely, new site current: switches
rm -f "$W/uci.txt" "$W/commits" "$W/run/fw_probe_at"; rm -rf "$W/site/$OLD"
ver $NEW 1.1.0.202612021200; echo pkg > "$W/site/$NEW/baytaar-fw.tar.gz"
probe now
check "old site gone, new site current: switched" '[ "$(base)" = "https://baytaar.com/router/fw" ]'

# a set address always wins
echo "mwadmin.fw.url=https://example.test/fw" > "$W/uci.txt"; rm -f "$W/commits"
probe now
check "an address set by hand is kept" '[ "$(base)" = "https://example.test/fw" ] && [ ! -s "$W/curl.log" ]'

sh -n "$SRC" && echo "PASS sh -n fw.sh" || { echo "FAIL sh -n"; fail=1; }
sh -n $PKG/lib/events.sh && echo "PASS sh -n events.sh" || { echo "FAIL sh -n events"; fail=1; }
exit $fail
