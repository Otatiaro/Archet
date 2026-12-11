"""Cells per module of a yosys `stat` report of a design synthesised without flattening
(synth_ecp5 -noflatten), each module counted once per instance, as a table: LUT4, carry cells
(CCU2C, two LUTs each), flip-flops, distributed RAM, block RAM, multipliers.

Usage: python hier_stat.py STAT.txt [TOP]
"""
import re, sys
from collections import defaultdict

CELLS = ("LUT4", "CCU2C", "TRELLIS_FF", "TRELLIS_DPR16X4", "DP16KD", "MULT18X18D", "ALU54B")


def parse(path):
    mods, cur = defaultdict(dict), None
    for line in open(path):
        if line.startswith("==="):
            m = re.match(r"=== (\S+) ===", line)
            cur = m.group(1) if m else None      # "design hierarchy": the end
            if not m:
                break
            continue
        m = re.match(r"\s+(\d+)\s+(\S+)\s*$", line) or re.match(r"\s+(\S+)\s+(\d+)\s*$", line)
        if m and cur:
            a, b = m.groups()
            n, c = (int(a), b) if a.isdigit() else (int(b), a)
            mods[cur][c] = n
    return mods


def flatten(mods, top, mult, acc, path):
    """acc[path] = own cells of the module at path, for every instance below top."""
    own = {c: mods[top].get(c, 0) for c in CELLS}
    acc[path] = (top, own)
    for sub, n in mods[top].items():
        if sub in mods and sub != top:
            for k in range(n):
                flatten(mods, sub, mult, acc, f"{path}/{sub}#{k}" if n > 1 else f"{path}/{sub}")


def main():
    mods = parse(sys.argv[1])
    top = sys.argv[2] if len(sys.argv) > 2 else "archet_top"
    acc = {}
    flatten(mods, top, 1, acc, top)
    # group by module type
    tot = defaultdict(lambda: defaultdict(int))
    for path, (m, own) in acc.items():
        name = re.sub(r"\$paramod\$[0-9a-f]+\\", "", m)
        name = re.sub(r"^\$paramod\\(\w+).*", r"\1", name)
        for c in CELLS:
            tot[name][c] += own[c]
        tot[name]["n"] += 1
    print("module | instances | " + " | ".join(CELLS))
    for name in sorted(tot, key=lambda x: -(tot[x]["LUT4"] + 2 * tot[x]["CCU2C"])):
        print(f"{name} | {tot[name]['n']} | " + " | ".join(str(tot[name][c]) for c in CELLS))
    print("total | | " + " | ".join(str(sum(tot[n][c] for n in tot)) for c in CELLS))


if __name__ == "__main__":
    main()
