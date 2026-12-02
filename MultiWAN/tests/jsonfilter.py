import sys, json, re
# minimal jsonfilter: -e EXPR (repeatable); reads JSON on stdin; prints matches, exit 1 when none
exprs = [sys.argv[i + 1] for i in range(1, len(sys.argv) - 1) if sys.argv[i] == '-e']
try:
    data = json.loads(sys.stdin.read() or 'null')
except Exception:
    sys.exit(1)
tok = re.compile(r'\.([A-Za-z0-9_]+)|\["([^"]+)"\]|\[(\d+)\]|\[@\.([A-Za-z0-9_]+)="([^"]*)"\]')
def ev(e, d):
    assert e.startswith('@')
    cur = [d]
    for m in tok.finditer(e[1:]):
        nxt = []
        for c in cur:
            if m.group(1) or m.group(2):
                k = m.group(1) or m.group(2)
                if isinstance(c, dict) and k in c: nxt.append(c[k])
            elif m.group(3):
                if isinstance(c, list) and int(m.group(3)) < len(c): nxt.append(c[int(m.group(3))])
            else:
                if isinstance(c, list):
                    nxt += [x for x in c if isinstance(x, dict) and str(x.get(m.group(4))) == m.group(5)]
        cur = nxt
    return cur
out = []
for e in exprs:
    for v in ev(e, data):
        out.append('true' if v is True else 'false' if v is False else v if isinstance(v, str) else json.dumps(v))
if not out: sys.exit(1)
print('\n'.join(str(x) for x in out))
