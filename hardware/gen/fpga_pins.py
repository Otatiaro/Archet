# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2026 Thomas Legrand
"""Pin list of the ECP5 (LFE5U-25F-6TG144) of the Archet probe, written to ../fpga-io-ecp5.csv.

Two things are kept apart:
- the intent, in this file: each signal with its gateware port, group of equivalent pins, bank, clock need,
  direction, pull and drive wishes, destination;
- the assignment (the pin of each signal), a state held by the CSV. A signal already in the CSV keeps its pin: it
  is checked (bank, clock input, reserved pins, duplicates), never moved. Only a signal new to the CSV gets a pin
  proposed. The router may later exchange equivalent pins: its table (<board>.swaps.tsv, format "pin-swaps 1",
  written by Cordeau) is applied to the CSV with --swaps; the schematic and the LPF are then regenerated from it.

Package data: the prjtrellis database of the OSS CAD Suite (iodb.json, TQFP144 column), cross-checked against the
pin table of the U13 symbol (symbols.py, from Lattice FPGA-SC-02033 rev 2.0). The database is found through
TRELLIS_DB (the trellis "database" directory), else OSS_CAD (the suite root), else the suite tools on the PATH.

The board-side pulls are not listed here: gen_lpf.py takes PULLMODE=NONE from hardware/fpga-pulls.csv (written by circuit.py).

Usage: python fpga_pins.py [--csv FILE] [--swaps FILE]
"""
import argparse
import collections
import csv
import json
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
CSV = os.path.normpath(os.path.join(HERE, "..", "fpga-io-ecp5.csv"))
FIELDS = ["signal", "port", "group", "bank", "need", "pin", "function", "dir", "pull", "drive", "to", "note"]
REFERENCE = "U13"                                   # the FPGA on the schematic

# Slave SPI configuration (CFGMDN = 001, FPGA-TN-02039): shared bank 8 pins active at start-up, never reused (rule
# of 2026-12-10). The dedicated pins (CCLK, PROGRAMN, INITN, DONE, CFG_0-2, JTAG) are not IOs and are not in iodb.
RESERVED = {46: ("MISO", "SPI slave configuration: MISO (D1), read back by the MCU"),
            47: ("MOSI", "SPI slave configuration: MOSI (D0), bitstream from the MCU"),
            48: ("SN", "SPI slave configuration: chip select (SN), 4.7 kOhm pull-up"),
            49: ("HOLDN", "SPI slave configuration: HOLDN, pulled high"),
            51: ("DOUT", "DOUT/CSON: drives high from power-up (TN-02039 4.7.2)")}

# Clock inputs of the TQFP144 (prjtrellis function names). "pclk": primary clock network with no PLL, "T" pins only
# for single-ended IO (FPGA-DS-02012 v3.4 p. 94: "For single-ended I/O, use only PCLKT pins as primary CLK pads");
# "gr": GR_PCLK, through general routing (FPGA-TN-02200 v1.4 section 17), as a fallback; "pll": PLL input only, no
# direct access to the primary network (TN-02200 table B.1). PCLKC pins are not single-ended clock inputs.
CLOCK_PINS = {"PCLKT0_0": "pclk", "PCLKT2_0": "pclk", "PCLKT2_1": "pclk", "GR_PCLK2_0": "gr",
              "GR_PCLK2_1": "gr", "LLC_GPLL0T_IN": "pll", "LRC_GPLL0T_IN": "pll"}

# Net carried by the FPGA pin when it is not the signal name: TDO shares the SWO wire of the connector (decision of
# 09/12); FMC_CLK and FPGA_REFCLK cross a 33 Ohm series at the MCU, the FPGA pin is on the _IN net (circuit.py).
SERIES_AT_MCU = ("FMC_CLK", "FPGA_REFCLK")
NET_AT_PIN = {"TGT_TDO_3V3": "TGT_SWO_3V3"} | {n: n + "_IN" for n in SERIES_AT_MCU}

NSH = 26                                            # shield IOs: full HE10 2 x 20 (Thomas, 11/12/2026)

Signal = collections.namedtuple("Signal", "name port group bank need dir to note pull drive")
INTENT = []


def sig(name, port, group, bank, to, d="io", need="", note="", pull="", drive=""):
    INTENT.append(Signal(name, port, group, bank, need, d, to, note, pull, drive))


# Bank 2 (right): 16-bit multiplexed FMC link, FMC_CLK on PCLKT2_0
sig("FMC_CLK", "fmc_clk", "fmc_clk", 2, "PD3", "in", "pclk", "FMC_CLK 50 / 66.7 MHz, PLL 2 for 100 MHz (FMC_PLL)")
for n, port, to, d in (("FMC_NE1", "fmc_ne", "PC7", "in"), ("FMC_NL", "fmc_nl", "PB7", "in"),
                       ("FMC_NOE", "fmc_noe", "PD4", "in"), ("FMC_NWE", "fmc_nwe", "PD5", "in"),
                       ("FMC_NWAIT", "fmc_nwait", "PC6", "out")):
    sig(n, port, "fmc_ctl", 2, to, d)
FMC_AD = ["PD14", "PD15", "PD0", "PD1", "PE7", "PE8", "PC12", "PD2", "PE11", "PE12", "PE13", "PE14", "PE15",
          "PD8", "PD9", "PD10"]                     # MCU pins of hardware/mcu-pins.csv (FMC_DA0-15)
for i in range(12):
    sig(f"FMC_AD{i}", f"fmc_ad[{i}]", "fmc_ad", 2, FMC_AD[i])

# Bank 3 (right, lower): FMC AD12-15, reference clock on the PLL input, MCU link, listeners, handler
sig("FPGA_REFCLK", "refclk", "mcu_clk", 3, "PC9", "in", "pll", "50 MHz from MCO2, PLL 1 input")
for i in range(12, 16):
    sig(f"FMC_AD{i}", f"fmc_ad[{i}]", "fmc_ad", 3, FMC_AD[i])
sig("FPGA_IRQ", "fpga_irq", "mcu_link", 3, "MCU", "out")
sig("PPS", "pps", "mcu_link", 3, "PG8", "in", note="PTP second")
for n, port in (("FIELD_RX", "field_rx"), ("FIELD_TX", "field_tx"), ("RS485_DE", "rs485_de")):
    sig(n, port, "listen", 3, "field bus", "in", note="listen only, timestamped")
for i in range(2):
    sig(f"HANDLER_IN{i}", f"handler_in[{i}]", "handler_in", 3, "J_HANDLER", "in",
        note="optocoupler output, 5-24 V input")
for i in range(3):                                  # 12 mA: ~9.5 mA per optocoupler LED through 220 Ohm
    sig(f"HANDLER_OUT{i}", f"handler_out[{i}]", "handler_out", 3, "J_HANDLER", "out",
        note="optocoupler LED, open-collector output", drive="12")

# Bank 8 (bottom): last handler output, user interface (IOs left by the configuration bank)
sig("HANDLER_OUT3", "handler_out[3]", "handler_out", 8, "J_HANDLER", "out", note="optocoupler LED", drive="12")
# Order: pins 50 (CS1N) and 52 (WRITEN), pulled up during configuration (TN-02039), go to the last two active-low
# LEDs, which that pull keeps dark; BUZZER and GO take D[7:0] pins, with no pull (TN-02039 p. 23), held by resistors.
for n, port, d, note in (("BUZZER", "buzzer", "out", "AO3400A gate, pulled down, PWM"),
                         ("GO_BTN", "go", "in", "GO button, also BOOT0 through R24"),
                         ("LED_LINK", "led_link", "out", "active low, 1 kOhm"),
                         ("LED_SPARE", "led_spare", "out", "active low, 1 kOhm"),
                         ("LED_STATUS", "led_status", "out", "active low, 1 kOhm, PWM; pin pulled up during "
                          "configuration: LED off"),
                         ("LED_PASS", "led_pass", "out", "active low, 1 kOhm; pin pulled up during configuration: "
                          "LED off")):
    sig(n, port, "ui", 8, "front panel", d, note=note)

# Bank 0 (top): target port, fast signals
for n, port, d, note in (("TGT_SWCLK_3V3", "tgt_swclk", "out", "SWCLK / TCK, DDR cell"),
                         ("TGT_SWDIO_3V3", "tgt_swdio", "io", "SWDIO / TMS, DDR cells"),
                         ("TGT_SWDIO_DIR", "tgt_swdio_dir", "out", "SWDIO translator direction"),
                         ("TGT_TDI_3V3", "tgt_tdi", "out", ""),
                         ("TGT_TDO_3V3", "tgt_tdo", "in", "same net as SWO, engine clock"),
                         ("TGT_SWO_3V3", "tgt_swo", "in", "SWO, DDR cell at 137.5 MHz"),
                         ("TGT_OUT_DIR", "tgt_out_dir", "out", "SWCLK / TDI translator direction: releases the port"),
                         ("TGT_UART_TX_3V3", "tgt_uart_tx", "out", ""),
                         ("TGT_UART_RX_3V3", "tgt_uart_rx", "in", ""),
                         ("TGT_UART_DIR", "tgt_uart_dir", "out", "UART TX translator direction")):
    sig(n, port, "target", 0, "J_TARGET", d, note=note)

# Bank 1 (top): target port, slow signals; shield services
for n, port, d, note in (("TGT_IO0_3V3", "tgt_io0", "out", "AO3400A gate"),
                         ("TGT_NRST_3V3", "tgt_nrst", "out", "AO3400A gate"),
                         ("TGT_NRST_IN", "tgt_nrst_in", "in", "nRST read back"),
                         ("TGT_RTCK_3V3", "tgt_rtck", "in", "STDC14 pin 9"),
                         # GNDDetect: either behaviour, chosen by the firmware (decision of Thomas, 12/12/2026)
                         ("TGT_DETECT_N", "tgt_detect_n", "io", "STDC14 pin 11 GNDDetect: low when a target is seated; "
                          "driven low on firmware request, 0.3 V through R192 against R191")):
    sig(n, port, "target_slow", 1, "J_TARGET", d, note=note)
for n, port, d, note, pull in (("SHIELD_UART_TX", "shield_uart_tx", "out", "shield UART, 33 Ohm", ""),
                               # no pull on the board: FPGA pull-up once configured, idle high with no shield
                               ("SHIELD_UART_RX", "shield_uart_rx", "in", "shield UART, 33 Ohm", "up"),
                               ("SHIELD_SDA", "shield_sda", "io", "I2C, open drain", ""),
                               ("SHIELD_SCL", "shield_scl", "io", "I2C, open drain", ""),
                               ("SHIELD_SWCLK", "shield_swclk", "out", "second SWD port, 33 Ohm", ""),
                               ("SHIELD_SWDIO", "shield_swdio", "io", "second SWD port, 33 Ohm", ""),
                               ("SHIELD_RESET_N", "shield_reset_n", "out", "open drain, pulled up on +3V3_OUT", ""),
                               ("SHIELD_PRESENT_N", "shield_present_n", "in", "pulled up, grounded by the shield", "")):
    sig(n, port, "shield_svc", 1, "J_SHIELD_SVC", d, note=note, pull=pull)
# Synchronisation and shield driver enable: bank 1, with the services (same connector J11). SYNC_IN is data
# sampled by clk (rtl/archet_top.v), not a clock: no clock pin needed.
sig("SYNC_IN", "sync_in", "shield_sync", 1, "J_SHIELD_SVC", "in", note="33 Ohm; data sampled by the system clock")
sig("SYNC_OUT", "sync_out", "shield_sync", 1, "J_SHIELD_SVC", "out", note="33 Ohm")
sig("SHIELD_OE_N", "shield_oe_n", "shield_sync", 1, "J_SHIELD_SVC", "out",
    note="active low: external pull-up beats the configuration pull-down (150 uA max)")

# Banks 6 and 7 (left): the 26 shield IOs (decision of Thomas, 11/12/2026: full HE10 2 x 20)
SH6 = 15                                            # shield IOs on bank 6 (full), the rest on bank 7
for i in range(NSH):
    bank = 6 if i < SH6 else 7
    need = "pll" if i == SH6 - 1 else ""            # one shield IO on the bank 6 PLL input (oscilloscope)
    sig(f"SHIELD_IO{i}", f"shield_io[{i}]", f"shield_io_b{bank}", bank, "J_SHIELD_IO", need=need,
        note="33 Ohm series, ESD" + ("; PLL 2 input: shield oscilloscope clock, through the PLL only "
                                     "(TN-02200 table B.1)" if need else ""))


def net_at_pin(signal):
    """Schematic net on the FPGA pin of a signal."""
    return NET_AT_PIN.get(signal, signal)


def trellis_iodb():
    """Path of iodb.json for the LFE5U-25F, from TRELLIS_DB, OSS_CAD or the suite tools on the PATH."""
    roots = []
    if os.environ.get("TRELLIS_DB"):
        roots.append(os.environ["TRELLIS_DB"])
    if os.environ.get("OSS_CAD"):
        roots.append(os.path.join(os.environ["OSS_CAD"], "share", "trellis", "database"))
    for tool in ("ecppack", "nextpnr-ecp5", "yosys"):
        exe = shutil.which(tool)
        if exe:
            roots.append(os.path.join(os.path.dirname(os.path.dirname(exe)), "share", "trellis", "database"))
    for r in roots:
        path = os.path.join(r, "ECP5", "LFE5U-25F", "iodb.json")
        if os.path.exists(path):
            return path
    sys.exit("prjtrellis database not found: set TRELLIS_DB or OSS_CAD, or put the OSS CAD Suite on the PATH")


def package():
    """{bank: [(pin, function)]} of the TQFP144 IOs (prjtrellis), cross-checked with the U13 symbol table."""
    with open(trellis_iodb(), encoding="utf-8") as f:
        d = json.load(f)
    meta = {(m["col"], m["row"], m["pio"]): m for m in d["pio_metadata"]}
    io = collections.defaultdict(list)
    for pin, v in d["packages"]["TQFP144"].items():
        m = meta[(v["col"], v["row"], v["pio"])]
        io[m["bank"]].append((int(pin), m.get("function", "")))
    io = {b: sorted(p) for b, p in io.items()}
    import symbols                                   # pin table of the symbol (Lattice FPGA-SC-02033)
    table = symbols.ecp5_tg144_pins()
    lattice = {p: int(b) for p, (_, b) in table.items() if b != "-"}
    trellis = {p: b for b, ps in io.items() for p, _ in ps}
    if lattice != trellis:
        sys.exit(f"prjtrellis and the symbol table differ: {sorted(set(lattice.items()) ^ set(trellis.items()))}")
    for b, ps in io.items():                         # every clock function of prjtrellis is in the Lattice name
        for p, fn in ps:
            if fn and not set(fn.split("/")) <= set(table[p][0].split("/")):
                sys.exit(f"pin {p}: prjtrellis function {fn} not in the symbol name {table[p][0]}")
    assert sum(len(v) for v in io.values()) == 98, "98 IOs expected on the TQFP144"
    return io


def read_csv(path):
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8") as f:
        return list(csv.DictReader(f))


def assign(io, previous):
    """{signal: pin}: pins of the CSV kept and checked, new signals placed. Returns (pins, errors, notes)."""
    errors, notes = [], []
    names = [s.name for s in INTENT]
    for n in sorted(set(previous) - set(names)):
        notes.append(f"{n} is no longer in the intent: pin {previous[n]} freed")
    got = {}
    for bank in sorted(io):
        pins = [(p, fn) for p, fn in io[bank] if p not in RESERVED]
        fn = dict(pins)
        want = [s for s in INTENT if s.bank == bank]
        for s in want:                               # kept: the CSV is the state
            if s.name in previous:
                p = previous[s.name]
                if p not in fn:
                    errors.append(f"{s.name}: pin {p} is not a free IO of bank {bank}")
                elif s.need and CLOCK_PINS.get(fn[p]) != s.need:
                    errors.append(f"{s.name}: pin {p} ({fn[p] or 'no clock function'}) is not a {s.need} input")
                elif p in got.values():
                    errors.append(f"{s.name}: pin {p} already taken")
                else:
                    got[s.name] = p
        new = [s for s in want if s.name not in previous]
        for s in new:                                # new signals with a clock need: on their clock pins first
            if s.need:
                cand = [p for p, f in pins if p not in got.values() and CLOCK_PINS.get(f) == s.need]
                if not cand:
                    errors.append(f"bank {bank}: no {s.need} pin left for {s.name}")
                    continue
                got[s.name] = cand[0]
                notes.append(f"{s.name}: new, pin {cand[0]}")
        # unused clock pins are given last
        rest = sorted((p for p, f in pins if p not in got.values()), key=lambda p: (fn[p] != "", p))
        for s in new:
            if s.name not in got:
                if not rest:
                    errors.append(f"bank {bank}: no pin left for {s.name}")
                    continue
                got[s.name] = rest.pop(0)
                notes.append(f"{s.name}: new, pin {got[s.name]}")
    dup = [n for n, k in collections.Counter(names).items() if k > 1]
    if dup:
        errors.append(f"duplicate signals: {dup}")
    return got, errors, notes


def apply_swaps(path, pins, groups):
    """Apply a Cordeau pin-swap table (format "pin-swaps 1", docs echange-broches-interface section 2) to
    {signal: pin}. Each listed pin of U13 must carry net_before now; the nets then take the pins of net_after.
    A net only meets a pin of its own bank, held before by a net of its own group, or a free pin."""
    with open(path, encoding="utf-8", newline="") as f:
        lines = f.read().split("\n")
    head = [ln for ln in lines if ln.startswith("#")]
    if not any(ln.split("\t")[0].strip() == "# pin-swaps 1" for ln in head):
        sys.exit(f"{path}: not a 'pin-swaps 1' table")
    body = [ln for ln in lines if ln and not ln.startswith("#")]
    cols = body[0].split("\t")
    rows = [dict(zip(cols, ln.split("\t") + [""] * (len(cols) - len(ln.split("\t"))))) for ln in body[1:]]
    rows = [r for r in rows if r["reference"] == REFERENCE]
    short = lambda n: n.rsplit("/", 1)[-1]                       # noqa: E731  local nets carry their sheet path
    by_pin = collections.defaultdict(list)
    for s, p in pins.items():
        by_pin[p].append(s)
    errors = []
    before, after = {}, {}
    for r in rows:
        p = int(r["pin"])
        now = sorted({net_at_pin(s) for s in by_pin.get(p, [])})
        if [short(r["net_before"])] != (now or [""]):
            errors.append(f"pin {p}: table says {r['net_before'] or 'free'}, CSV has {now or 'free'}")
        before[p], after[p] = short(r["net_before"]), short(r["net_after"])
    if errors:
        return pins, errors
    bank = {s: b for s, b in ((s.name, s.bank) for s in INTENT)}
    new = dict(pins)
    for net in sorted({n for n in after.values() if n} | {n for n in before.values() if n}):
        sigs = sorted((s for s, p in pins.items() if net_at_pin(s) == net and p in before), key=lambda s: pins[s])
        targets = sorted(p for p, n in after.items() if n == net)
        if len(sigs) != len(targets):
            errors.append(f"net {net}: {len(sigs)} listed pins before, {len(targets)} after")
            continue
        stay = [s for s in sigs if pins[s] in targets]
        free = [p for p in targets if p not in {pins[s] for s in stay}]
        for s, p in zip([s for s in sigs if s not in stay], free):
            held = [t for t in by_pin.get(p, []) if t != s]
            if any(groups[t] != groups[s] for t in held):
                errors.append(f"{s}: pin {p} belongs to another group ({', '.join(held)})")
            new[s] = p
    for s, p in new.items():
        if p != pins[s] and p not in before:
            errors.append(f"{s}: pin {p} not listed in the table")
    io = package()
    for s, p in new.items():
        if p != pins[s] and p not in {q for q, _ in io[bank[s]]}:
            errors.append(f"{s}: pin {p} is not in bank {bank[s]}")
    return new, errors


def rows_for(io, got):
    rows = []
    for bank in sorted(io):
        fn = dict(io[bank])
        for s in (s for s in INTENT if s.bank == bank and s.name in got):
            rows.append({"signal": s.name, "port": s.port, "group": s.group, "bank": bank, "need": s.need,
                         "pin": got[s.name], "function": fn[got[s.name]], "dir": s.dir, "pull": s.pull,
                         "drive": s.drive, "to": s.to, "note": s.note})
        spare = sorted(p for p, _ in io[bank] if p not in RESERVED and p not in got.values())
        for i, p in enumerate(spare):
            rows.append({"signal": f"SPARE_{bank}_{i}", "port": "", "group": "spare", "bank": bank, "need": "",
                         "pin": p, "function": fn[p], "dir": "io", "pull": "", "drive": "",
                         "to": "test point, bottom side", "note": ""})
        for p, f in io[bank]:
            if p in RESERVED:
                k, why = RESERVED[p]
                rows.append({"signal": f"CFG_{k}", "port": "", "group": "config", "bank": bank, "need": "fixed",
                             "pin": p, "function": f, "dir": "", "pull": "", "drive": "", "to": "",
                             "note": why + ": never reused"})
    return rows


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--csv", default=CSV, help="pin list to read and write (default: hardware/fpga-io-ecp5.csv)")
    ap.add_argument("--swaps", help="Cordeau pin-swap table (<board>.swaps.tsv) to apply")
    a = ap.parse_args(argv)
    io = package()
    previous = {r["signal"]: int(r["pin"]) for r in read_csv(a.csv) if r["port"]}
    got, errors, notes = assign(io, previous)
    if a.swaps and not errors:
        groups = {s.name: s.group for s in INTENT}
        got, errors = apply_swaps(a.swaps, got, groups)
        moved = sorted(s for s in got if got[s] != previous.get(s))
        if not errors:
            notes.append(f"swaps applied: {len(moved)} signals moved" + (f" ({', '.join(moved)})" if moved else ""))
    for n in notes:
        print(n)
    for bank in sorted(io):
        want = [s for s in INTENT if s.bank == bank]
        free = len([p for p, _ in io[bank] if p not in RESERVED and p not in got.values()])
        print(f"bank {bank}: {len(io[bank])} IOs, {sum(p in RESERVED for p, _ in io[bank])} reserved, "
              f"{len(want)} signals, {free} spare")
    if errors:
        for e in errors:
            print("error:", e)
        return 1
    rows = rows_for(io, got)
    assert len({r["pin"] for r in rows}) == len(rows) == 98
    with open(a.csv, "w", newline="\n", encoding="utf-8") as f:
        w = csv.DictWriter(f, FIELDS, lineterminator="\n")
        w.writeheader()
        w.writerows(rows)
    print(f"{len(INTENT)} signals on 93 usable IOs -> {a.csv}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
