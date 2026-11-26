#!/usr/bin/env python3
"""Print rvfi_* signals (and a few core internals) per cycle from a riscv-formal counterexample VCD."""
import sys, re
vcd = open(sys.argv[1]).read().split("\n")
want = sys.argv[2].split(",") if len(sys.argv) > 2 else None
ids, names, scope = {}, {}, []
i = 0
while i < len(vcd):
    l = vcd[i].strip()
    if l.startswith("$scope"): scope.append(l.split()[2])
    elif l.startswith("$upscope"): scope.pop()
    elif l.startswith("$var"):
        p = l.split(); code, name = p[3], p[4]
        full = ".".join(scope[1:] + [name])
        if want is None or any(re.fullmatch(w, full) for w in want):
            ids.setdefault(code, []).append(full)
    elif l.startswith("$enddefinitions"): break
    i += 1
cur, t, rows = {}, None, []
for l in vcd[i+1:]:
    l = l.strip()
    if not l: continue
    if l[0] == "#":
        if t is not None: rows.append((t, dict(cur)))
        t = int(l[1:]); continue
    if l[0] in "bB":
        v, code = l[1:].split()
    else:
        v, code = l[0], l[1:]
    if code in ids:
        for n in ids[code]:
            cur[n] = int(v, 2) if set(v) <= set("01") else v
if t is not None: rows.append((t, dict(cur)))
cols = sorted({n for _, r in rows for n in r})
for t, r in rows:
    print(f"t={t:4d} " + " ".join(f"{c.split('.')[-1]}={r.get(c,'?'):x}" if isinstance(r.get(c), int) else f"{c.split('.')[-1]}={r.get(c,'?')}" for c in cols))
