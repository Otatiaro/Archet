# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2026 Thomas Legrand
"""Test of the pin-swap path (swaps.py, fpga_pins.py --swaps).

Accepted: a fabricated Cordeau table (pin-swaps 1) with rows for the FPGA (U13) and the MCU (U11), in the real
classes of the sheets, applied to copies of the two pin lists; then the LPF (gen_lpf.py) and, when the KiCad 10 symbol
libraries are found, the circuit netlist (circuit.py) rebuilt from those copies and compared with those of the
unchanged lists. Also accepted: a net with its sheet path, a net on two pins that moves (TDO / SWO wire onto TDI), a
CRLF table, a move onto a free pin.
Refused, one case per check, every pin list left untouched: stale net_before, pin out of Swap_Pins, class other than
the sheet's, move across classes, net in no Swap group, pin of another group, net count changed, unknown reference,
pin rules after the swaps (clock input, bank), MCU pin name unknown to the symbol. The cases that only one check can
catch use a copy of the sheet with edited Swap_Pins, or call swaps.exchange directly.

Needs the prjtrellis database (as fpga_pins.py). Without KiCad (CI) the netlist checks are skipped, the rest runs.
Usage: python test_fpga_pins.py   (exit code 0 when every check passes)
"""
import contextlib
import csv
import io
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


def table(path, rows, eol="\n"):
    """rows: (reference, pin, class, net_before, net_after)."""
    lines = ["# pin-swaps 1", "# board\tarchet.kicad_pcb", "# engine\ttest_fpga_pins.py",
             "reference\tpin\tclass\tnet_before\tnet_after"]
    lines += ["\t".join(map(str, r)) for r in sorted(rows, key=lambda r: (r[0], int(r[1])))]
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write(eol.join(lines) + eol)


def classes_text(classes):
    return "; ".join(f"{k}: " + ", ".join(v) for k, v in classes.items())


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

    numbers, mpat, mcls = swaps.mcu_package()
    fpat, fcls = swaps.part_fields(swaps.FPGA_SHEET, "U13")
    check(mpat == ["BUS_CS*"] and len(mcls.get("GPIO_BUS_CS", [])) == 6, f"U11 on the sheet: Swap {mpat}, "
          f"class GPIO_BUS_CS {mcls.get('GPIO_BUS_CS')}")
    fclass = {int(p): k for k, ps in fcls.items() for p in ps}
    check(set(fclass.values()) == {f"B{b}_33" for b in (0, 1, 2, 3, 6, 7, 8)} and 37 not in fclass,
          f"U13 on the sheet: {len(fpat)} Swap patterns, classes {sorted(fcls)}, clock pin 37 not listed")

    # --- swaps.exchange alone: a free pin, a net in no group (cases no pin of Archet offers) ---
    rows = [{"pin": "1", "class": "K", "net_before": "A", "net_after": ""},
            {"pin": "2", "class": "K", "net_before": "", "net_after": "A"}]
    new, err = swaps.exchange(rows, {"a": "1"}, lambda i: i.upper(), lambda i: 0)
    check(new == {"a": "2"} and not err, "exchange: a grouped net moves onto a free pin of its class")
    new, err = swaps.exchange(rows, {"a": "1"}, lambda i: i.upper(), lambda i: None)
    check(bool(err) and "no swap group" in err[0], "exchange: a net in no group cannot move, even to a free pin")

    with tempfile.TemporaryDirectory() as tmp:
        base, base_mcu = os.path.join(tmp, "base.csv"), os.path.join(tmp, "base-mcu.csv")
        shutil.copy(fpga_pins.CSV, base)
        shutil.copy(swaps.MCU_CSV, base_mcu)
        p, m = pins_of(base), mcu_of(base_mcu)
        num = {n: numbers[swaps.pin_base(r["pin"])] for n, r in m.items()}
        cs = {pin: next(n for n in m if num[n] == pin) for pin in mcls["GPIO_BUS_CS"]}
        tsv = os.path.join(tmp, "archet.swaps.tsv")

        def u13(sig, before, after, cls=None):
            pin = p[sig]
            return ("U13", pin, cls or fclass[pin], before, after)

        def run(rows, sheet=None, mcu=None, eol="\n"):
            """fpga_pins.main on fresh copies; returns (code, fpga csv, mcu csv)."""
            f, fm = os.path.join(tmp, "run.csv"), os.path.join(tmp, "run-mcu.csv")
            shutil.copy(base, f)
            shutil.copy(mcu or base_mcu, fm)
            table(tsv, rows, eol)
            argv = ["--csv", f, "--mcu-csv", fm, "--swaps", tsv] + (["--fpga-sheet", sheet] if sheet else [])
            with contextlib.redirect_stdout(io.StringIO()) as out:
                try:
                    rc = fpga_pins.main(argv)
                except (Exception, SystemExit) as e:        # a crash or an exit is a failure of the case, not a refusal
                    return f"exception {e!r}", f, fm, [f"error: {e!r}"]
            errors = [ln for ln in out.getvalue().splitlines() if ln.startswith("error:")]
            return rc, f, fm, errors

        def refused(rows, what, sheet=None, mcu=None):
            rc, f, fm, errors = run(rows, sheet, mcu)
            ok = rc == 1 and pins_of(f) == p and open(fm).read() == open(mcu or base_mcu).read()
            check(ok, f"{what} ({errors[0][7:] if errors else 'no error'})")

        def sheet_with(edit):
            """Copy of the FPGA sheet whose U13 Swap_Pins is edit(classes)."""
            text = open(swaps.FPGA_SHEET, encoding="utf-8").read()
            old = classes_text(fcls)
            assert old in text
            new = {k: list(v) for k, v in fcls.items()}
            edit(new)
            path = os.path.join(tmp, "core_fpga.kicad_sch")
            with open(path, "w", encoding="utf-8", newline="\n") as f:
                f.write(text.replace(old, classes_text(new)))
            return path

        # --- accepted: FPGA swaps within a group (FMC_AD0 <-> FMC_AD1 named with a sheet path, SHIELD_IO0 <->
        # SHIELD_IO1), the TDO / SWO wire (one net, two pins) and FMC_AD2 listed unchanged; MCU BUS_CS0 <-> BUS_CS3,
        # the four other chip selects listed unchanged ---
        rows = [u13("FMC_AD0", "/Core FMC/FMC_AD0", "/Core FMC/FMC_AD1"),
                u13("FMC_AD1", "/Core FMC/FMC_AD1", "/Core FMC/FMC_AD0"),
                u13("SHIELD_IO0", "SHIELD_IO0", "SHIELD_IO1"), u13("SHIELD_IO1", "SHIELD_IO1", "SHIELD_IO0"),
                u13("TGT_SWO_3V3", "TGT_SWO_3V3", "TGT_SWO_3V3"), u13("TGT_TDO_3V3", "TGT_SWO_3V3", "TGT_SWO_3V3"),
                u13("FMC_AD2", "FMC_AD2", "FMC_AD2")]
        flip = {"BUS_CS0": "BUS_CS3", "BUS_CS3": "BUS_CS0"}
        rows += [("U11", pin, "GPIO_BUS_CS", n, flip.get(n, n)) for pin, n in cs.items()]
        rc, f, fm, errors = run(rows)
        check(rc == 0, f"swap table applied {errors}")
        swapped, swapped_mcu = os.path.join(tmp, "swapped.csv"), os.path.join(tmp, "swapped-mcu.csv")
        shutil.copy(f, swapped)
        shutil.copy(fm, swapped_mcu)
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

        # --- accepted: the TDO / SWO net leaves pin 139 for TDI's pin, TDI takes 139, SWO stays on 140 ---
        rc, f, _, errors = run([u13("TGT_TDO_3V3", "TGT_SWO_3V3", "TGT_TDI_3V3"),
                                u13("TGT_TDI_3V3", "TGT_TDI_3V3", "TGT_SWO_3V3"),
                                u13("TGT_SWO_3V3", "TGT_SWO_3V3", "TGT_SWO_3V3")])
        q = pins_of(f)
        check(rc == 0 and q["TGT_TDO_3V3"] == p["TGT_TDI_3V3"] and q["TGT_TDI_3V3"] == p["TGT_TDO_3V3"]
              and q["TGT_SWO_3V3"] == p["TGT_SWO_3V3"], f"net on two pins moves: TDO <-> TDI, SWO stays {errors}")
        # --- accepted: a CRLF table ---
        rc, f, _, errors = run([u13("FMC_AD0", "FMC_AD0", "FMC_AD1"), u13("FMC_AD1", "FMC_AD1", "FMC_AD0")], eol="\r\n")
        check(rc == 0 and pins_of(f)["FMC_AD0"] == p["FMC_AD1"], f"CRLF table read {errors}")

        # --- refused: one case per check ---
        ad = [u13("FMC_AD0", "FMC_AD0", "FMC_AD1"), u13("FMC_AD1", "FMC_AD1", "FMC_AD0")]
        refused([u13("FMC_AD0", "FMC_AD3", "FMC_AD1"), u13("FMC_AD1", "FMC_AD1", "FMC_AD3")],
                "U13: stale net_before refused")
        refused(ad + [("U13", 37, "B6_33", "SHIELD_IO14", "SHIELD_IO14")], "U13: pin 37 out of Swap_Pins refused")
        refused([u13("FMC_AD0", "FMC_AD0", "FMC_AD1", "ZZ"), u13("FMC_AD1", "FMC_AD1", "FMC_AD0", "ZZ")],
                "U13: class other than the sheet's refused")
        refused([u13("BUZZER", "BUZZER", "LED_LINK"), u13("LED_LINK", "LED_LINK", "BUZZER")],
                "U13: BUZZER (in no Swap group) <-> LED_LINK refused")
        refused([u13("FMC_AD0", "FMC_AD0", "FMC_NE1"), u13("FMC_NE1", "FMC_NE1", "FMC_AD0")],
                "U13: FMC_AD0 onto the pin of FMC_NE1 (other group) refused")
        refused([u13("FMC_AD0", "FMC_AD0", "FMC_AD0"), u13("FMC_AD1", "FMC_AD1", "FMC_AD0")],
                "U13: net count changed (FMC_AD0 on two pins after) refused")
        refused(ad + [("U99", 1, "X", "A", "B")], "unknown reference U99 refused")

        def split_b2(c):                                   # pin of FMC_AD1 alone in a class of its own
            c["B2_33"].remove(str(p["FMC_AD1"]))
            c["B2_33b"] = [str(p["FMC_AD1"])]
        refused([u13("FMC_AD0", "FMC_AD0", "FMC_AD1"), u13("FMC_AD1", "FMC_AD1", "FMC_AD0", "B2_33b")],
                "U13: move across classes refused (sheet with FMC_AD1 in a class of its own)", sheet_with(split_b2))

        def add_37(c):                                     # the PLL input listed: only the pin rules can refuse
            c["B6_33"].append("37")
        refused([u13("SHIELD_IO0", "SHIELD_IO0", "SHIELD_IO14"), ("U13", 37, "B6_33", "SHIELD_IO14", "SHIELD_IO0")],
                "U13: SHIELD_IO14 off its PLL input refused by the pin rules (sheet listing pin 37)", sheet_with(add_37))

        def b1_in_b0(c):                                   # a bank 1 pin in the bank 0 class
            c["B1_33"].remove(str(p["TGT_IO0_3V3"]))
            c["B0_33"].append(str(p["TGT_IO0_3V3"]))
        refused([u13("TGT_TDI_3V3", "TGT_TDI_3V3", "TGT_IO0_3V3"),
                 ("U13", p["TGT_IO0_3V3"], "B0_33", "TGT_IO0_3V3", "TGT_TDI_3V3")],
                "U13: TGT_TDI (bank 0) onto a bank 1 pin refused by the pin rules (sheet mixing the banks)",
                sheet_with(b1_in_b0))

        a, b = sorted(cs, key=int)[:2]
        refused([("U11", a, "GPIO_BUS_CS", cs[b], cs[a]), ("U11", b, "GPIO_BUS_CS", cs[a], cs[b])],
                "U11: stale net_before refused")
        flip_ab = [("U11", a, "GPIO_BUS_CS", cs[a], cs[b]), ("U11", b, "GPIO_BUS_CS", cs[b], cs[a])]
        refused(flip_ab + [("U11", num["ULPI_CK"], "GPIO_BUS_CS", "ULPI_CK", "ULPI_CK")],
                "U11: pin out of Swap_Pins refused")
        refused([("U11", a, "ZZ", cs[a], cs[b]), ("U11", b, "ZZ", cs[b], cs[a])], "U11: class other than the sheet's "
                "refused")
        bad = os.path.join(tmp, "bad-mcu.csv")
        rows_m = swaps.read_mcu(base_mcu)
        rows_m[0]["pin"] = "PZ9"
        swaps.write_mcu(bad, rows_m)
        refused(flip_ab, "U11: CSV pin unknown to the symbol refused", mcu=bad)
        c3 = sorted(cs, key=int)[2]                     # BUS_CS(a) moves, then the count of another net fails
        mixed = [dict(zip(swaps.COLUMNS, map(str, r))) for r in flip_ab + [("U11", c3, "GPIO_BUS_CS", cs[c3], cs[b])]]
        rows_m, _, err = swaps.apply_mcu(mixed, base_mcu)
        check(bool(err) and rows_m == swaps.read_mcu(base_mcu), "apply_mcu: rows returned unchanged on error")

        same = os.path.join(tmp, "same.csv")                  # no table: the pin list is a state, rewritten unchanged
        shutil.copy(base, same)
        with contextlib.redirect_stdout(io.StringIO()):
            rc = fpga_pins.main(["--csv", same])
        check(rc == 0 and open(same).read() == open(base).read(), "pin list kept as is")
        same_mcu = os.path.join(tmp, "same-mcu.csv")
        swaps.write_mcu(same_mcu, swaps.read_mcu(base_mcu))
        check(open(same_mcu, "rb").read() == open(base_mcu, "rb").read(), "MCU pin list rewritten byte for byte")
    print("FAILED" if failures else "all checks passed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
