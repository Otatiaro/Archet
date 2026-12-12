# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2026 Thomas Legrand
"""Project symbols for the parts that KiCad does not ship; written to ../kicad/archet.kicad_sym.

Pin numbers and names come from the datasheets cited in each symbol.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "lib"))
from kicadgen.symgen import symbol, symbol_banks, write_library  # noqa: E402

LIB = os.path.join(HERE, "..", "kicad", "archet.kicad_sym")
NICK = "Archet"

# Lattice ECP5U-25 pinout FPGA-SC-02033 rev 2.0 (21/09/2021), TQFP144 column: pin, function[/dual function], bank
# (- for supplies and dedicated pins). 98 IOs, no exposed pad (package drawing FPGA-DS-02053-8.1 section 80).
ECP5_TG144 = """
    1 PL5C 7; 2 PL5D 7; 3 PL5B 7; 4 PL8A 7; 5 PL8C 7; 6 PL8B 7;
    7 PL8D 7; 8 GND -; 9 VCCIO7 -; 10 PL14A 7; 11 PL14C/VREF1_7 7; 12 PL14B 7;
    13 PL14D 7; 14 PL23D/PCLKC7_0 7; 15 GND -; 16 VCCIO6 -; 17 VCCAUX -; 18 PL32B 6;
    19 PL35B/VREF1_6 6; 20 VCC -; 21 GND -; 22 PL35C 6; 23 PL35D 6; 24 PL38A 6;
    25 PL38B 6; 26 PL41C 6; 27 PL41D 6; 28 PL44A 6; 29 VCC -; 30 PL44B 6;
    31 PL44C 6; 32 VSSIO6 -; 33 PL44D 6; 34 PL47A 6; 35 PL47B 6; 36 VCCIO6 -;
    37 PL47C/LLC_GPLL0T_IN 6; 38 VCC -; 39 PB6A/D5/MISO2/IO5 8; 40 PB4A/D7/IO7 8; 41 PB6B/D4/MOSI2/IO4 8; 42 GND -;
    43 VCCIO8 -; 44 PB4B/D6/IO6 8; 45 PB9A/D3/IO3 8; 46 PB11A/D1/MISO/IO1 8; 47 PB11B/D0/MOSI/IO0 8; 48 PB13A/SN/CSN 8;
    49 PB15A/HOLDN/DI/BUSY/CSSPIN/CEN 8; 50 PB13B/CS1N 8; 51 PB15B/DOUT/CSON 8; 52 PB18A/WRITEN 8; 53 VCCAUX -;
    54 CCLK -; 55 INITN -; 56 DONE -; 57 PROGRAMN -; 58 CFG_2 -; 59 CFG_1 -; 60 TDO -;
    61 TDI -; 62 CFG_0 -; 63 TCK -; 64 TMS -; 65 GND -; 66 VCC -;
    67 PR47B 3; 68 PR47D/LRC_GPLL0C_IN 3; 69 PR47C/LRC_GPLL0T_IN 3; 70 VCCIO3 -; 71 PR47A 3; 72 PR44C 3;
    73 PR41D 3; 74 PR41C 3; 75 GND -; 76 PR41B 3; 77 PR41A 3; 78 PR35D 3;
    79 PR35B/VREF1_3 3; 80 PR35C 3; 81 PR35A 3; 82 PR32D 3; 83 VCC -; 84 PR32C 3;
    85 GND -; 86 VCCIO3 -; 87 GND -; 88 PR23D/PCLKC2_0 2; 89 PR23B/PCLKC2_1 2; 90 PR23C/PCLKT2_0 2;
    91 PR23A/PCLKT2_1 2; 92 PR20D 2; 93 PR20B 2; 94 PR20C/GR_PCLK2_0 2; 95 PR20A/GR_PCLK2_1 2; 96 VCCAUX -;
    97 PR14B 2; 98 PR14C/VREF1_2 2; 99 PR14A 2; 100 VCCIO2 -; 101 GND -; 102 PR8D 2;
    103 PR8B 2; 104 PR8C 2; 105 PR8A 2; 106 PR2D 2; 107 PR2C 2; 108 PR2B/S0_IN 2;
    109 NC -; 110 PT67A 1; 111 PT62B 1; 112 PT62A 1; 113 PT60B 1; 114 PT60A 1;
    115 PT58B 1; 116 PT58A 1; 117 PT56B 1; 118 PT56A 1; 119 PT53B 1; 120 PT53A 1;
    121 PT51A 1; 122 VCCIO1 -; 123 GND -; 124 PT42B 1; 125 PT42A 1; 126 PT40B 1;
    127 PT40A 1; 128 PT29A/PCLKT0_0 0; 129 GND -; 130 VCC -; 131 GND -; 132 VCCAUX -;
    133 PT15B 0; 134 PT15A 0; 135 PT13B 0; 136 PT13A 0; 137 VCCIO0 -; 138 GND -;
    139 PT9B 0; 140 PT9A 0; 141 PT6B 0; 142 PT4B 0; 143 PT6A 0; 144 NC -;
"""
# Bank 8 pins used by the slave SPI configuration (TN-02039 table 6.3): drawn on the configuration unit
ECP5_CONFIG_IO = (46, 47, 48, 49, 51)


def ecp5_tg144_pins():
    """{pin: (name, bank)} of the LFE5U-25F TQFP-144 (bank "-" for supplies and dedicated pins): the one ECP5 pin
    table of the project, read by the symbol, circuit.py and fpga_pins.py."""
    pins = {}
    for item in ECP5_TG144.replace("\n", " ").split(";"):
        if item.strip():
            num, name, bank = item.split()
            pins[int(num)] = (name, bank)
    assert sorted(pins) == list(range(1, 145)) and sum(b != "-" for _, b in pins.values()) == 98
    return pins


def ecp5_tg144():
    """LFE5U-25F TQFP-144 in five units: supplies; banks 0 / 1; banks 2 / 3; banks 6 / 7 / 8 (user IOs);
    configuration and JTAG (with the bank 8 slave SPI pins and VCCIO8). Each VCCIO pin sits on top of its bank."""
    pins = ecp5_tg144_pins()

    def io(bank, side, skip=(), start=0):
        sel = [p for p, (_, b) in sorted(pins.items()) if b == str(bank) and p not in skip]
        return [(str(p), pins[p][0], "bidirectional", side, start + k) for k, p in enumerate(sel)]

    def named(name, etype, side, start=0):
        sel = [p for p, (n, _) in sorted(pins.items()) if n == name]
        return [(str(p), name, etype, side, start + k) for k, p in enumerate(sel)]

    def vccio(banks, width):
        # one top slot per VCCIO pin, left bank from the left edge, right bank from the right edge
        out, k = [], 0
        for bank, side in banks:
            for p in sorted(p for p, (n, _) in pins.items() if n == f"VCCIO{bank}"):
                slot = k if side == "L" else width - 2 - k
                out.append((str(p), f"VCCIO{bank}", "power_in", "T", slot))
                k += 1
            k = 0
        return out

    power = (named("VCC", "power_in", "L") + named("VCCAUX", "power_in", "R")
             + named("GND", "power_in", "B") + named("VSSIO6", "power_in", "B", 13)
             + named("NC", "no_connect", "T", 6))
    b01 = io(0, "L") + io(1, "R") + vccio(((0, "L"), (1, "R")), 22)
    b23 = io(2, "L") + io(3, "R") + vccio(((2, "L"), (3, "R")), 22)
    b678 = (io(6, "L") + io(7, "R") + io(8, "R", ECP5_CONFIG_IO, 13)
            + vccio(((6, "L"), (7, "R")), 22))
    # slots spread so that each pulled pin can carry its resistor on the schematic
    cfg = ([(str(p), pins[p][0], "bidirectional", "L", k) for k, p in zip((0, 1, 4, 6, 7), ECP5_CONFIG_IO)]
           + [("54", "CCLK", "input", "L", 10), ("57", "PROGRAMN", "input", "L", 13)]
           + [("55", "INITN", "bidirectional", "R", 0), ("56", "DONE", "bidirectional", "R", 2),
              ("62", "CFG_0", "input", "R", 4), ("59", "CFG_1", "input", "R", 6), ("58", "CFG_2", "input", "R", 7),
              ("61", "TDI", "input", "R", 11), ("64", "TMS", "input", "R", 13), ("60", "TDO", "output", "R", 15),
              ("63", "TCK", "input", "R", 17)]
           + [("43", "VCCIO8", "power_in", "T", 1)])
    units = [(16, 8, power), (22, 18, b01), (22, 20, b23), (22, 22, b678), (22, 19, cfg)]
    assert sum(len(u[2]) for u in units) == 144
    return symbol_banks("LFE5U-25F-6TG144", units, ref="U", footprint="Package_QFP:TQFP-144_20x20mm_P0.5mm",
                        datasheet="https://www.latticesemi.com/Products/FPGAandCPLD/ECP5",
                        description="Lattice ECP5 FPGA, 24k LUT, TQFP-144 20 x 20 mm, 98 IOs; VCC 1.1 V, VCCAUX "
                                    "2.5 V. Units: supplies, banks 0/1, banks 2/3, banks 6/7/8, configuration")

SYMBOLS = [
    # Abracon ARJM11 datasheet (rev. 01-21-20): schematic 104 (100Base-T PoE+), pin layout 7 (10 pins, LEDs).
    # Line-side centre taps: VC2+/VC2- on the data pairs, VC1+/VC1- on the spare pairs (J4/J5, J7/J8).
    # Pin 6 is not connected inside. LED anodes 13 (left) and 11 (right). SH: the two shield tabs.
    symbol("ARJM11D7-104-AB-EW2", [
        ("9", "VC2+", "passive", "R", 0), ("10", "VC2-", "passive", "R", 1),
        ("7", "VC1+", "passive", "R", 2), ("8", "VC1-", "passive", "R", 3),
        ("1", "TD+", "passive", "R", 5), ("2", "TD-", "passive", "R", 6), ("5", "CT", "passive", "R", 7),
        ("3", "RD+", "passive", "R", 8), ("4", "RD-", "passive", "R", 9),
        ("13", "LED_L+", "passive", "R", 11), ("14", "LED_L-", "passive", "R", 12),
        ("11", "LED_R+", "passive", "R", 13), ("12", "LED_R-", "passive", "R", 14),
        ("SH", "SHIELD", "passive", "B", 1), ("6", "NC", "no_connect", "B", 5),
    ], 8, 18, ref="J", datasheet="https://abracon.com/Magnetics/lan/ARJM11.pdf",
        description="RJ45 jack with 100Base-T PoE+ magnetics (600 mA per pair), green/yellow LEDs, tab up"),
    # SDAPO DP5700 datasheet, table 2. Input side (4, 5, 6) isolated from the output side (1, 2, 3), 1500 V.
    symbol("DP5700-12V2A", [
        ("4", "VIN+", "passive", "L", 0), ("5", "TYP2-DET", "open_collector", "L", 2),
        ("6", "VIN-", "passive", "L", 4),
        ("1", "+VDC", "passive", "R", 0), ("3", "ADJ", "passive", "R", 2), ("2", "-VDC", "passive", "R", 4),
    ], 12, 6, ref="U", datasheet="https://www.sdapo.net",
        description="IEEE 802.3af/at PD module, isolated 12 V 2 A output; TYP2-DET: Type 2 PSE detected"),
    # TI TPS63020 datasheet SLVS916I, 5 (DSJ). Inductor between L1 and L2 on top; 15 = exposed pad (PGND).
    symbol("TPS63020", [
        ("10", "VIN", "power_in", "L", 0), ("11", "VIN", "passive", "L", 1), ("1", "VINA", "power_in", "L", 2),
        ("12", "EN", "input", "L", 5), ("13", "PS/SYNC", "input", "L", 6),
        ("8", "L1", "passive", "T", 1), ("9", "L1", "passive", "T", 2),
        ("6", "L2", "passive", "T", 6), ("7", "L2", "passive", "T", 7),
        ("4", "VOUT", "power_out", "R", 0), ("5", "VOUT", "passive", "R", 1), ("3", "FB", "input", "R", 4),
        ("14", "PG", "open_collector", "R", 5),
        ("2", "GND", "power_in", "B", 5), ("15", "PGND", "power_in", "B", 7),
    ], 10, 9, ref="U", footprint="Archet:Texas_DSJ0014A_VSON-14_3x4mm_P0.5mm",
        datasheet="https://www.ti.com/lit/ds/symlink/tps63020.pdf",
        description="Buck-boost converter, 1.8-5.5 V in, 1.2-5.5 V out, 4 A switches, 2.4 MHz, VSON-14 3x4 mm"),
    # Microchip USB3320 datasheet DS00001792F, table 2-1. Pin 12 must not be connected; flag = GND.
    # Cable side and straps on the left, ULPI (link) side on the right, clock and bias at the bottom left.
    symbol("USB3320C-EZK", [
        ("22", "VBUS", "passive", "L", 0), ("18", "DP", "bidirectional", "L", 2),
        ("19", "DM", "bidirectional", "L", 3), ("23", "ID", "input", "L", 5),
        ("17", "CPEN", "output", "L", 10), ("15", "SPK_L", "passive", "L", 12), ("16", "SPK_R", "passive", "L", 13),
        ("26", "REFCLK", "input", "L", 15), ("25", "XO", "passive", "L", 16), ("24", "RBIAS", "passive", "L", 18),
        ("8", "REFSEL0", "input", "L", 6), ("11", "REFSEL1", "input", "L", 7), ("14", "REFSEL2", "input", "L", 8),
        ("1", "CLKOUT", "output", "R", 0), ("31", "DIR", "output", "R", 1), ("2", "NXT", "output", "R", 2),
        ("29", "STP", "input", "R", 3),
        ("3", "DATA0", "bidirectional", "R", 5), ("4", "DATA1", "bidirectional", "R", 6),
        ("5", "DATA2", "bidirectional", "R", 7), ("6", "DATA3", "bidirectional", "R", 8),
        ("7", "DATA4", "bidirectional", "R", 9), ("9", "DATA5", "bidirectional", "R", 10),
        ("10", "DATA6", "bidirectional", "R", 11), ("13", "DATA7", "bidirectional", "R", 12),
        ("27", "RESETB", "input", "R", 14),
        ("21", "VBAT", "power_in", "T", 2), ("20", "VDD33", "passive", "T", 4), ("32", "VDDIO", "power_in", "T", 7),
        ("28", "VDD18", "power_in", "T", 9), ("30", "VDD18", "power_in", "T", 11),
        ("33", "GND", "power_in", "B", 7), ("12", "NC", "no_connect", "B", 12),
    ], 16, 20, ref="U", footprint="Package_DFN_QFN:QFN-32-1EP_5x5mm_P0.5mm_EP3.3x3.3mm",
        datasheet="https://ww1.microchip.com/downloads/aemDocuments/documents/UNG/ProductDocuments/DataSheets/"
                  "USB3320-Data-Sheet-DS00001792.pdf",
        description="USB 2.0 HS ULPI transceiver, external 1.8 V; RESETB low: suspended, ULPI outputs high-Z"),
    # Nexperia 74LVC1G157 datasheet (2023), table 3 (SOT363): 1 I1, 2 GND, 3 I0, 4 Y, 5 VCC, 6 S. S low: Y = I0.
    symbol("74LVC1G157", [
        ("3", "I0", "input", "L", 0), ("1", "I1", "input", "L", 1), ("6", "S", "input", "L", 3),
        ("4", "Y", "output", "R", 1),
        ("5", "VCC", "power_in", "T", 2), ("2", "GND", "power_in", "B", 2),
    ], 6, 4, ref="U", footprint="Package_TO_SOT_SMD:SOT-363_SC-70-6",
        datasheet="https://assets.nexperia.com/documents/data-sheet/74LVC1G157.pdf",
        description="Single 2-input multiplexer, 1.65-5.5 V, 5 V tolerant inputs; S low: Y = I0, S high: Y = I1"),
    # TI TPS2595 datasheet SLVSE57C, 6 (DSG): 1 dVdt, 2 EN/UVLO, 3-4 IN, 5 OUT, 6 FLT (x0/x1/x3), 7 ILM,
    # 8 GND, 9 = exposed pad (GND).
    symbol("TPS2595x1", [
        ("3", "IN", "power_in", "L", 0), ("4", "IN", "passive", "L", 1),
        ("2", "EN/UVLO", "input", "L", 3), ("1", "dVdt", "passive", "L", 5),
        ("5", "OUT", "power_out", "R", 0), ("6", "~{FLT}", "open_collector", "R", 3),
        ("7", "ILM", "passive", "R", 5),
        ("8", "GND", "power_in", "B", 2), ("9", "PAD", "passive", "B", 4),
    ], 8, 8, ref="U", footprint="Archet:Texas_DSG0008A_WSON-8-1EP_2x2mm_P0.5mm_EP0.9x1.6mm",
        datasheet="https://www.ti.com/lit/ds/symlink/tps2595.pdf",
        description="eFuse 2.7-18 V, 34 mΩ, 0.5-4 A limit set by ILM resistor, auto-retry; output clamp "
                    "3.8 V (TPS259521), 5.7 V (TPS259531), 13.7 V (TPS259541)"),
    # TI LM5155 datasheet SNVSB75E, 6 (DSS, WSON-12). 13 = exposed pad, tied to AGND.
    symbol("LM5155", [
        ("1", "BIAS", "power_in", "L", 0), ("12", "UVLO/EN/SYNC", "input", "L", 2),
        ("9", "SS", "passive", "L", 4), ("10", "RT", "passive", "L", 6), ("6", "COMP", "passive", "L", 8),
        ("3", "GATE", "output", "R", 0), ("5", "CS", "input", "R", 2), ("11", "PGOOD", "open_collector", "R", 4),
        ("8", "FB", "input", "R", 6),
        ("2", "VCC", "power_out", "T", 4),
        ("4", "PGND", "power_in", "B", 2), ("7", "AGND", "power_in", "B", 4), ("13", "EP", "passive", "B", 6),
    ], 8, 10, ref="U", footprint="Package_SON:WSON-12-1EP_3x2mm_P0.5mm_EP1x2.65",
        datasheet="https://www.ti.com/lit/ds/symlink/lm5155.pdf",
        description="Non-synchronous boost controller, 2.2-45 V input, peak current mode, 100 kHz-2.2 MHz"),
    # TI TPS2553 datasheet SLVS841, DBV pinout: 1 IN, 2 GND, 3 EN (active high), 4 FAULT, 5 ILIM, 6 OUT.
    symbol("TPS2553", [
        ("1", "IN", "power_in", "L", 0), ("3", "EN", "input", "L", 2),
        ("6", "OUT", "power_out", "R", 0), ("4", "~{FAULT}", "open_collector", "R", 2),
        ("5", "ILIM", "passive", "R", 3),
        ("2", "GND", "power_in", "B", 2),
    ], 8, 5, ref="U", footprint="Package_TO_SOT_SMD:SOT-23-6",
        datasheet="https://www.ti.com/lit/ds/symlink/tps2553.pdf",
        description="Power distribution switch, 2.5-6.5 V, 85 mΩ, 75 mA-1.7 A limit set by resistor, active-high EN"),
    # TI TPS27S100 datasheet SLVSE42B, pin functions (B variant, RRK): 2 GND, 3 EN, 5-8 OUT, 9-12 IN,
    # 14 DIAG_EN, 15 ILIM, 16 IMON; 1, 4, 13 not connected; 17 = thermal pad (GND or floating).
    symbol("TPS27S100B", [
        ("9", "IN", "power_in", "L", 0), ("10", "IN", "passive", "L", 1), ("11", "IN", "passive", "L", 2),
        ("12", "IN", "passive", "L", 3), ("3", "EN", "input", "L", 5), ("14", "DIAG_EN", "input", "L", 6),
        ("5", "OUT", "power_out", "R", 0), ("6", "OUT", "passive", "R", 1), ("7", "OUT", "passive", "R", 2),
        ("8", "OUT", "passive", "R", 3), ("16", "IMON", "passive", "R", 5), ("15", "ILIM", "passive", "R", 6),
        ("2", "GND", "power_in", "B", 1), ("17", "PAD", "passive", "B", 3),
        ("1", "NC", "no_connect", "T", 1), ("4", "NC", "no_connect", "T", 2), ("13", "NC", "no_connect", "T", 3),
    ], 8, 8, ref="U", footprint="Archet:Texas_RRK0016A_WQFN-16-1EP_3.5x4mm_P0.5mm_EP2.05x2.55mm",
        datasheet="https://www.ti.com/lit/ds/symlink/tps27s100.pdf",
        description="High-side switch 3.5-40 V, 80 mΩ, adjustable current limit, current monitor IMON (1/500)"),
    ecp5_tg144(),
]


TABLES = {
    "sym-lib-table": f'(sym_lib_table\n  (version 7)\n  (lib (name "{NICK}")(type "KiCad")'
                     f'(uri "${{KIPRJMOD}}/archet.kicad_sym")(options "")(descr "Archet project symbols"))\n)\n',
    "fp-lib-table": f'(fp_lib_table\n  (version 7)\n  (lib (name "{NICK}")(type "KiCad")'
                    f'(uri "${{KIPRJMOD}}/archet.pretty")(options "")(descr "Archet project footprints"))\n)\n',
}


def write():
    """Writes the symbol library and the project library tables; returns {nickname: path} for Project."""
    write_library(LIB, SYMBOLS)
    kicad = os.path.dirname(LIB)
    os.makedirs(os.path.join(kicad, "archet.pretty"), exist_ok=True)
    for name, text in TABLES.items():
        with open(os.path.join(kicad, name), "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
    return {NICK: LIB}


if __name__ == "__main__":
    print(write())
