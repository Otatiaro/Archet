# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2026 Thomas Legrand
"""Router pin-swap tables (<board>.swaps.tsv, format "pin-swaps 1", written by Cordeau): reading, and the exchange of
nets on the pins of one part, shared by the FPGA (U13, fpga_pins.py -> fpga-io-ecp5.csv) and the MCU (U11 ->
mcu-pins.csv). Pure Python, no KiCad: the Swap and Swap_Pins fields of each part, and the MCU pin numbers, are read
from the committed sheets (the fields the router honoured, the symbol embedded there).

Format (Cordeau docs/echange-broches-interface.md section 2): a "# pin-swaps 1" line, "#" lines, then a tab-separated
table reference, pin, class, net_before, net_after; one row per pin of a Swap_Pins class, swapped or not.
Rules (section 1): a net moves only within its Swap group (one group per pattern), only onto a pin of the class of
its own pin, held before by a net of its group or free; a net in no group stays put.
"""
import collections
import csv
import os
import sys
from fnmatch import fnmatchcase

HERE = os.path.dirname(os.path.abspath(__file__))
HW = os.path.normpath(os.path.join(HERE, ".."))
sys.path.insert(0, os.path.join(HW, "lib"))
from kicadgen.sexpr import parse, find, first  # noqa: E402

COLUMNS = ("reference", "pin", "class", "net_before", "net_after")
MCU_REF = "U11"
MCU_CSV = os.path.join(HW, "mcu-pins.csv")
MCU_SHEET = os.path.join(HW, "kicad", "core_mcu.kicad_sch")
MCU_SYM = "MCU_ST_STM32H7:STM32H723ZGTx"                     # also used by circuit.py
FPGA_REF = "U13"
FPGA_SHEET = os.path.join(HW, "kicad", "core_fpga.kicad_sch")


def pin_base(name):
    """Port name of an MCU pin, as the symbol ("PA13(JTMS") or the CSV ("PH0-OSC_IN") writes it: "PA13", "PH0"."""
    return name.split("(")[0].split("-")[0]


def read(path):
    """{reference: [row]} of a pin-swap table (LF or CRLF); exits on a missing format line or column."""
    with open(path, encoding="utf-8", newline="") as f:
        lines = [ln.rstrip("\r") for ln in f.read().split("\n")]
    if not any(ln.split("\t")[0].strip() == "# pin-swaps 1" for ln in lines if ln.startswith("#")):
        sys.exit(f"{path}: not a 'pin-swaps 1' table")
    body = [ln for ln in lines if ln and not ln.startswith("#")]
    cols = body[0].split("\t") if body else []
    missing = [c for c in COLUMNS if c not in cols]
    if missing:
        sys.exit(f"{path}: columns {', '.join(missing)} missing from the header {cols}")
    out = collections.defaultdict(list)
    for ln in body[1:]:
        cells = ln.split("\t")
        r = dict(zip(cols, cells + [""] * (len(cols) - len(cells))))
        out[r["reference"]].append(r)
    return out


def short(net):
    """Net name without its sheet path (local nets carry it: "/Core FMC/FMC_AD0" -> "FMC_AD0")."""
    return net.rsplit("/", 1)[-1]


def _key(pin):
    return (0, int(pin), "") if pin.isdigit() else (1, 0, pin)


def _prop(node, key):
    for p in find(node, "property"):
        if p[1] == key:
            return p[2]
    return None


def _tree(sheet):
    with open(sheet, encoding="utf-8") as f:
        return parse(f.read())


def part_fields(sheet, ref, tree=None):
    """([Swap patterns], {class: [pins]}) of a part on a sheet. Differential pairs (P/N) are not supported: none on
    this board, and they would move as a block."""
    tree = tree or _tree(sheet)
    inst = next((s for s in find(tree, "symbol") if _prop(s, "Reference") == ref and _prop(s, "Swap") is not None),
                None)
    if inst is None:
        sys.exit(f"{sheet}: no {ref} with a Swap field")
    patterns = [p.strip() for p in _prop(inst, "Swap").split(";") if p.strip()]
    classes = {}
    for entry in (_prop(inst, "Swap_Pins") or "").split(";"):
        if ":" in entry:
            k, v = entry.split(":", 1)
            pins = [x.strip() for x in v.split(",") if x.strip()]
            if any("/" in p for p in pins):
                sys.exit(f"{sheet}: {ref} class {k.strip()} lists a differential pair, not supported")
            classes[k.strip()] = pins
    return patterns, classes


def pattern_group(patterns):
    """Group of a net: index of the Swap pattern that matches it, None when none does (the net never moves)."""
    return lambda net: next((i for i, pat in enumerate(patterns) if fnmatchcase(net, pat)), None)


def precheck(rows, ref, classes):
    """The table against the fields of the part on the sheet: every listed pin is in its Swap_Pins, with its class."""
    listed = {p: k for k, ps in classes.items() for p in ps}
    errors = [f"pin {r['pin']}: not in the Swap_Pins of {ref} on the sheet" for r in rows if r["pin"] not in listed]
    errors += [f"pin {r['pin']}: class {r['class'] or 'empty'} in the table, {listed[r['pin']]} on the sheet"
               for r in rows if r["pin"] in listed and r["class"] != listed[r["pin"]]]
    return errors


def exchange(rows, pins, net_of, group_of):
    """Exchanges of one part. pins: {item: pin number (str)}; net_of(item): net on its pin; group_of(item): its swap
    group, None when it never moves. Checks: each listed pin carries net_before now; a net only takes a listed pin of
    the class of its own pin (column class), held before by a net of its own group, or free.
    A free pin is a listed pin that no item holds: its net_before must be empty. On Archet every pin of a Swap_Pins
    class carries a signal (circuit.py leaves spare, clock and configuration pins out), so a pin whose schematic net
    is a named spare (SPARE_*) is never listed; listed anyway, precheck refuses it.
    Returns ({item: pin}, errors)."""
    by_pin = collections.defaultdict(list)
    for it, p in pins.items():
        by_pin[p].append(it)
    errors, before, after, cls = [], {}, {}, {}
    for r in rows:
        p = r["pin"]
        now = sorted({net_of(it) for it in by_pin.get(p, [])})
        if [short(r["net_before"])] != (now or [""]):
            errors.append(f"pin {p}: table says {r['net_before'] or 'free'}, now {now or 'free'}")
        before[p], after[p], cls[p] = short(r["net_before"]), short(r["net_after"]), r["class"]
    if errors:
        return dict(pins), errors
    new = dict(pins)
    for net in sorted((set(after.values()) | set(before.values())) - {""}):
        items = sorted((it for it, p in pins.items() if net_of(it) == net and p in before), key=lambda it: _key(pins[it]))
        targets = sorted((p for p, n in after.items() if n == net), key=_key)
        if len(items) != len(targets):
            errors.append(f"net {net}: {len(items)} listed pins before, {len(targets)} after")
            continue
        stay = [it for it in items if pins[it] in targets]
        free = [p for p in targets if p not in {pins[it] for it in stay}]
        for it, p in zip([it for it in items if it not in stay], free):
            g = group_of(it)
            held = [t for t in by_pin.get(p, []) if t != it]
            if g is None:
                errors.append(f"{it}: in no swap group, cannot leave pin {pins[it]}")
            elif any(group_of(t) != g for t in held):
                errors.append(f"{it}: pin {p} belongs to another group ({', '.join(held)})")
            if cls[p] != cls[pins[it]]:
                errors.append(f"{it}: pin {p} is in class {cls[p] or '?'}, pin {pins[it]} in {cls[pins[it]] or '?'}")
            new[it] = p
    return new, errors


def mcu_package(sheet=MCU_SHEET):
    """({pin name: number}, [Swap patterns], {class: [pins]}) of U11, from the committed sheet."""
    tree = _tree(sheet)
    sym = next(s for s in find(first(tree, "lib_symbols"), "symbol") if s[1] == MCU_SYM)
    numbers = {}
    for unit in find(sym, "symbol"):
        for p in find(unit, "pin"):
            numbers.setdefault(pin_base(first(p, "name")[1]), first(p, "number")[1])
    patterns, classes = part_fields(sheet, MCU_REF, tree)
    return numbers, patterns, classes


def read_mcu(path):
    with open(path, encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f))


def write_mcu(path, rows):
    with open(path, "w", encoding="utf-8", newline="") as f:
        w = csv.DictWriter(f, list(rows[0]), lineterminator="\n")
        w.writeheader()
        w.writerows(rows)


def apply_mcu(table_rows, path=MCU_CSV, sheet=MCU_SHEET):
    """Exchanges of U11 applied to the rows of mcu-pins.csv (each net keeps its row, signal and note; only the pin
    column changes). The groups are the Swap patterns of U11 on the sheet. Returns (rows, moved nets, errors)."""
    numbers, patterns, classes = mcu_package(sheet)
    rows = read_mcu(path)
    name, pins = {}, {}                                        # pin number -> name as written in the CSV
    for r in rows:
        base = pin_base(r["pin"])
        if base not in numbers:
            return rows, [], [f"{r['pin']}: not a pin of {MCU_SYM}"]
        pins[r["net"]] = numbers[base]
        name[numbers[base]] = r["pin"]
    errors = precheck(table_rows, MCU_REF, classes)
    if errors:
        return rows, [], errors
    group = pattern_group(patterns)
    new, errors = exchange(table_rows, pins, lambda n: n, group)
    by_num = {v: k for k, v in numbers.items()}
    moved = sorted(n for n in new if new[n] != pins[n])
    if not errors:
        for r in rows:
            p = new[r["net"]]
            if p != pins[r["net"]]:
                r["pin"] = name.get(p, by_num[p])
    return rows, moved, errors
