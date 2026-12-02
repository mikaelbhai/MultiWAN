#!/bin/bash
# Runs every router-software test (Git Bash on Windows, or Linux with python). Each test stubs uci, ubus, curl etc.
# and checks the scripts in ../package without a router. Prints one line per test file and exits 1 on any failure.
cd "$(dirname "$0")" || exit 1
bad=0
for t in test*.sh; do
    out=$(bash "$t" 2>&1)
    p=$(printf '%s\n' "$out" | grep -c '^PASS'); f=$(printf '%s\n' "$out" | grep -c '^FAIL')
    s=$(printf '%s\n' "$out" | sed -n 's/^PASS \([0-9][0-9]*\) FAIL \([0-9][0-9]*\)$/\1 \2/p' | tail -n1)
    [ -n "$s" ] && { p=${s% *}; f=${s#* }; }
    echo "$t: $p passed, $f failed"
    [ "$f" = 0 ] || { bad=1; printf '%s\n' "$out" | grep '^FAIL'; }
done
exit $bad
