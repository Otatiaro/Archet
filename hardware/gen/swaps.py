# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2026 Thomas Legrand
"""Router pin-swap tables (<board>.swaps.tsv, format "pin-swaps 1", written by Cordeau): reading, and the exchange of
nets on the pins of one part, shared by the FPGA (U13, fpga_pins.py -> fpga-io-ecp5.csv) and the MCU (U11 ->
mcu-pins.csv). Pure Python, no KiCad: the MCU pin numbers and its Swap field are read from the committed sheet
hardware/kicad/core_mcu.kicad_sch (the symbol embedded there, the field the router honoured).

Format (Cordeau docs/echange-broches-interface.md section 2): a "# pin-swaps 1" line, "#" lines, then a tab-separated
table reference, pin, class, net_before, net_after; one row per pin of a Swap_Pins class, swapped or not.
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

MCU_REF = "U11"
MCU_CSV = os.path.join(HW, "mcu-pins.csv")
MCU_SHEET = os.path.join(HW, "kicad", "core_mcu.kicad_sch")
MCU_SYM = "MCU_ST_STM32H7:STM32H723ZGTx"


def read(path):
    """{reference: [row]} of a pin-swap table; exits when the format line is missing."""
    with open(path, encoding="utf-8", newline="") as f:
        lines = f.read().split("\n")
    if not any(ln.split("\t")[0].strip() == "# pin-swaps 1" for ln in lines if ln.startswith("#")):
        sys.exit(f"{path}: not a 'pin-swaps 1' table")
    body = [ln for ln in lines if ln and not ln.startswith("#")]
    cols = body[0].split("\t")
    out = collections.defaultdict(list)
    for ln in body[1:]:
        cells = ln.split("\t")
        r = dict(zip(cols, cells + [""] * (len(cols) - len(cells))))
        out[r["reference"]].append(r)
    return out


def short(net):
    """Net name without its sheet path (local nets carry it)."""
    return net.rsplit("/", 1)[-1]


def _key(pin):
    return (0, int(pin), "") if pin.isdigit() else (1, 0, pin)


def exchange(rows, pins, net_of, group_of):
    """Exchanges of one part. pins: {item: pin number (str)}; net_of(item): net on its pin; group_of(item): its swap
    group, None when it never moves. Checks: each listed pin carries net_before now; a net only takes a listed pin of
    the class of its own pin (column class), held before by a net of its own group, or free.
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
        before[p], after[p], cls[p] = short(r["net_before"]), short(r["net_after"]), r.get("class", "")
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


def _prop(node, key):
    for p in find(node, "property"):
        if p[1] == key:
            return p[2]
    return None


def mcu_package(sheet=MCU_SHEET):
    """({pin name: number}, [Swap patterns], {class: [pins]}) of U11, from the committed sheet."""
    tree = parse(open(sheet, encoding="utf-8").read())
    sym = next(s for s in find(first(tree, "lib_symbols"), "symbol") if s[1] == MCU_SYM)
    numbers = {}
    for unit in find(sym, "symbol"):
        for p in find(unit, "pin"):
            numbers.setdefault(first(p, "name")[1].split("(")[0], first(p, "number")[1])
    inst = next(s for s in find(tree, "symbol") if _prop(s, "Reference") == MCU_REF)
    patterns = [p.strip() for p in (_prop(inst, "Swap") or "").split(";") if p.strip()]
    classes = {}
    for entry in (_prop(inst, "Swap_Pins") or "").split(";"):
        if ":" in entry:
            k, v = entry.split(":", 1)
            classes[k.strip()] = [x.strip() for x in v.split(",") if x.strip()]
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
    name = {}                                                  # pin number -> name as written in the CSV
    pins = {}
    for r in rows:
        base = r["pin"].split("-")[0]                          # "PH0-OSC_IN" -> "PH0"
        if base not in numbers:
            return rows, [], [f"{r['pin']}: not a pin of {MCU_SYM}"]
        pins[r["net"]] = numbers[base]
        name[numbers[base]] = r["pin"]
    listed = {p: k for k, ps in classes.items() for p in ps}
    errors = [f"pin {r['pin']}: not in the Swap_Pins of {MCU_REF} on the sheet" for r in table_rows
              if r["pin"] not in listed]
    errors += [f"pin {r['pin']}: class {r['class']} in the table, {listed[r['pin']]} on the sheet" for r in table_rows
               if r["pin"] in listed and r.get("class", "") != listed[r["pin"]]]
    if errors:
        return rows, [], errors

    def group_of(net):
        return next((i for i, pat in enumerate(patterns) if fnmatchcase(net, pat)), None)

    new, errors = exchange(table_rows, pins, lambda n: n, group_of)
    by_num = {v: k for k, v in numbers.items()}
    moved = sorted(n for n in new if new[n] != pins[n])
    if not errors:
        for r in rows:
            p = new[r["net"]]
            if p != pins[r["net"]]:
                r["pin"] = name.get(p, by_num[p])
    return rows, moved, errors
