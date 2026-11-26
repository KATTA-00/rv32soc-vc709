#!/usr/bin/env python3
"""Worst-case stack depth for rvOS from clang -fstack-usage (.su) frame sizes
and the static call graph in the linked ELF's disassembly. Indirect calls are
resolved by hand: u_start calls a program's main through a pointer."""
import re, subprocess, sys, glob
su = {}
for f in glob.glob(sys.argv[2] + "/*.su"):
    for line in open(f):
        loc, size, kind = line.rstrip("\n").split("\t")
        name = loc.split(":")[-1]
        su[name] = max(su.get(name, 0), int(size))
        if kind != "static": print(f"warning: {name} has {kind} stack usage")
dis = subprocess.run(["llvm-objdump", "-d", "--no-show-raw-insn", sys.argv[1]], capture_output=True, text=True).stdout
# function entry addresses from the symbol table (objdump's own <sym> labels are
# unreliable for auipc+jalr pairs with negative offsets, so targets are computed)
func_at = {}
for l in subprocess.run(["llvm-nm", sys.argv[1]], capture_output=True, text=True).stdout.split("\n"):
    p = l.split()
    if len(p) == 3 and p[1] in "Tt": func_at[int(p[0], 16)] = p[2]
calls, cur, base = {}, None, {}
for l in dis.split("\n"):
    m = re.match(r"^([0-9a-f]+) <([^>]+)>:", l)
    if m: cur = m.group(2); calls[cur] = set(); base = {}; continue
    m = re.match(r"^\s*([0-9a-f]+):\s+(\S+)\s*(.*)$", l)
    if not (cur and m): continue
    addr, op, args = int(m.group(1), 16), m.group(2), m.group(3)
    a = [x.strip() for x in args.split("<")[0].split(",")]
    if op == "auipc":                                   # auipc rd, imm20
        base[a[0]] = (addr + (int(a[1], 16) << 12)) & 0xffffffff
    elif op == "jal" and len(a) >= 2 and a[0] == "ra":  # jal ra, target
        t = int(a[1], 16); calls[cur].add(func_at.get(t, f"?{t:x}"))
    elif op == "jalr":
        m2 = re.match(r"(-?0x[0-9a-f]+|-?\d+)?\(?([a-z0-9]+)\)?$", a[-1])
        reg = m2.group(2) if m2 else a[-1]
        off = int(m2.group(1), 0) if m2 and m2.group(1) else 0
        if reg in base:                                 # auipc+jalr: direct call or tail call
            t = (base[reg] + off) & 0xffffffff
            if func_at.get(t) and func_at[t] != cur: calls[cur].add(func_at[t])
        elif reg not in ("ra",) or len(a) > 1:          # jalr through a register: indirect
            if not (len(a) == 1 and a[0] == "ra"):      # plain "ret" is not a call
                calls[cur].add("<indirect>")
progs = [n for n in calls if n.endswith("_main") and n != "kmain"]
def depth(fn, seen=()):
    if fn in seen: raise SystemExit(f"recursion: {' -> '.join(seen + (fn,))}")
    callees = set(calls.get(fn, ()))
    if "<indirect>" in callees:
        callees.discard("<indirect>")
        if fn == "u_start": callees |= set(progs)
        else: raise SystemExit(f"unresolved indirect call in {fn}")
    best = (0, ())
    for c in callees:
        d = depth(c, seen + (fn,))
        if d[0] > best[0]: best = d
    return su.get(fn, 0) + best[0], (fn,) + best[1]
for entry, limit in [("kmain", 4096), ("trap_handler", 4096), ("u_start", 4096 - 80)]:
    d, chain = depth(entry)
    print(f"{entry:13s} worst {d:5d} B of {limit} B ({100*d//limit:2d}%): {' -> '.join(f'{f}({su.get(f,0)})' for f in chain)}")
