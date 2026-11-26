#!/usr/bin/env python3
"""Bit-level longest register-to-register path in a Yosys synth_xilinx JSON
netlist. Structural estimate only (no placement or routing): reports LUT
levels, carry bits and DSPs on the worst path, plus a rough ns figure from
the per-element delays below, which are approximations, not datasheet values.
"""
import json, sys, functools
sys.setrecursionlimit(100000)

# Assumed delays (ns) for a 7-series -2 part, each including typical routing.
D_LUT, D_MUXF, D_CARRY_BIT, D_DSP = 0.55, 0.30, 0.05, 3.5
T_FF_CQ, T_BRAM_CQ, T_SETUP = 0.40, 2.10, 0.30

mod = json.load(open(sys.argv[1]))["modules"][sys.argv[2]]
SEQ = ("FD", "RAMB")                       # sequential cells: path start/end points
driver = {}                                # bit -> (cell, port, index)
for cn, c in mod["cells"].items():
    for p, bits in c["connections"].items():
        if c["port_directions"].get(p) == "output":
            for i, b in enumerate(bits):
                if isinstance(b, int): driver[b] = (cn, p, i)

def deps(cell, port, idx):
    """Input bits that combinationally affect output (port, idx), and the delay."""
    c = mod["cells"][cell]; t = c["type"]; conn = c["connections"]
    ins = lambda *ps: [b for p in ps for b in conn.get(p, []) if isinstance(b, int)]
    if t.startswith("LUT"):  return ins(*[p for p in conn if p.startswith("I")]), D_LUT, "LUT"
    if t.startswith("MUXF"): return ins("I0", "I1", "S"), D_MUXF, t
    if t == "CARRY4":       # O[i], CO[i] depend on S[0..i], DI[0..i], CI, CYINIT
        lo = lambda p: [b for b in conn.get(p, [])[:idx + 1] if isinstance(b, int)]
        return lo("S") + lo("DI") + ins("CI", "CYINIT"), D_CARRY_BIT * (idx + 1), "CARRY4"
    if t == "DSP48E1":      return ins(*[p for p in conn if p in ("A", "B", "C", "D", "ACIN", "BCIN", "PCIN", "CARRYIN")]), D_DSP, "DSP"
    if t.startswith("RAM32") or t.startswith("RAM64"):   # LUT-RAM: async read from address
        return ins(*[p for p in conn if p.startswith("ADDR")]), D_LUT, "LUTRAM"
    return None, 0.0, t                      # sequential or unknown: a path start point

# RTL-visible net name for a bit (skip Yosys-internal $-names when possible)
names = {}
for n, info in mod["netnames"].items():
    for i, b in enumerate(info["bits"]):
        if isinstance(b, int):
            hidden = info.get("hide_name", 0) or "$" in n
            if b not in names or (names[b][1] and not hidden):
                names[b] = (f"{n}[{i}]" if len(info["bits"]) > 1 else n, hidden)
def netname(bit):
    n, hidden = names.get(bit, ("?", True))
    return "(internal)" if hidden else n

@functools.lru_cache(maxsize=None)
def arrival(bit):
    """(arrival ns, path) at a bit; path = list of (cell type, src)."""
    if bit not in driver: return 0.0, ()
    nm = netname(bit)
    cn, p, i = driver[bit]
    d_in, d, kind = deps(cn, p, i)
    src = mod["cells"][cn]["attributes"].get("src", "").split("|")[0]
    if d_in is None:
        start = T_BRAM_CQ if mod["cells"][cn]["type"].startswith("RAMB") else T_FF_CQ
        return start, ((mod["cells"][cn]["type"], nm),)
    best = max((arrival(b) for b in d_in), default=(0.0, ()), key=lambda x: x[0])
    return best[0] + d, best[1] + ((kind, nm),)

worst = (0.0, (), "")
for cn, c in mod["cells"].items():
    if not c["type"].startswith(SEQ): continue
    for p, bits in c["connections"].items():
        if c["port_directions"].get(p) != "input" or p in ("C", "CLKARDCLK", "CLKBWRCLK"): continue
        for b in bits:
            if isinstance(b, int):
                a = arrival(b)
                if a[0] > worst[0]: worst = (a[0], a[1], f"{c['type']}.{p} ({c['attributes'].get('src','').split('|')[0]})")
t, path, end = worst
kinds = [k for k, _ in path]
print(f"worst path: {kinds.count('LUT')} LUT + {kinds.count('LUTRAM')} LUT-RAM levels, "
      f"{kinds.count('CARRY4')} CARRY4 cells, {kinds.count('DSP')} DSP48E1, "
      f"{sum(1 for k in kinds if k.startswith('MUXF'))} MUXF")
print(f"estimated delay {t + T_SETUP:.1f} ns -> about {1000/(t + T_SETUP):.0f} MHz (assumed element delays; not a timing analysis)")
print(f"ends at {end}")
for k, n in path:
    if n != "(internal)": print(f"   {k:8s} -> {n}")
