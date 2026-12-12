# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2026 Thomas Legrand
"""Test of the pin-swap path: a fabricated Cordeau table (pin-swaps 1) applied by fpga_pins.py to a copy of the pin
list, then the circuit netlist (circuit.py) and the LPF (gen_lpf.py) rebuilt from that copy and compared with those
of the unchanged list. Also: a stale table and a swap across groups are refused.

Needs the prjtrellis database (as fpga_pins.py) and the KiCad 10 symbol libraries (as circuit.py).
Usage: python test_fpga_pins.py   (exit code 0 when every check passes)
"""
import csv
import json
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import fpga_pins  # noqa: E402

LPF = os.path.normpath(os.path.join(HERE, "..", "..", "fpga", "gateware", "port", "ecp5", "gen_lpf.py"))
DUMP = ("import json, sys; sys.path.insert(0, %r); import circuit; "
        "print(json.dumps({r: {str(k): v for k, v in p['pins'].items()} for r, p in circuit.c.by_ref().items()}))")


def pins_of(path):
    with open(path, encoding="utf-8") as f:
        return {r["signal"]: int(r["pin"]) for r in csv.DictReader(f)}


def table(path, rows):
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write("# pin-swaps 1\n# board\tarchet.kicad_pcb\n# engine\ttest_fpga_pins.py\n")
        f.write("reference\tpin\tclass\tnet_before\tnet_after\n")
        for pin, before, after in sorted(rows):
            f.write(f"U13\t{pin}\tBx\t{before}\t{after}\n")


def netlist(csv_path):
    env = dict(os.environ, ARCHET_FPGA_CSV=csv_path)
    out = subprocess.run([sys.executable, "-c", DUMP % HERE], env=env, capture_output=True, text=True, check=True)
    return json.loads(out.stdout)


def lpf(csv_path, out):
    subprocess.run([sys.executable, LPF, "--pins", csv_path, "--out", out], check=True, capture_output=True)
    with open(out, encoding="utf-8") as f:
        return f.read().splitlines()[1:]                    # the header names the source file


def main():
    failures = []

    def check(ok, what):
        print(("ok    " if ok else "FAIL  ") + what)
        if not ok:
            failures.append(what)

    with tempfile.TemporaryDirectory() as tmp:
        base = os.path.join(tmp, "base.csv")
        shutil.copy(fpga_pins.CSV, base)
        p = pins_of(base)
        # swaps within a group: FMC_AD0 <-> FMC_AD1 (bank 2), SHIELD_IO0 <-> SHIELD_IO1 (bank 6); the SWO wire (two
        # signals on one net, TDO and SWO) listed unchanged; FMC_AD2 listed unchanged
        rows = [(p["FMC_AD0"], "FMC_AD0", "FMC_AD1"), (p["FMC_AD1"], "FMC_AD1", "FMC_AD0"),
                (p["SHIELD_IO0"], "SHIELD_IO0", "SHIELD_IO1"), (p["SHIELD_IO1"], "SHIELD_IO1", "SHIELD_IO0"),
                (p["TGT_SWO_3V3"], "TGT_SWO_3V3", "TGT_SWO_3V3"), (p["TGT_TDO_3V3"], "TGT_SWO_3V3", "TGT_SWO_3V3"),
                (p["FMC_AD2"], "FMC_AD2", "FMC_AD2")]
        swapped = os.path.join(tmp, "swapped.csv")
        shutil.copy(base, swapped)
        tsv = os.path.join(tmp, "archet.swaps.tsv")
        table(tsv, rows)
        check(fpga_pins.main(["--csv", swapped, "--swaps", tsv]) == 0, "swap table applied")
        q = pins_of(swapped)
        moved = {s for s in p if p[s] != q.get(s)}
        check(moved == {"FMC_AD0", "FMC_AD1", "SHIELD_IO0", "SHIELD_IO1"}, f"CSV: only the four swapped signals "
              f"moved ({sorted(moved)})")
        check(q["FMC_AD0"] == p["FMC_AD1"] and q["SHIELD_IO1"] == p["SHIELD_IO0"], "CSV: pins exchanged")

        n0, n1 = netlist(base), netlist(swapped)
        diff = sorted((r, k, n0[r].get(k), n1[r].get(k)) for r in n0 for k in set(n0[r]) | set(n1[r])
                      if n0[r].get(k) != n1[r].get(k))
        want = sorted([("U13", str(p["FMC_AD0"]), "FMC_AD0", "FMC_AD1"), ("U13", str(p["FMC_AD1"]), "FMC_AD1", "FMC_AD0"),
                       ("U13", str(p["SHIELD_IO0"]), "SHIELD_IO0", "SHIELD_IO1"),
                       ("U13", str(p["SHIELD_IO1"]), "SHIELD_IO1", "SHIELD_IO0")])
        check(diff == want, f"netlist: only the four U13 pins change net ({len(diff)} differences)")
        check(set(n0) == set(n1), "netlist: same parts")

        l0, l1 = lpf(base, os.path.join(tmp, "base.lpf")), lpf(swapped, os.path.join(tmp, "swapped.lpf"))
        ldiff = sorted(set(l0) ^ set(l1))
        site = lambda port, pin: f'LOCATE COMP "{port}" SITE "{pin}";'      # noqa: E731
        want = sorted([site("fmc_ad[0]", p["FMC_AD0"]), site("fmc_ad[0]", p["FMC_AD1"]),
                       site("fmc_ad[1]", p["FMC_AD1"]), site("fmc_ad[1]", p["FMC_AD0"]),
                       site("shield_io[0]", p["SHIELD_IO0"]), site("shield_io[0]", p["SHIELD_IO1"]),
                       site("shield_io[1]", p["SHIELD_IO1"]), site("shield_io[1]", p["SHIELD_IO0"])])
        check(ldiff == want and len(l0) == len(l1), f"LPF: only the four LOCATE lines change ({len(ldiff)} lines)")

        stale = os.path.join(tmp, "stale.csv")                # net_before no longer on that pin
        shutil.copy(base, stale)
        table(tsv, [(p["FMC_AD0"], "FMC_AD3", "FMC_AD1"), (p["FMC_AD1"], "FMC_AD1", "FMC_AD3")])
        check(fpga_pins.main(["--csv", stale, "--swaps", tsv]) == 1 and pins_of(stale) == p, "stale table refused")
        cross = os.path.join(tmp, "cross.csv")                # FMC_AD0 (fmc_ad) onto the pin of FMC_NE1 (fmc_ctl)
        shutil.copy(base, cross)
        table(tsv, [(p["FMC_AD0"], "FMC_AD0", "FMC_NE1"), (p["FMC_NE1"], "FMC_NE1", "FMC_AD0")])
        check(fpga_pins.main(["--csv", cross, "--swaps", tsv]) == 1 and pins_of(cross) == p, "swap across groups refused")
        same = os.path.join(tmp, "same.csv")                  # no table: the pin list is a state, rewritten unchanged
        shutil.copy(base, same)
        check(fpga_pins.main(["--csv", same]) == 0 and open(same).read() == open(base).read(), "pin list kept as is")
    print("FAILED" if failures else "all checks passed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
