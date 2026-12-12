# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2026 Thomas Legrand
"""Test of the pin-swap path: a fabricated Cordeau table (pin-swaps 1) with rows for the FPGA (U13) and the MCU (U11)
applied by fpga_pins.py to copies of the two pin lists, then the LPF (gen_lpf.py) and, when the KiCad 10 symbol
libraries are found, the circuit netlist (circuit.py) rebuilt from those copies and compared with those of the
unchanged lists. Also: stale tables, a swap across groups and a swap out of the MCU class are refused.

Needs the prjtrellis database (as fpga_pins.py). Without KiCad (CI) the netlist checks are skipped, the rest runs.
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
import swaps  # noqa: E402

LPF = os.path.normpath(os.path.join(HERE, "..", "..", "fpga", "gateware", "port", "ecp5", "gen_lpf.py"))
DUMP = ("import json, sys; sys.path.insert(0, %r); import circuit; "
        "print(json.dumps({r: {str(k): v for k, v in p['pins'].items()} for r, p in circuit.c.by_ref().items()}))")


def kicad_found():
    from kicadgen import kicad
    try:
        return os.path.isdir(kicad.symbol_dir())
    except SystemExit:
        return False


def pins_of(path):
    with open(path, encoding="utf-8") as f:
        return {r["signal"]: int(r["pin"]) for r in csv.DictReader(f)}


def mcu_of(path):
    return {r["net"]: r for r in swaps.read_mcu(path)}


def table(path, rows):
    """rows: (reference, pin, class, net_before, net_after)."""
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write("# pin-swaps 1\n# board\tarchet.kicad_pcb\n# engine\ttest_fpga_pins.py\n")
        f.write("reference\tpin\tclass\tnet_before\tnet_after\n")
        for row in sorted(rows, key=lambda r: (r[0], int(r[1]))):
            f.write("\t".join(map(str, row)) + "\n")


def fpga(rows):
    return [("U13", pin, "Bx", before, after) for pin, before, after in rows]


def netlist(csv_path, mcu_path):
    env = dict(os.environ, ARCHET_FPGA_CSV=csv_path, ARCHET_MCU_CSV=mcu_path)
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

    numbers, patterns, classes = swaps.mcu_package()
    check(patterns == ["BUS_CS*"] and len(classes.get("GPIO_BUS_CS", [])) == 6,
          f"U11 on the sheet: Swap {patterns}, class GPIO_BUS_CS {classes.get('GPIO_BUS_CS')}")
    with tempfile.TemporaryDirectory() as tmp:
        base, base_mcu = os.path.join(tmp, "base.csv"), os.path.join(tmp, "base-mcu.csv")
        shutil.copy(fpga_pins.CSV, base)
        shutil.copy(swaps.MCU_CSV, base_mcu)
        p, m = pins_of(base), mcu_of(base_mcu)
        num = {n: numbers[r["pin"].split("-")[0]] for n, r in m.items()}
        cs = {pin: next(n for n in m if num[n] == pin) for pin in classes["GPIO_BUS_CS"]}
        # FPGA: swaps within a group: FMC_AD0 <-> FMC_AD1 (bank 2), SHIELD_IO0 <-> SHIELD_IO1 (bank 6); the SWO wire
        # (two signals on one net, TDO and SWO) listed unchanged; FMC_AD2 listed unchanged.
        # MCU: BUS_CS0 <-> BUS_CS3, the four other chip selects listed unchanged.
        rows = fpga([(p["FMC_AD0"], "FMC_AD0", "FMC_AD1"), (p["FMC_AD1"], "FMC_AD1", "FMC_AD0"),
                     (p["SHIELD_IO0"], "SHIELD_IO0", "SHIELD_IO1"), (p["SHIELD_IO1"], "SHIELD_IO1", "SHIELD_IO0"),
                     (p["TGT_SWO_3V3"], "TGT_SWO_3V3", "TGT_SWO_3V3"), (p["TGT_TDO_3V3"], "TGT_SWO_3V3", "TGT_SWO_3V3"),
                     (p["FMC_AD2"], "FMC_AD2", "FMC_AD2")])
        flip = {"BUS_CS0": "BUS_CS3", "BUS_CS3": "BUS_CS0"}
        rows += [("U11", pin, "GPIO_BUS_CS", n, flip.get(n, n)) for pin, n in cs.items()]
        swapped, swapped_mcu = os.path.join(tmp, "swapped.csv"), os.path.join(tmp, "swapped-mcu.csv")
        shutil.copy(base, swapped)
        shutil.copy(base_mcu, swapped_mcu)
        tsv = os.path.join(tmp, "archet.swaps.tsv")
        table(tsv, rows)
        check(fpga_pins.main(["--csv", swapped, "--mcu-csv", swapped_mcu, "--swaps", tsv]) == 0, "swap table applied")
        q = pins_of(swapped)
        moved = {s for s in p if p[s] != q.get(s)}
        check(moved == {"FMC_AD0", "FMC_AD1", "SHIELD_IO0", "SHIELD_IO1"}, f"CSV: only the four swapped signals "
              f"moved ({sorted(moved)})")
        check(q["FMC_AD0"] == p["FMC_AD1"] and q["SHIELD_IO1"] == p["SHIELD_IO0"], "CSV: pins exchanged")
        mq = mcu_of(swapped_mcu)
        mmoved = {n for n in m if m[n]["pin"] != mq[n]["pin"]}
        check(mmoved == {"BUS_CS0", "BUS_CS3"}, f"MCU CSV: only BUS_CS0 and BUS_CS3 moved ({sorted(mmoved)})")
        check(mq["BUS_CS0"]["pin"] == m["BUS_CS3"]["pin"] and mq["BUS_CS3"]["pin"] == m["BUS_CS0"]["pin"],
              "MCU CSV: pins exchanged")
        check(all({k: v for k, v in mq[n].items() if k != "pin"} == {k: v for k, v in m[n].items() if k != "pin"}
                  for n in m) and list(mq) == list(m), "MCU CSV: rows, signals and notes kept, only the pin moves")

        if kicad_found():
            n0, n1 = netlist(base, base_mcu), netlist(swapped, swapped_mcu)
            diff = sorted((r, k, n0[r].get(k), n1[r].get(k)) for r in n0 for k in set(n0[r]) | set(n1[r])
                          if n0[r].get(k) != n1[r].get(k))
            want = sorted([("U13", str(p["FMC_AD0"]), "FMC_AD0", "FMC_AD1"),
                           ("U13", str(p["FMC_AD1"]), "FMC_AD1", "FMC_AD0"),
                           ("U13", str(p["SHIELD_IO0"]), "SHIELD_IO0", "SHIELD_IO1"),
                           ("U13", str(p["SHIELD_IO1"]), "SHIELD_IO1", "SHIELD_IO0"),
                           ("U11", num["BUS_CS0"], "BUS_CS0", "BUS_CS3"), ("U11", num["BUS_CS3"], "BUS_CS3", "BUS_CS0")])
            check(diff == want, f"netlist: only the four U13 pins and the two U11 pins change net "
                                f"({len(diff)} differences)")
            check(set(n0) == set(n1), "netlist: same parts")
        else:
            print("skip  netlist checks: KiCad 10 symbol libraries not found")

        l0, l1 = lpf(base, os.path.join(tmp, "base.lpf")), lpf(swapped, os.path.join(tmp, "swapped.lpf"))
        ldiff = sorted(set(l0) ^ set(l1))
        site = lambda port, pin: f'LOCATE COMP "{port}" SITE "{pin}";'      # noqa: E731
        want = sorted([site("fmc_ad[0]", p["FMC_AD0"]), site("fmc_ad[0]", p["FMC_AD1"]),
                       site("fmc_ad[1]", p["FMC_AD1"]), site("fmc_ad[1]", p["FMC_AD0"]),
                       site("shield_io[0]", p["SHIELD_IO0"]), site("shield_io[0]", p["SHIELD_IO1"]),
                       site("shield_io[1]", p["SHIELD_IO1"]), site("shield_io[1]", p["SHIELD_IO0"])])
        check(ldiff == want and len(l0) == len(l1), f"LPF: only the four LOCATE lines change ({len(ldiff)} lines)")

        def refused(rows, what):
            f, fm = os.path.join(tmp, "r.csv"), os.path.join(tmp, "r-mcu.csv")
            shutil.copy(base, f)
            shutil.copy(base_mcu, fm)
            table(tsv, rows)
            rc = fpga_pins.main(["--csv", f, "--mcu-csv", fm, "--swaps", tsv])
            check(rc == 1 and pins_of(f) == p and open(fm).read() == open(base_mcu).read(), what)

        # net_before no longer on that pin
        refused(fpga([(p["FMC_AD0"], "FMC_AD3", "FMC_AD1"), (p["FMC_AD1"], "FMC_AD1", "FMC_AD3")]),
                "stale table refused")
        # FMC_AD0 (fmc_ad) onto the pin of FMC_NE1 (fmc_ctl)
        refused(fpga([(p["FMC_AD0"], "FMC_AD0", "FMC_NE1"), (p["FMC_NE1"], "FMC_NE1", "FMC_AD0")]),
                "swap across groups refused")
        a, b = sorted(cs)[:2]
        refused([("U11", a, "GPIO_BUS_CS", cs[b], cs[a]), ("U11", b, "GPIO_BUS_CS", cs[a], cs[b])],
                "MCU: stale table refused")
        ulpi = num["ULPI_CK"]                                   # BUS_CS0 onto the ULPI clock pin, out of the class
        refused([("U11", a, "GPIO_BUS_CS", cs[a], "ULPI_CK"), ("U11", ulpi, "GPIO_BUS_CS", "ULPI_CK", cs[a])],
                "MCU: swap out of the GPIO_BUS_CS class refused")

        same = os.path.join(tmp, "same.csv")                  # no table: the pin list is a state, rewritten unchanged
        shutil.copy(base, same)
        check(fpga_pins.main(["--csv", same]) == 0 and open(same).read() == open(base).read(), "pin list kept as is")
        same_mcu = os.path.join(tmp, "same-mcu.csv")
        swaps.write_mcu(same_mcu, swaps.read_mcu(base_mcu))
        check(open(same_mcu, "rb").read() == open(base_mcu, "rb").read(), "MCU pin list rewritten byte for byte")
    print("FAILED" if failures else "all checks passed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
