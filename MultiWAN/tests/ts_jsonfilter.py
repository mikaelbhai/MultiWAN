import sys, json, re
# jsonfilter stand-in for the Tailscale checks: -s STRING or -i FILE (else stdin), -e [VAR=]@.a.b[*] (repeatable).
# With VAR= it prints  export VAR='v1 v2';  like jsonfilter does for the shell to eval.
args = sys.argv[1:]
src = None; exprs = []
i = 0
while i < len(args):
    if args[i] == '-s': src = args[i + 1]; i += 2
    elif args[i] == '-i': src = open(args[i + 1]).read(); i += 2
    elif args[i] == '-e': exprs.append(args[i + 1]); i += 2
    else: i += 1
if src is None: src = sys.stdin.read()
try:
    data = json.loads(src or 'null')
except Exception:
    sys.exit(1)
tok = re.compile(r'\.([A-Za-z0-9_]+)|\[(\*|\d+)\]')
def ev(path, d):
    cur = [d]
    for m in tok.finditer(path):
        nxt = []
        for c in cur:
            if m.group(1):
                if isinstance(c, dict) and m.group(1) in c: nxt.append(c[m.group(1)])
            elif m.group(2) == '*':
                if isinstance(c, list): nxt.extend(c)
                elif isinstance(c, dict): nxt.extend(c.values())
            else:
                n = int(m.group(2))
                if isinstance(c, list) and n < len(c): nxt.append(c[n])
        cur = nxt
    return cur
def s(v):
    if isinstance(v, bool): return 'true' if v else 'false'
    return str(v)
found = False
for e in exprs:
    var = None
    if '=' in e.split('@', 1)[0]:
        var, e = e.split('=', 1)
    vals = ev(e[1:], data)
    if not vals: continue
    found = True
    if var: print("export %s='%s'; " % (var, ' '.join(s(v) for v in vals)), end='')
    else:
        for v in vals: print(s(v))
sys.exit(0 if found else 1)
