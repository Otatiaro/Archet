"""Rough timing estimate of a yosys netlist synthesised for Spartan-6 (synth_xilinx -family
xc6s, write_json): longest register-to-register path of each clock domain, with delays
of the -2 speed grade (DS162: LUT 0.25 ns, carry 0.1 ns per 4 bits, FF clock-to-out
0.45 ns and setup 0.35 ns, block RAM clock-to-out 1.85 ns) and a fixed routing delay per
net. Not a substitute for trce: placement is ignored; the routing delay per net is the
uncertainty (0.6 ns typical for short nets, 1 ns pessimistic).

Usage: python xc6s_paths.py netlist.json [net_ns]
"""
import json, sys
from collections import defaultdict

net_ns = float(sys.argv[2]) if len(sys.argv) > 2 else 0.6
d = json.load(open(sys.argv[1]))
mod = next(m for m in d["modules"].values() if m.get("attributes", {}).get("top"))
cells = mod["cells"]
names = {}
for n, v in mod["netnames"].items():
    for b in v["bits"]:
        if isinstance(b, int) and (b not in names or len(n) < len(names[b])):
            names[b] = n

FF = ("FDRE", "FDSE", "FDCE", "FDPE", "FDRE_1", "FDSE_1", "FDCE_1", "FDPE_1", "FD", "FDE")
SEQ_OUT = {"RAMB16BWER": 1.85, "RAMB8BWER": 1.85, "SRL16E": 1.2}

def is_seq(t):
    return t in FF or t in SEQ_OUT

# driver of each bit, users of each bit
drv = {}
users = defaultdict(list)
for cn, c in cells.items():
    for p, bits in c["connections"].items():
        dirn = c["port_directions"].get(p, "input")
        for b in bits:
            if not isinstance(b, int):
                continue
            if dirn == "output":
                drv[b] = (cn, p)
            else:
                users[b].append((cn, p))

def clk_of(cn):
    c = cells[cn]
    for p in ("C", "CLK", "CLKA", "CLKAWRCLK", "WCLK"):
        if p in c["connections"]:
            b = c["connections"][p][0]
            return names.get(b, str(b))
    return "?"

def comb_delay(t, inp, out):
    if t.startswith("LUT"):
        return 0.25
    if t == "CARRY4":
        if inp == "CI" and out.startswith("CO"):
            return 0.10
        return 0.40
    if t.startswith("MUXF"):
        return 0.30
    return 0.30

# arrival time at each bit (longest), memoised DFS over combinational cells
sys.setrecursionlimit(100000)
arr = {}
src_clk = {}
def arrival(b):
    if b in arr:
        return arr[b]
    if b not in drv:
        arr[b] = (0.0, None)
        return arr[b]
    cn, p = drv[b]
    c = cells[cn]
    t = c["type"]
    if is_seq(t):
        arr[b] = (SEQ_OUT.get(t, 0.45), cn)
        return arr[b]
    if t in ("BUFG", "IBUF", "IOBUF", "OBUF", "BUFGP", "IBUFG") or not t[0].isupper():
        arr[b] = (0.0, None)
        return arr[b]
    arr[b] = (0.0, None)          # cycle guard
    best = (0.0, None)
    for ip, bits in c["connections"].items():
        if c["port_directions"].get(ip) != "input":
            continue
        for ib in bits:
            if not isinstance(ib, int):
                continue
            a, s = arrival(ib)
            v = a + net_ns + comb_delay(t, ip, p)
            if v > best[0]:
                best = (v, s)
    arr[b] = best
    return best

worst = {}
for cn, c in cells.items():
    t = c["type"]
    if not is_seq(t):
        continue
    clk = clk_of(cn)
    for p, bits in c["connections"].items():
        if c["port_directions"].get(p) != "input" or p in ("C", "CLK", "CLKA", "CLKB",
                                                             "CLKAWRCLK", "CLKBRDCLK"):
            continue
        for b in bits:
            if not isinstance(b, int):
                continue
            a, s = arrival(b)
            if s is None:
                continue
            if clk_of(s) != clk:
                continue          # cross-domain: not a single-cycle path
            tot = a + net_ns + 0.35
            if tot > worst.get(clk, (0,))[0]:
                worst[clk] = (tot, s, cn)

for clk, (tot, s, e) in sorted(worst.items(), key=lambda x: -x[1][0]):
    print(f"{clk[:40]:40} {tot:6.2f} ns  {1000 / tot:6.1f} MHz   {s[:40]} -> {e[:40]}")
