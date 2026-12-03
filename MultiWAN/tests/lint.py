"""Code-wide checks for KINDS of bugs we have fixed before, so they cannot come back anywhere in the router software.

Run by test_regress.sh (and so by run_all.sh, and so before every build). Prints "PASS <name>" or
"FAIL <name>: <file>:<line> <why>" lines. Add a check here whenever a fixed bug could be written again elsewhere.

Usage: python -I lint.py <package folder>
"""
import os
import re
import sys

PKG = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), '..', 'package')
fails = []


def files(sub, exts):
    root = os.path.join(PKG, sub)
    for d, _, fs in os.walk(root):
        for f in sorted(fs):
            if f.endswith(exts) or (not exts and '.' not in f):
                yield os.path.join(d, f)


def read(p):
    with open(p, encoding='utf-8', errors='replace') as fh:
        return fh.read().split('\n')


def rel(p):
    return os.path.relpath(p, PKG).replace('\\', '/')


def check(name, found):
    if found:
        for f in found:
            print('FAIL %s: %s' % (name, f))
    else:
        print('PASS %s' % name)


SH = [p for p in files('lib', ('.sh',))] + list(files('init.d', ())) + list(files('hotplug', ()))
JS = list(files('www', ('.js', '.html')))


def enclosing_function(lines, i):
    """the shell function that line i is in: (name, body lines)"""
    start = None
    for j in range(i, -1, -1):
        if re.match(r'^[A-Za-z_][A-Za-z0-9_]*\(\) *\{', lines[j]):
            start = j
            break
    if start is None:
        return '', lines
    end = len(lines)
    for j in range(start + 1, len(lines)):
        if lines[j].startswith('}'):
            end = j + 1
            break
    return lines[start].split('(')[0], lines[start:end]


# ---- 1. "online" must mean on the network NOW (found 2026-11-27, came back 2026-12-02) ----
# A lease lasts 12 hours and a STALE neighbour entry lingers, so "has a lease / any ARP entry" showed every device
# that had been home that day as online. Every place that decides a device or router is online uses mw_active_macs
# (common.sh), a live neighbour state, a ping, or mwan3 (for internet lines).
LIVE = re.compile(r'mw_active_macs|LIVE_MACS|REACHABLE|\bping\b|mwan3|nw_present|wifi_peer|iwinfo|assoclist')
found = []
for p in SH:
    L = read(p)
    for i, line in enumerate(L):
        s = line.strip()
        if s.startswith('#'):
            continue
        if re.search(r'\bonline=1\b|\bonline="1"|jbool online\b|"online":true', s):
            name, body = enclosing_function(L, i)
            if not LIVE.search('\n'.join(body)):
                found.append('%s:%d %s() decides "online" without a live check (mw_active_macs)' % (rel(p), i + 1, name))
check('online means on the network now (no lease / ARP-only presence)', found)

# ---- 2. a STALE neighbour is not "there" (same bug, the neighbour-table form) ----
# "not FAILED or INCOMPLETE" lets STALE (hours old) through. Fine for finding a device's addresses, not for who
# is there: such lines must say so with the marker comment "lint: neigh-addr" on them or just above.
found = []
for p in SH:
    L = read(p)
    for i, line in enumerate(L):
        if line.lstrip().startswith('#'):
            continue
        if re.search(r'FAILED\|INCOMPLETE', line) and 'lint: neigh-addr' not in line and \
                not (i and 'lint: neigh-addr' in L[i - 1]):
            found.append('%s:%d counts STALE neighbours as present (use REACHABLE|DELAY|PROBE|PERMANENT, '
                         'or mark an address lookup with "# lint: neigh-addr")' % (rel(p), i + 1))
check('a STALE neighbour entry is not counted as present', found)

# ---- 3. text escaped twice (found 2026-12-02: page titles showed "SSH &amp; keys") ----
# Functions that escape their first argument themselves must get plain text: "&", not "&amp;".
found = []
for p in JS:
    src = '\n'.join(read(p))
    escapers = {'esc'}
    for m in re.finditer(r'function\s+([A-Za-z_$][\w$]*)\s*\(\s*([A-Za-z_$][\w$]*)', src):
        body = src[m.end():m.end() + 1500]
        nxt = re.search(r'\nfunction\s', body)
        body = body[:nxt.start()] if nxt else body
        if re.search(r'\besc\(\s*' + re.escape(m.group(2)) + r'\s*\)', body):
            escapers.add(m.group(1))
    call = re.compile(r'(?<![\w$.])(' + '|'.join(sorted(escapers)) + r")\(\s*(['\"])((?:\\.|(?!\2).)*)\2")
    for m in call.finditer(src):
        if re.search(r'&(amp|lt|gt|quot|#\d+);', m.group(3)):
            line = src.count('\n', 0, m.start()) + 1
            found.append("%s:%d %s('%s') is escaped again inside %s(): write the plain character" %
                         (rel(p), line, m.group(1), m.group(3)[:50], m.group(1)))
check('no text escaped twice (&amp;amp;)', found)

# ---- 4. Windows line ends break the router's shell (CRLF files, found 2026-11) ----
found = []
for p in SH:
    with open(p, 'rb') as fh:
        if b'\r\n' in fh.read():
            found.append('%s has Windows line ends (CRLF): BusyBox sh fails on them' % rel(p))
check('no CRLF line ends in router scripts', found)
