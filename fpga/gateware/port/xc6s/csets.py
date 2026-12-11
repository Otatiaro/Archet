"""Mark the flip-flops of small control sets in a yosys RTLIL netlist, so that the build can
fold their synchronous reset and clock enable into the logic (dffunmap) before map_ffs.

The 8 flip-flops of a Spartan-6 slice share their clock, set/reset and clock enable (UG384):
a control set of a few flip-flops takes a whole slice for them. Folding a small set into the
plain set of its clock (no reset, no enable) costs at most a LUT input per flip-flop, which
the LUT in front of it often has free.

Usage: python csets.py in.il out.il [--max N]
Marks (attribute archet_csm) every flip-flop with a synchronous reset or a clock enable whose
control set has fewer than N flip-flops (default 8). Left alone: asynchronous resets and
flip-flops whose output carries IOB or ASYNC_REG (IOB registers, synchronisers).
"""
import argparse, re
from collections import defaultdict

# fine-grained flip-flops after dfflegalize: sync reset ($_SDFF*), enable without async reset
FOLD = re.compile(r"\$_(SDFF|SDFFE|SDFFCE)_[PN][PN][01]([PN])?_$|\$_DFFE_[PN][PN]_$")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("inp")
    ap.add_argument("out")
    ap.add_argument("--max", type=int, default=8)
    a = ap.parse_args()
    lines = open(a.inp).read().split("\n")

    keep = set()        # wires with IOB or ASYNC_REG
    attrs = []
    cells = []          # (line index of "cell", type, {port: sigspec})
    cur = None
    for i, l in enumerate(lines):
        s = l.strip()
        if s.startswith("attribute "):
            attrs.append(s)
            continue
        if s.startswith("wire "):
            if any(x.startswith(("attribute \\IOB", "attribute \\ASYNC_REG")) for x in attrs):
                keep.add(s.split()[-1])
            attrs = []
            continue
        if s.startswith("cell "):
            _, typ, _name = s.split(None, 2)
            cur = (i, typ, {}) if FOLD.match(typ) else None
            attrs = []
            continue
        if cur and s.startswith("connect "):
            _, port, sig = s.split(None, 2)
            cur[2][port] = sig
            continue
        if s == "end" and cur:
            cells.append(cur)
            cur = None
        attrs = [] if not s.startswith("attribute ") else attrs

    def wires(sig):
        return set(re.findall(r"(\\\S+|\$\S+)", sig))

    sets = defaultdict(list)
    for i, typ, p in cells:
        # one set per clock, reset and enable (with their polarities); the reset value is
        # per flip-flop and does not split a set
        key = (p.get("\\C"), p.get("\\R"), p.get("\\E"), re.sub(r"[01]", "", typ))
        sets[key].append((i, p))
    marked = 0
    for key, ff in sets.items():
        if len(ff) >= a.max:
            continue
        for i, p in ff:
            if wires(p.get("\\Q", "")) & keep:
                continue
            ind = lines[i][:len(lines[i]) - len(lines[i].lstrip())]
            lines[i] = f"{ind}attribute \\archet_csm 1\n" + lines[i]
            marked += 1
    open(a.out, "w").write("\n".join(lines))
    small = sum(1 for f in sets.values() if len(f) < a.max)
    print(f"{len(cells)} flip-flops with reset or enable in {len(sets)} sets; "
          f"{small} sets under {a.max}: {marked} flip-flops marked")


if __name__ == "__main__":
    main()
