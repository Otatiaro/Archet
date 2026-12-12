# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2026 Thomas Legrand
"""Archet probe schematic: draws circuit.py sheet by sheet, then checks ERC and netlist.

Usage: python schematic.py   (KiCad 10 required; writes ../kicad/archet.kicad_sch and its sheets)
"""
import csv
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.join(HERE, "..", "lib")]
from circuit import c, fpga_io, FPGA_DECOUPLING, VCCIO_PINS, RESCUE, BUS_CS_MCU  # noqa: E402
from circuit import SHIELD_IOS, SVC_SERIES, SVC_DIRECT, SHIELD_ESD, JTAG_EXTRA, SERIES_AT_MCU  # noqa: E402
import symbols  # noqa: E402
import footprints  # noqa: E402
from kicadgen.schematic import Project  # noqa: E402
from kicadgen.check import check  # noqa: E402

KICAD = os.path.join(HERE, "..", "kicad")

# ERC kinds tolerated while some sheets are still missing: none since all sheets are drawn.
PENDING_ERC = ()
# VCAP1 and VCAP2 are both LDO outputs ("power output"): ST ties them, each with its 2.2 µF (NUCLEO-H723ZG, AN5419).
WAIVED_ERC = (("pin_to_pin", "VCAP"),)


def vpart(s, ref, x, y_top, label_dx=2.54):
    """Two-pin vertical part (R, C) hanging from (x, y_top): pin 1 there, pin 2 7.62 mm below."""
    y = y_top + 3.81
    s.place(ref, x, y, ref_at=(x + label_dx, y - 1.27), val_at=(x + label_dx, y + 1.27))


def esd_to_lines(s, d, lines):
    """Dual TVS standing across two horizontal lines {net: y}: each line pin joined to its line when the symbol
    is longer than the gap."""
    for pin in ("1", "2"):
        x, y = s.P(d, pin)
        net = s.prj.parts[d]["pins"][pin]
        if abs(y - lines[net]) > 0.01:
            s.w(net, (x, y), (x, lines[net]))


def usb_esd(s, u, x, y):
    """TPD4E05U06 on the D+/D- lines, reached by labels (flow-through: one net per channel), channels 3-4 free."""
    s.place(u, x, y, ref_at=(x + 6.35, y + 12.7), val_at=(x + 6.35, y + 15.24))
    for pin in ("1", "2"):
        px, py = s.P(u, pin)
        net = s.prj.parts[u]["pins"][pin]
        s.w(net, (px, py), (px - 5.08, py))
        s.glabel(net, px - 5.08, py, 180, "bidirectional", "esd")    # the lines are global nets on this sheet
    s.rail("GND", *s.P(u, "3"))
    s.text("D+/D- ESD (TPD4E05U06, flow-through at the connector)", x - 25.4, y - 12.7)


def sense(s, rt, rb, cf, net, out, x, yr):
    """100k / 10k divider hanging from the horizontal net at (x, yr), output label to the right."""
    s.w(net, (x, yr), (x, yr + 2.54))
    vpart(s, rt, x, yr + 2.54)
    vpart(s, rb, x, yr + 15.24)
    ym = yr + 12.7
    s.w(out, s.P(rt, 2), s.P(rb, 1))
    s.rail("GND", *s.P(rb, 2))
    s.w(out, (x, ym), (x + 10.16, ym), (x + 17.78, ym))
    vpart(s, cf, x + 10.16, ym)
    s.rail("GND", *s.P(cf, 2))
    s.glabel(out, x + 17.78, ym, 0, "output")


def ideal_diode(s, n, src, q, u, cap, cin, fx, yr, xbus, x0, out="VSYS_OR"):
    """N-MOS on the row line (source left, drain right, gate down), MX74700T below it."""
    s.place(q, fx, yr + 2.54, rot=270, mirror="x", ref_at=(fx + 2.54, yr - 6.35), val_at=(fx + 2.54, yr - 3.81))
    ly = yr + 25.4
    s.place(u, fx, ly, ref_at=(fx + 10.16, ly + 3.81), val_at=(fx + 10.16, ly + 6.35))
    s.w(f"GATE{n}", s.P(q, 4), s.P(u, 5))
    xa, ya = s.P(u, 6)
    s.w(src, (xa, ya), (xa, yr))
    xk, yk = s.P(u, 4)
    s.w(out, (xk, yk), (xk, yr))
    s.w(out, s.P(q, 5), (xbus, yr))
    s.rail("GND", *s.P(u, 2))
    # charge pump capacitor VCAP-ANODE, EN to ANODE (always on)
    xv, yv = s.P(u, 1)
    xc = fx - 25.4
    s.place(cap, xc, yv - 3.81, ref_at=(xc + 2.54, yv - 5.08), val_at=(xc + 2.54, yv - 2.54))
    s.w(f"VCAP{n}", (xv, yv), s.P(cap, 2))
    s.w(src, s.P(cap, 1), (xc, yr))
    xe, ye = s.P(u, 3)
    s.w(src, (xe, ye), (xc - 7.62, ye), (xc - 7.62, yr))
    # input decoupling, ahead of the controller
    if cin:
        xi = fx - 48.26
        s.w(src, (xi, yr), (xi, yr + 2.54))
        vpart(s, cin, xi, yr + 2.54)
        s.rail("GND", *s.P(cin, 2))
    s.w(src, (x0, yr), s.P(q, 1))


def oring(prj):
    s = prj.sheet("Sources", "sources.kicad_sch", "Source OR-ing into VSYS: VIN_EXT, USB-C VBUS, PoE 12 V")
    s.text("SOURCE OR-ING", 20.32, 17.78, 2.54, True)
    s.text("Highest voltage wins, no control logic: VIN_EXT 24 V > PD 15-20 V > PoE 12 V > USB 5 V (J2 or J5).\n"
           "Each source enters through an MX74700T ideal diode: no back-feeding of a host, a PoE module or a supply.\n"
           "The firmware identifies the active source from the ADC inputs and U43, and derives the power budget.",
           20.32, 25.4)
    fx, xbus = 203.2, 254.0
    rows = (63.5, 134.62, 205.74)

    # --- row 1: VIN_EXT, terminal block or shield connector, fuse, TVS ---
    yr = rows[0]
    s.place("J1", 30.48, yr, mirror="y", ref_at=(22.86, yr - 3.81), val_at=(22.86, yr + 6.35))
    jx, jy = s.P("J1", 2)
    s.w("GND", (jx, jy), (jx + 2.54, jy))
    s.rail("GND", jx + 2.54, jy, drop=5.08)
    s.w("GND", (jx + 2.54, jy + 5.08), (jx + 7.62, jy + 5.08))
    s.power("PWR_FLAG", jx + 7.62, jy + 5.08, 0)
    s.place("F1", 63.5, yr, rot=90, ref_at=(60.96, yr - 5.08), val_at=(60.96, yr - 2.54))
    s.w("VIN_EXT", s.P("J1", 1), s.P("F1", 1))
    s.w("VIN_EXT", (48.26, yr), (48.26, yr - 7.62))
    s.glabel("VIN_EXT", 48.26, yr - 7.62, 90, "input")
    xt = 76.2
    s.w("VIN_EXT_P", s.P("F1", 2), (xt + 30.48, yr))
    s.w("VIN_EXT_P", (xt, yr), (xt, yr + 2.54))
    # a rotated symbol flips the justification: these texts end at x
    s.place("D1", xt, yr + 6.35, rot=90, ref_at=(xt - 2.54, yr + 5.08), val_at=(xt - 2.54, yr + 7.62))
    s.rail("GND", *s.P("D1", 1))
    s.w("VIN_EXT_P", (88.9, yr), (88.9, yr - 7.62))
    s.glabel("VIN_EXT_P", 88.9, yr - 7.62, 90, "output")
    s.text("From the shield (J_SHIELD_SVC 33-34)\nor the terminal block J1", 20.32, yr + 12.7)
    s.power("PWR_FLAG", 96.52, yr, 0)
    sense(s, "R1", "R2", "C9", "VIN_EXT_P", "VIN_EXT_SENSE", 106.68, yr)
    ideal_diode(s, 1, "VIN_EXT_P", "Q1", "U1", "C1", "C2", fx, yr, xbus, 106.68)

    # --- rows 2 and 3: USB-C VBUS after the PD sink switch, PoE module output ---
    for yr, src, refs, d in ((rows[1], "VBUS_USB", ("R3", "R4", "C10", "Q2", "U2", "C3", "C4"), 2),
                             (rows[2], "POE_12V", ("R5", "R6", "C11", "Q3", "U3", "C5", "C6"), 3)):
        s.glabel(src, 88.9, yr, 180, "input")
        s.w(src, (88.9, yr), (106.68, yr))
        s.power("PWR_FLAG", 96.52, yr, 0)
        rt, rb, cf, q, u, cap, cin = refs
        sense(s, rt, rb, cf, src, f"{src}_SENSE", 106.68, yr)
        ideal_diode(s, d, src, q, u, cap, cin, fx, yr, xbus, 106.68)
    s.text("From the USB-C PD sheet\n(STUSB4500 sink switch)", 66.04, rows[1] - 10.16)
    s.text("From the PoE module\n(DP5700, isolated 12 V)", 66.04, rows[2] - 10.16)

    # --- VSYS_OR bus, shunt, VSYS ---
    s.w("VSYS_OR", (xbus, rows[0]), (xbus, rows[2]))
    y = rows[1] - 20.32
    xs, xB = xbus + 48.26, xbus + 58.42
    s.w("VSYS_OR", (xbus, y), (xs - 3.81, y))
    s.power("PWR_FLAG", xbus + 7.62, y, 0)
    for i, ref in enumerate(("C7", "C8")):
        x = xbus + 15.24 + 15.24 * i
        s.w("VSYS_OR", (x, y), (x, y + 2.54))
        vpart(s, ref, x, y + 2.54)
        s.rail("GND", *s.P(ref, 2))
    s.place("R126", xs, y, rot=90, ref_at=(xs - 2.54, y - 3.81), val_at=(xs + 2.54, y - 3.81))
    s.w("VSYS", s.P("R126", 2), (xbus + 93.98, y))
    s.glabel("VSYS", xbus + 93.98, y, 0, "output")
    s.power("PWR_FLAG", xbus + 63.5, y, 0)
    s.w("VSYS_OR", (xbus, rows[2]), (xbus, rows[2] + 12.7))
    s.glabel("VSYS_OR", xbus, rows[2] + 12.7, 270, "bidirectional")
    s.text("From the USB HS sheet\n(ideal diode 5, J5)", xbus + 2.54, rows[2] + 20.32)
    ina_monitor(s, "U43", "C126", "VSYS_OR", "VSYS", xB + 20.32, y + 63.5, xB, y,
                "Address 0x41 (A1 = GND, A0 = VS)", raw_global=True)
    s.text("VSYS: 4.5-24 V, to the +5V buck (LMR33630) and the VIN_BUS boost (LM5155).\n"
           "U43 reads everything drawn from the active source.", xbus + 2.54, y - 15.24)
    s.text("ADC dividers 100k / 10k: 24 V -> 2.18 V; the TVS clamp (38.9 V) gives 3.54 V\n"
           "through 100 kΩ, 35 µA into the pin protection. Inputs: PF12, PF13, PF14. VSYS: U43.",
           xbus + 30.48, rows[2] + 25.4)


def usbc(prj):
    s = prj.sheet("USB-C", "usbc.kicad_sch", "USB-C PD port (J2): STUSB4500 sink, VBUS switch, USB FS, ESD")
    s.text("USB-C PD PORT (J2)", 20.32, 17.78, 2.54, True)
    s.text("The STUSB4500 negotiates the highest PDO stored in its NVM, then closes Q4 (VBUS_EN_SNK low).\n"
           "Dead battery mode: with the probe unpowered, CCxDB presents Rd so that the source turns VBUS on.",
           20.32, 25.4)
    yp = 50.8                     # VBUS power row
    ux, uy = 139.7, 106.68        # STUSB4500
    jx, jy = 40.64, uy + 12.7     # connector
    fx = 203.2                    # sink switch

    # --- connector: shield and ground at the bottom ---
    s.place("J2", jx, jy, ref_at=(jx - 7.62, jy - 26.67), val_at=(jx - 7.62, jy - 24.13))
    s.rail("GND", *s.P("J2", "A1"))
    s.rail("GND", *s.P("J2", "SH"))

    # --- VBUS row: connector -> TVS, bulk, VDD, sense resistor -> P-MOS -> VBUS_USB ---
    xv = jx + 17.78
    vx, vy = s.P("J2", "A4")
    s.w("VBUS_CONN", (vx, vy), (xv, vy), (xv, yp))
    s.place("Q4", fx, yp + 2.54, rot=270, mirror="x", ref_at=(fx + 2.54, yp - 6.35), val_at=(fx + 2.54, yp - 3.81))
    s.w("VBUS_CONN", (xv, yp), s.P("Q4", 1))
    s.power("PWR_FLAG", xv + 7.62, yp, 0)
    s.w("VBUS_CONN", (xv, yp), (xv, yp - 7.62))
    s.glabel("VBUS_CONN", xv, yp - 7.62, 90, "output")
    xt = 76.2
    s.w("VBUS_CONN", (xt, yp), (xt, yp + 2.54))
    s.place("D2", xt, yp + 6.35, rot=90, ref_at=(xt - 2.54, yp + 5.08), val_at=(xt - 2.54, yp + 7.62))
    s.rail("GND", *s.P("D2", 1))
    xc = 116.84
    s.w("VBUS_CONN", (xc, yp), (xc, yp + 2.54))
    vpart(s, "C13", xc, yp + 2.54)
    s.rail("GND", *s.P("C13", 2))
    s.place("U4", ux, uy, ref_at=(ux + 5.08, uy + 25.4), val_at=(ux + 5.08, uy + 27.94))
    s.w("VBUS_CONN", s.P("U4", 24), (s.P("U4", 24)[0], yp))
    xq, yq = s.P("Q4", 5)
    s.w("VBUS_USB", (xq, yq), (fx + 30.48, yp))
    s.glabel("VBUS_USB", fx + 30.48, yp, 0, "output")
    s.text("To the Sources sheet\n(ideal diode 2)", fx + 15.24, yp - 10.16)

    # gate: 100k to the source, 10k to VBUS_EN_SNK
    gx, gy = s.P("Q4", 4)
    yg = gy + 5.08
    xr = fx - 12.7
    s.w("VBUS_CONN", (xr, yp), (xr, yp + 2.54))
    vpart(s, "R10", xr, yp + 2.54, label_dx=-7.62)
    s.w("VBUS_GATE", s.P("R10", 2), (xr, yg), (gx, yg), (gx, gy))
    xc4 = xr - 17.78                                   # C134 across R10: slow turn-on, Vgs held on hot plug
    s.w("VBUS_CONN", (xc4, yp), (xc4, yp + 2.54))
    vpart(s, "C134", xc4, yp + 2.54, label_dx=-7.62)
    s.w("VBUS_GATE", s.P("C134", 2), (xc4, yg), (xr, yg))
    s.w("VBUS_GATE", (gx, yg), (gx, yg + 2.54))
    vpart(s, "R11", gx, yg + 2.54)
    # C141 + R181: gate-drain (Miller) soft start, the drain side to the right of Q4
    xm = fx + 17.78
    s.w("VBUS_USB", (xm, yp), (xm, yp + 2.54))
    vpart(s, "C141", xm, yp + 2.54)
    xm2 = fx + 10.16
    s.place("R181", xm2, yg, rot=270, ref_at=(xm2, yg - 5.08), val_at=(xm2, yg - 2.54))
    s.w("VBUS_MILLER", s.P("C141", 2), (xm, yg), s.P("R181", 1))
    s.w("VBUS_GATE", s.P("R181", 2), (gx, yg))
    ex, ey = s.P("U4", 16)
    s.w("VBUS_EN_N", s.P("R11", 2), (gx, ey), (ex, ey))

    # --- STUSB4500 supplies, top ---
    x22, y22 = s.P("U4", 22)
    s.w("+3V3", (x22, y22), (x22, uy - 35.56), (ux + 48.26, uy - 35.56))
    s.power("+3V3", ux + 48.26, uy - 35.56, 270)        # pointing right: the C134 / R10 gate wire runs above
    vpart(s, "C16", ux + 43.18, uy - 35.56)
    s.rail("GND", *s.P("C16", 2))
    for pin, net, ref, yh, xcap in ((21, "PD_1V2", "C14", uy - 30.48, ux + 30.48),
                                    (23, "PD_2V7", "C15", uy - 25.4, ux + 17.78)):
        px, py = s.P("U4", pin)
        s.w(net, (px, py), (px, yh), (xcap, yh))
        vpart(s, ref, xcap, yh)
        s.rail("GND", *s.P(ref, 2))
    s.rail("GND", *s.P("U4", 10))

    # --- CC lines: CC1 rises, CC2 runs low; the ESD pair sits between them ---
    px = ux - 15.24
    c1x, c1y = s.P("J2", "A5")
    xcc = jx + 22.86
    ycc1 = uy - 10.16
    s.w("CC1", (c1x, c1y), (xcc, c1y), (xcc, ycc1), s.P("U4", 1))
    s.w("CC1", (px - 5.08, ycc1), (px - 5.08, uy - 12.7), s.P("U4", 2))
    c2x, c2y = s.P("J2", "B5")
    xb = px - 33.02
    s.w("CC2", (c2x, c2y), (xb, c2y), (xb, uy - 5.08), s.P("U4", 4))
    s.w("CC2", (xb, uy - 2.54), s.P("U4", 5))
    s.label("CC2", c2x + 5.08, c2y, 0)
    xe = 76.2
    s.place("D3", xe, (ycc1 + c2y) / 2, rot=90, ref_at=(xe - 2.54, uy - 3.81), val_at=(xe - 2.54, uy - 1.27))
    esd_to_lines(s, "D3", {"CC1": ycc1, "CC2": c2y})
    ax, ay = s.P("D3", 3)
    s.w("GND", (ax, ay), (ax + 2.54, ay))
    s.rail("GND", ax + 2.54, ay)

    # --- STUSB4500 left side: RESET and address to ground, discharge resistor, I2C ---
    rx, ry = s.P("U4", 6)
    s.w("GND", (rx, ry), (px - 12.7, ry))
    s.rail("GND", px - 12.7, ry)
    xr9 = px - 13.97
    s.place("R9", xr9, uy + 2.54, rot=90, ref_at=(xr9 - 2.54, uy), val_at=(xr9 + 2.54, uy))
    s.w("PD_DISCH", s.P("R9", 2), s.P("U4", 18))
    s.label("PD_DISCH", s.P("R9", 2)[0] + 1.27, s.P("R9", 2)[1], 0)
    s.glabel("VBUS_CONN", *s.P("R9", 1), 180, "input")
    for pin, net, shape in ((7, "SYS_SCL", "input"), (8, "SYS_SDA", "bidirectional"), (19, "PD_ALERT", "output")):
        lx, ly = s.P("U4", pin)
        s.w(net, (lx, ly), (lx - 2.54, ly))
        s.glabel(net, lx - 2.54, ly, 180, shape)
    a0x, a0y = s.P("U4", 12)
    a1x, a1y = s.P("U4", 13)
    s.w("GND", (a0x, a0y), (px - 5.08, a0y), (px - 5.08, a1y))
    s.w("GND", (a1x, a1y), (px - 5.08, a1y))
    s.rail("GND", px - 5.08, a1y)

    # --- D+ / D-: down under the controller, through the ESD array, to the ULPI sheet ---
    yl = uy + 33.02
    xu = 101.6
    m1, m2 = s.P("J2", "A7"), s.P("J2", "B7")
    s.w("USB_FS_DM", m1, (xv, m1[1]), (xv, m2[1]))
    s.w("USB_FS_DM", m2, (xv, m2[1]), (jx + 25.4, m2[1]), (jx + 25.4, yl), (xu, yl))
    p1, p2 = s.P("J2", "A6"), s.P("J2", "B6")
    s.w("USB_FS_DP", p1, (xv, p1[1]), (xv, yl + 2.54), (xu, yl + 2.54))
    s.w("USB_FS_DP", p2, (xv, p2[1]))
    usb_esd(s, "U5", xu + 12.7, yl + 22.86)
    # D- runs above D+: R22 stands above its line (GND on top), R23 hangs below
    for oy, net, ref, xr, up in ((yl, "USB_FS_DM", "R22", ux + 25.4, True), (yl + 2.54, "USB_FS_DP", "R23", ux + 20.32, False)):
        s.w(net, (xu, oy), (ux + 38.1, oy))
        s.glabel(net, ux + 38.1, oy, 0, "bidirectional")
        if up:
            vpart(s, ref, xr, oy - 7.62)
            rx, ry = s.P(ref, 1)
            s.w("GND", (rx, ry), (rx, ry - 2.54))
            s.rail("GND", rx, ry - 2.54, up=True)
        else:
            s.w(net, (xr, oy), (xr, oy + 2.54))
            vpart(s, ref, xr, oy + 2.54)
            s.rail("GND", *s.P(ref, 2))
    s.text("To the MCU internal FS PHY (PA11 / PA12):\nROM DFU only. R22/R23: known level with J2 open.",
           ux + 38.1, yl - 15.24)
    s.text("SYS_SCL / SYS_SDA: I2C4, pull-ups R63/R64 on the\ntarget supply sheet. PD_ALERT: PC13, MCU pull-up.",
           20.32, uy + 50.8)


def usbc_hs(prj):
    s = prj.sheet("USB-C HS", "usbc_hs.kicad_sch", "USB-C HS port (J5): 5 V sink, soft start, ideal diode")
    s.text("USB-C HS PORT (J5)", 20.32, 17.78, 2.54, True)
    s.text("USB 2.0 HS to the USB3320C, 5 V only (Rd on both CC lines, no PD): a PC port, Type-A cable or Type-C.\n"
           "Q11 soft start limits the attach inrush (USB 2.0: 10 µF / 50 µC) against ~90 µF on VSYS, then ideal diode 5.",
           20.32, 25.4)
    yp = 50.8
    jx, jy = 40.64, 119.38
    fx, fx2, xbus = 152.4, 233.68, 284.48

    s.place("J5", jx, jy, ref_at=(jx - 7.62, jy - 26.67), val_at=(jx - 7.62, jy - 24.13))
    s.rail("GND", *s.P("J5", "A1"))
    s.rail("GND", *s.P("J5", "SH"))

    # --- VBUS row: connector -> TVS, bulk -> Q11 soft start -> ideal diode 5 -> VSYS_OR ---
    xv = jx + 17.78
    vx, vy = s.P("J5", "A4")
    s.w("VBUS_HS_CONN", (vx, vy), (xv, vy), (xv, yp))
    s.place("Q11", fx, yp + 2.54, rot=270, mirror="x", ref_at=(fx + 2.54, yp - 6.35), val_at=(fx + 2.54, yp - 3.81))
    s.w("VBUS_HS_CONN", (xv, yp), s.P("Q11", 1))
    s.power("PWR_FLAG", xv + 7.62, yp, 0)
    s.w("VBUS_HS_CONN", (xv, yp), (xv - 20.32, yp))
    s.glabel("VBUS_HS_CONN", xv - 20.32, yp, 180, "output")
    s.text("To the USB3320C VBUS\n(R30, ULPI sheet)", xv - 38.1, yp - 7.62)
    xt = 76.2
    s.w("VBUS_HS_CONN", (xt, yp), (xt, yp + 2.54))
    s.place("D7", xt, yp + 6.35, rot=90, ref_at=(xt - 2.54, yp + 5.08), val_at=(xt - 2.54, yp + 7.62))
    s.rail("GND", *s.P("D7", 1))
    xc = 96.52
    s.w("VBUS_HS_CONN", (xc, yp), (xc, yp + 2.54))
    vpart(s, "C138", xc, yp + 2.54)
    s.rail("GND", *s.P("C138", 2))

    # gate: R179 + C136 to the source, R180 to GND, C137 to the drain (Miller ramp)
    gx, gy = s.P("Q11", 4)
    yg = gy + 5.08
    xr = fx - 12.7
    s.w("VBUS_HS_CONN", (xr, yp), (xr, yp + 2.54))
    vpart(s, "R179", xr, yp + 2.54)
    s.w("HS_GATE", s.P("R179", 2), (xr, yg), (gx, yg), (gx, gy))
    xc4 = xr - 17.78
    s.w("VBUS_HS_CONN", (xc4, yp), (xc4, yp + 2.54))
    vpart(s, "C136", xc4, yp + 2.54)
    s.w("HS_GATE", s.P("C136", 2), (xc4, yg), (xr, yg))
    s.label("HS_GATE", xr + 1.27, yg, 0)
    xd = fx + 15.24
    xq, yq = s.P("Q11", 5)
    s.w("VBUS_HS", (xq, yq), (fx2 - 48.26, yp))
    s.w("VBUS_HS", (xd, yp), (xd, yp + 2.54))
    vpart(s, "C137", xd, yp + 2.54)
    s.w("HS_GATE", s.P("C137", 2), (xd, yg), (gx, yg))
    xg2 = gx + 7.62
    vpart(s, "R180", xg2, yg)
    s.rail("GND", *s.P("R180", 2))
    xk = gx - 6.35                                     # D21: re-arms the soft start when VBUS falls
    s.place("D21", xk, yg + 3.81, rot=270, ref_at=(xk + 2.54, yg + 2.54), val_at=(xk + 2.54, yg + 5.08))
    s.w("HS_GATE", s.P("D21", 1), (xk, yg))
    s.rail("GND", *s.P("D21", 2))
    s.power("PWR_FLAG", fx2 - 53.34, yp, 0)
    ideal_diode(s, 5, "VBUS_HS", "Q12", "U53", "C139", "C140", fx2, yp, xbus, fx2 - 48.26)
    s.glabel("VSYS_OR", xbus, yp, 0, "bidirectional")
    s.text("To the Sources sheet\n(VSYS_OR bus)", xbus - 12.7, yp - 10.16)

    # --- CC lines: Rd to GND on each, ESD, then averaged by R7 / R8 into the PA6 ADC input ---
    c1x, c1y = s.P("J5", "A5")
    xcc = jx + 22.86
    ycc1 = jy - 22.86
    xn = 127.0
    s.w("CC1_HS", (c1x, c1y), (xcc, c1y), (xcc, ycc1), (xn - 16.51, ycc1))
    c2x, c2y = s.P("J5", "B5")
    s.w("CC2_HS", (c2x, c2y), (xn - 16.51, c2y))
    s.label("CC2_HS", c2x + 5.08, c2y, 0)
    s.label("CC1_HS", xcc + 1.27, ycc1, 0)
    xe = 76.2
    s.place("D20", xe, (ycc1 + c2y) / 2, rot=90, ref_at=(xe - 2.54, ycc1 + 6.35), val_at=(xe - 2.54, ycc1 + 8.89))
    esd_to_lines(s, "D20", {"CC1_HS": ycc1, "CC2_HS": c2y})
    ax, ay = s.P("D20", 3)
    s.w("GND", (ax, ay), (ax + 2.54, ay))
    s.rail("GND", ax + 2.54, ay)
    xd5 = 93.98
    vpart(s, "R25", xd5, ycc1 - 7.62, label_dx=-7.62)   # above CC1: GND on top
    rx, ry = s.P("R25", 1)
    s.w("GND", (rx, ry), (rx, ry - 2.54))
    s.rail("GND", rx, ry - 2.54, up=True)
    vpart(s, "R176", xd5, c2y)
    s.rail("GND", *s.P("R176", 2))
    for ref, y in (("R7", ycc1), ("R8", c2y)):
        s.place(ref, xn - 12.7, y, rot=90, ref_at=(xn - 12.7, y - 4.57), val_at=(xn - 12.7, y + 2.54))
        s.w("CC_HS_SENSE", s.P(ref, 2), (xn, y))
    s.w("CC_HS_SENSE", (xn, ycc1), (xn, c2y + 2.54))
    vpart(s, "C12", xn, c2y + 2.54)
    s.rail("GND", *s.P("C12", 2))
    ym = (ycc1 + c2y) / 2
    s.w("CC_HS_SENSE", (xn, ym), (xn + 15.24, ym))
    s.glabel("CC_HS_SENSE", xn + 15.24, ym, 0, "output")
    s.text("PA6 (ADC1_INP3) reads 0.51 x vRd of the active CC:\n"
           "< 0.34 V default USB, 0.34-0.63 V 1.5 A, > 0.63 V 3 A.\n"
           "Rd seen by the source: 5.1k // 200k = 4.98 kΩ.", xn + 17.78, ym + 5.08)

    # --- D+ / D-: through U12 to the USB3320C ---
    yl = jy + 20.32
    xu = 101.6
    m1, m2 = s.P("J5", "A7"), s.P("J5", "B7")
    s.w("USB_DM", m1, (xv, m1[1]), (xv, m2[1]))
    s.w("USB_DM", m2, (xv, m2[1]), (jx + 25.4, m2[1]), (jx + 25.4, yl), (xu + 38.1, yl))
    p1, p2 = s.P("J5", "A6"), s.P("J5", "B6")
    s.w("USB_DP", p1, (xv, p1[1]), (xv, yl + 2.54), (xu + 38.1, yl + 2.54))
    s.w("USB_DP", p2, (xv, p2[1]))
    for oy, net in ((yl, "USB_DM"), (yl + 2.54, "USB_DP")):
        s.glabel(net, xu + 38.1, oy, 0, "bidirectional")
    usb_esd(s, "U12", xu, yl + 22.86)
    s.text("To the USB3320C\n(ULPI sheet)", xu + 38.1, yl - 7.62)


def poe(prj):
    s = prj.sheet("PoE", "poe.kicad_sch", "PoE+ input: RJ45 magnetics, polarity bridges, isolated 12 V PD module")
    s.text("POE+ INPUT", 20.32, 17.78, 2.54, True)
    s.text("Modes A and B: one bridge on the data pair centre taps, one on the spare pairs.\n"
           "The DP5700 signs as a class 4 PD and delivers an isolated 12 V; the primary side (POE_VP / POE_VN)\n"
           "never touches GND. TYP2-DET crosses the barrier through an opto: POE_AT_N low = 25.5 W budget.",
           20.32, 25.4)
    yp, yn, yb = 53.34, 93.98, 66.04          # POE_VP bus, POE_VN bus, bridge AC row
    s.place("J3", 38.1, 101.6, ref_at=(30.48, 72.39), val_at=(30.48, 74.93))
    s.rail("GND", *s.P("J3", "SH"))

    # --- bridges: AC left / right, + up to POE_VP, - down to POE_VN; the lower J3 pin feeds the right AC pin ---
    for ref, x, top, low in (("D4", 76.2, 9, 10), ("D5", 114.3, 7, 8)):
        s.place(ref, x, yb, rot=90, ref_at=(x - 5.08, yb - 8.89), val_at=(x - 5.08, yb - 6.35))
        tx, ty = s.P("J3", top)
        lx, ly = s.P(ref, 2)
        net2 = s.prj.parts[ref]["pins"]["2"]
        s.w(net2, (tx, ty), (lx - 5.08, ty), (lx - 5.08, ly), (lx, ly))
        bx, by = s.P("J3", low)
        rx, ry = s.P(ref, 1)
        net1 = s.prj.parts[ref]["pins"]["1"]
        s.w(net1, (bx, by), (rx + 5.08, by), (rx + 5.08, ry), (rx, ry))
        # named at the jack: the automatic label would land on a crossing and short the nets
        s.label(net2, tx + 2.54, ty, 0)
        s.label(net1, bx + 2.54, by, 0)
        px, py = s.P(ref, 3)
        s.w("POE_VP", (px, py), (px, yp))
        nx, ny = s.P(ref, 4)
        s.w("POE_VN", (nx, ny), (nx, yn))

    # --- TVS across the primary, then the module ---
    ux, uy = 177.8, 68.58
    s.place("U6", ux, uy, ref_at=(ux - 5.08, uy - 12.7), val_at=(ux - 5.08, uy - 10.16))
    xv = 152.4
    vx, vy = s.P("U6", 4)
    s.w("POE_VP", (76.2, yp), (xv, yp), (xv, vy), (vx, vy))
    s.label("POE_VP", 81.28, yp, 0)
    nx, ny = s.P("U6", 6)
    s.w("POE_VN", (76.2, yn), (xv, yn), (xv, ny), (nx, ny))
    s.label("POE_VN", 81.28, yn, 0)
    xt = 139.7
    s.place("D6", xt, 74.93, rot=270, ref_at=(xt + 2.54, 73.66), val_at=(xt + 2.54, 76.2))
    s.w("POE_VP", (xt, yp), s.P("D6", 1))
    s.w("POE_VN", s.P("D6", 2), (xt, yn))
    tx, ty = s.P("U6", 5)
    s.w("POE_TYP2", (tx, ty), (tx - 2.54, ty))
    s.label("POE_TYP2", tx - 2.54, ty, 180)

    # --- isolated 12 V output: bulk, ceramic, minimum load ---
    ox, oy = s.P("U6", 1)
    xo = ox + 50.8
    s.w("POE_12V", (ox, oy), (xo, oy))
    s.glabel("POE_12V", xo, oy, 0, "output")
    s.text("To the Sources sheet\n(ideal diode 3)", xo - 15.24, oy - 10.16)
    for i, ref in enumerate(("C17", "C18", "R14")):
        x = ox + 15.24 * (i + 1)
        s.w("POE_12V", (x, oy), (x, oy + 2.54))
        vpart(s, ref, x, oy + 2.54)
        s.rail("GND", *s.P(ref, 2))
    s.rail("GND", *s.P("U6", 2))

    # --- Type 2 detection across the barrier ---
    ox7, oy7 = 177.8, 116.84
    s.place("U7", ox7, oy7, ref_at=(ox7 - 2.54, oy7 - 7.62), val_at=(ox7, oy7 + 12.7))
    ax, ay = s.P("U7", 1)
    s.place("R12", ax - 20.32, ay, rot=90, ref_at=(ax - 20.32, ay - 6.35), val_at=(ax - 20.32, ay - 3.81))
    s.w("POE_OPTO_A", s.P("R12", 2), (ax, ay))
    s.label("POE_OPTO_A", s.P("R12", 2)[0] + 1.27, ay, 0)
    r1x, r1y = s.P("R12", 1)
    s.w("POE_VP", (r1x, r1y), (r1x - 7.62, r1y))
    s.label("POE_VP", r1x - 7.62, r1y, 180, tag="opto")
    kx, ky = s.P("U7", 2)
    s.w("POE_TYP2", (kx, ky), (kx - 20.32, ky))
    s.label("POE_TYP2", kx - 20.32, ky, 180, tag="opto")
    cx, cy = s.P("U7", 4)
    xa = cx + 30.48
    s.w("POE_AT_N", (cx, cy), (xa, cy))
    s.glabel("POE_AT_N", xa, cy, 0, "output")
    vpart(s, "R13", cx + 12.7, cy - 7.62)
    s.rail("+3V3", *s.P("R13", 1))
    s.rail("GND", *s.P("U7", 3))
    s.text("To PG4 (MCU)", xa - 10.16, cy - 5.08)

    # --- Ethernet side of the magnetics, to the PHY sheet ---
    for pin, net in ((1, "ETH_TXP"), (2, "ETH_TXN"), (5, "ETH_CT"), (3, "ETH_RXP"), (4, "ETH_RXN"),
                     (13, "ETH_LEDL_A"), (14, "GND"), (11, "ETH_LEDR_A"), (12, "GND")):
        ex, ey = s.P("J3", pin)
        if net == "GND":    # LED cathodes, joined right of the anode labels
            s.w(net, (ex, ey), (ex + 20.32, ey))
            continue
        s.w(net, (ex, ey), (ex + 5.08, ey))
        s.glabel(net, ex + 5.08, ey, 0, "passive")
    kx = s.P("J3", 14)[0] + 20.32
    s.w("GND", (kx, s.P("J3", 14)[1]), (kx, s.P("J3", 12)[1]))
    s.rail("GND", kx, s.P("J3", 12)[1])
    s.text("To the LAN8742A (PHY sheet).\nLEDs: left green, right yellow;\nanodes driven by the PHY.", 20.32, 139.7)


def buck5(prj):
    s = prj.sheet("+5V", "buck5.kicad_sch", "+5V rail: LMR33630 synchronous buck from VSYS")
    s.text("+5V BUCK", 20.32, 17.78, 2.54, True)
    s.text("VSYS 4.5-24 V -> +5V 3 A (15 W). On a 5 V USB port the converter runs in dropout (~98 % duty):\n"
           "+5V ~ 4.8 V, enough for the TLV62569 bucks; the firmware keeps 5V_OUT off.\n"
           "Layout: C21 and C19/C20 against VIN and the PGND pad, short SW node, FB divider away from L1.",
           20.32, 25.4)
    ux, uy = 127.0, 66.04
    yi, yo = uy - 5.08, uy - 2.54             # VSYS input row (VIN pin), +5V output row (SW pin level)
    s.place("U8", ux, uy, ref_at=(ux - 5.08, uy - 13.97), val_at=(ux - 5.08, uy - 11.43))
    x0 = 40.64
    s.glabel("VSYS", x0, yi, 180, "input")
    s.text("From the Sources sheet", x0 - 12.7, yi - 7.62)
    s.w("VSYS", (x0, yi), s.P("U8", 2))
    for i, ref in enumerate(("C19", "C20", "C21")):
        x = ux - 76.2 + 15.24 * i
        s.w("VSYS", (x, yi), (x, yi + 2.54))
        vpart(s, ref, x, yi + 2.54)
        s.rail("GND", *s.P(ref, 2))
    ex, ey = s.P("U8", 3)
    s.w("VSYS", (ex, ey), (ex - 5.08, ey), (ex - 5.08, yi))
    vx, vy = s.P("U8", 6)
    xc = ux - 30.48
    s.w("BUCK5_VCC", (vx, vy), (xc, vy), (xc, vy + 2.54))
    vpart(s, "C22", xc, vy + 2.54)
    s.rail("GND", *s.P("C22", 2))
    s.rail("GND", *s.P("U8", 1))

    # --- bootstrap and switch node ---
    bx, by = s.P("U8", 7)
    xb = ux + 38.1
    s.w("BUCK5_BOOT", (bx, by), (bx + 5.08, by), (bx + 5.08, uy - 17.78), (xb, uy - 17.78))
    vpart(s, "C23", xb, uy - 17.78)
    sx, sy = s.P("U8", 8)
    s.w("BUCK5_SW", (sx, sy), (xb, sy), s.P("C23", 2))
    s.place("L1", xb + 10.16, yo, rot=90, ref_at=(xb + 10.16, yo - 5.08), val_at=(xb + 10.16, yo - 2.54))
    s.w("BUCK5_SW", (xb, yo), s.P("L1", 1))

    # --- output: ceramics, feedback divider, rail ---
    lx, ly = s.P("L1", 2)
    xe = ux + 121.92
    s.w("+5V", (lx, ly), (xe, yo))
    s.rail("+5V", xe, yo)
    s.power("PWR_FLAG", xe - 5.08, yo, 0)
    xf = lx + 5.08
    s.w("+5V", (xf, yo), (xf, yo + 2.54))
    vpart(s, "R15", xf, yo + 2.54)
    vpart(s, "R16", xf, yo + 10.16)
    s.rail("GND", *s.P("R16", 2))
    fx, fy = s.P("U8", 5)
    s.w("BUCK5_FB", (fx, fy), (fx + 5.08, fy), (fx + 5.08, yo + 10.16), s.P("R15", 2))
    # R273 470 kΩ across R15: 8.2 kΩ // 470 kΩ = 8.06 kΩ
    s.w("+5V", (xf + 10.16, yo), (xf + 10.16, yo + 2.54))
    vpart(s, "R273", xf + 10.16, yo + 2.54)
    s.w("BUCK5_FB", s.P("R273", 2), s.P("R15", 2))
    for i, ref in enumerate(("C24", "C25", "C26")):
        x = xf + 22.86 + 17.78 * i                  # past R15 // R273
        s.w("+5V", (x, yo), (x, yo + 2.54))
        vpart(s, ref, x, yo + 2.54)
        s.rail("GND", *s.P(ref, 2))
    s.text("To the TLV62569 bucks, the 5V_OUT eFuse,\nthe ULPI PHY and the target supply", xe - 25.4, yo - 15.24)


def boost(prj):
    s = prj.sheet("VIN_BUS", "boost.kicad_sch", "VIN_BUS: LM5155 24.5 V boost from VSYS, or VIN_EXT")
    s.text("VIN_BUS BOOST", 20.32, 17.78, 2.54, True)
    s.text("VIN_BUS = the higher of the boost (24.5 V) and VIN_EXT through U52/Q10. With VIN_EXT present, Q9 holds UVLO\n"
           "low: a 12 V VIN_EXT is passed through, never boosted. On USB or PoE the firmware enables the boost\n"
           "(BOOST_EN) within the source budget. Values simulated in hardware/sim/boost.py.\n"
           "Layout: C119/C120, Q8, R116 and D17 in one tight loop on the PGND side; CS and FB tracks away from SW.",
           20.32, 25.4)
    yp = 63.5                                  # power row
    ux, uy = 147.32, 127.0                     # LM5155
    s.place("U42", ux, uy, ref_at=(ux + 5.08, uy - 17.78), val_at=(ux + 5.08, uy - 15.24))

    # --- VSYS input row: ceramics, BIAS, inductor ---
    s.glabel("VSYS", 30.48, yp, 180, "input")
    s.text("From the Sources sheet", 17.78, yp - 7.62)
    xl = ux + 30.48
    s.place("L5", xl, yp, rot=90, ref_at=(xl, yp - 5.08), val_at=(xl, yp - 2.54))
    s.w("VSYS", (30.48, yp), s.P("L5", 1))
    for ref, x in (("C119", 45.72), ("C120", 58.42), ("C118", ux - 25.4)):
        s.w("VSYS", (x, yp), (x, yp + 2.54))
        vpart(s, ref, x, yp + 2.54)
        s.rail("GND", *s.P(ref, 2))
    bx, by = s.P("U42", 1)
    s.w("VSYS", (bx, by), (ux - 15.24, by), (ux - 15.24, yp))

    # --- switch node: Q8 drain, D17 anode ---
    xq = ux + 66.04
    cx, cy = s.P("U42", 5)
    s.place("Q8", xq, cy - 15.24, ref_at=(xq + 5.08, cy - 17.78), val_at=(xq + 5.08, cy - 15.24))
    dx, dy = s.P("Q8", 5)
    xd = dx + 15.24
    s.place("D17", xd, yp, rot=180, ref_at=(xd, yp - 5.08), val_at=(xd, yp - 2.54))
    s.w("BOOST_SW", s.P("L5", 2), (dx, yp), s.P("D17", 2))
    s.w("BOOST_SW", (dx, yp), (dx, dy))
    s.label("BOOST_SW", dx - 10.16, yp, 0)
    gx, gy = s.P("U42", 3)
    qx, qy = s.P("Q8", 4)
    xm = ux + 25.4
    s.w("BOOST_GATE", (gx, gy), (xm, gy), (xm, qy), (qx, qy))
    s.label("BOOST_GATE", gx + 2.54, gy, 0)

    # --- current sense: R116 under the source, slope resistor and filter back to CS ---
    sx, sy = s.P("Q8", 1)
    s.w("BOOST_ISNS", (sx, sy), (sx, cy))
    vpart(s, "R116", sx, cy)
    s.rail("GND", *s.P("R116", 2))
    s.place("R117", sx - 10.16, cy, rot=270, ref_at=(sx - 10.16, cy - 5.08), val_at=(sx - 10.16, cy - 2.54))
    s.place("R118", sx - 30.48, cy, rot=270, ref_at=(sx - 30.48, cy - 5.08), val_at=(sx - 30.48, cy - 2.54))
    s.w("BOOST_ISNS", (sx, cy), s.P("R117", 1))
    s.w("BOOST_CSF", s.P("R117", 2), s.P("R118", 1))
    s.w("BOOST_CS", s.P("R118", 2), (cx, cy))
    vpart(s, "C113", cx + 12.7, cy)
    s.rail("GND", *s.P("C113", 2))
    fx, fy = s.P("U42", 8)
    s.w("BOOST_FB", (fx, fy), (fx + 5.08, fy), (fx + 5.08, uy + 20.32))
    s.label("BOOST_FB", fx + 5.08, uy + 20.32, 0)
    s.rail("GND", *s.P("U42", 4))
    s.rail("GND", *s.P("U42", 7))
    s.rail("GND", *s.P("U42", 13))

    # --- VCC regulator capacitor, on top ---
    vx, vy = s.P("U42", 2)
    yv = uy - 27.94
    s.w("BOOST_VCC", (vx, vy), (vx, yv), (ux - 7.62, yv))
    vpart(s, "C117", ux - 7.62, yv)
    s.rail("GND", *s.P("C117", 2))
    s.label("BOOST_VCC", vx, yv, 0)

    # --- left pins: the lowest pin takes the nearest column, so no wire crosses a hanging part ---
    px, py = s.P("U42", 6)
    s.w("BOOST_COMP", (px, py), (ux - 33.02, py))
    vpart(s, "C115", ux - 20.32, py)
    s.rail("GND", *s.P("C115", 2))
    vpart(s, "R119", ux - 33.02, py)
    s.w("BOOST_CZ", s.P("R119", 2), (ux - 33.02, py + 10.16))
    vpart(s, "C114", ux - 33.02, py + 10.16)
    s.rail("GND", *s.P("C114", 2))
    for pin, net, ref, x in ((10, "BOOST_RT", "R113", ux - 45.72), (9, "BOOST_SS", "C116", ux - 58.42)):
        px, py = s.P("U42", pin)
        s.w(net, (px, py), (x, py))
        vpart(s, ref, x, py)
        s.rail("GND", *s.P(ref, 2))

    # --- enable: BOOST_EN divider, overridden by Q9 when VIN_EXT is present ---
    px, py = s.P("U42", 12)
    xu = ux - 71.12
    s.w("BOOST_UVLO", (px, py), (xu - 21.59, py))
    s.label("BOOST_UVLO", xu + 2.54, py, 0)
    vpart(s, "R121", xu, py)
    s.rail("GND", *s.P("R121", 2))
    xr = xu - 25.4
    s.place("R120", xr, py, rot=90, ref_at=(xr, py - 5.08), val_at=(xr, py - 2.54))
    s.w("BOOST_EN", s.P("R120", 1), (xr - 12.7, py))
    s.glabel("BOOST_EN", xr - 12.7, py, 180, "input")
    s.text("From PE6", xr - 22.86, py - 5.08)
    yq9 = py + 22.86
    s.place("Q9", xu - 12.7, yq9, ref_at=(xu - 8.89, yq9 + 6.35), val_at=(xu - 8.89, yq9 + 8.89))
    ddx, ddy = s.P("Q9", 3)
    s.w("BOOST_UVLO", (ddx, ddy), (ddx, py))
    s.rail("GND", *s.P("Q9", 2))
    ggx, ggy = s.P("Q9", 1)
    xg = ggx - 12.7
    s.w("BOOST_INH", (ggx, ggy), (xg, ggy), (xg, ggy + 2.54))
    vpart(s, "R123", xg, ggy + 2.54)
    s.rail("GND", *s.P("R123", 2))
    s.place("R122", xg - 10.16, ggy, rot=90, ref_at=(xg - 10.16, ggy - 5.08), val_at=(xg - 10.16, ggy - 2.54))
    s.w("BOOST_INH", s.P("R122", 2), (xg, ggy))
    s.w("VIN_EXT_P", s.P("R122", 1), (xg - 22.86, ggy))
    s.glabel("VIN_EXT_P", xg - 22.86, ggy, 180, "input")
    s.text("BOOST_EN low or high-Z: off.\nVIN_EXT >= 10.8 V: gate >= 3.4 V, off.", xr - 22.86, yq9 + 17.78)

    # --- VIN_BUS row: output ceramics, VIN_EXT path, feedback, ADC divider ---
    kx, ky = s.P("D17", 1)
    xe = kx + 149.86
    s.w("VIN_BUS", (kx, yp), (xe, yp))
    s.glabel("VIN_BUS", xe, yp, 0, "output")
    s.text("To the local bus switches\n(TPS27S100B x 2)", xe - 20.32, yp - 12.7)
    s.power("PWR_FLAG", kx + 5.08, yp, 0)
    for i, ref in enumerate(("C121", "C122", "C123", "C124")):
        x = kx + 12.7 + 12.7 * i
        s.w("VIN_BUS", (x, yp), (x, yp + 2.54))
        vpart(s, ref, x, yp + 2.54)
        s.rail("GND", *s.P(ref, 2))
    # VIN_EXT path: ideal diode U52/Q10 on a row below, drain up into the VIN_BUS row
    x18, y18 = kx + 66.04, 182.88
    fq = x18 - 25.4
    ideal_diode(s, 4, "VIN_EXT_P", "Q10", "U52", "C135", None, fq, y18, x18, fq - 50.8, out="VIN_BUS")
    s.w("VIN_BUS", (x18, y18), (x18, yp))
    s.glabel("VIN_EXT_P", fq - 50.8, y18, 180, "input")
    s.text("VIN_EXT path: MX74700T ideal diode, as on the Sources sheet.\nBlocks the boost output (no leakage "
           "into VIN_EXT_P, which drives Q9),\nand a reversed VIN_EXT with the boost running.", fq - 50.8, y18 + 40.64)
    xf = kx + 81.28
    s.w("VIN_BUS", (xf, yp), (xf, yp + 2.54))
    vpart(s, "R114", xf, yp + 2.54)
    vpart(s, "R115", xf, yp + 15.24)
    s.rail("GND", *s.P("R115", 2))
    s.w("BOOST_FB", s.P("R114", 2), s.P("R115", 1))
    s.w("BOOST_FB", (xf, yp + 12.7), (xf + 7.62, yp + 12.7))
    s.label("BOOST_FB", xf + 7.62, yp + 12.7, 0)
    sense(s, "R124", "R125", "C125", "VIN_BUS", "VIN_BUS_SENSE", kx + 109.22, yp)
    s.text("VIN_BUS_SENSE to PF5.", kx + 109.22, yp + 33.02)


def buck3v3(prj):
    s = prj.sheet("+3V3", "buck3v3.kicad_sch", "+3V3 and +3V3_AUX rails: two TLV62569 bucks from +5V")
    s.text("+3V3 / +3V3_AUX BUCKS", 20.32, 17.78, 2.54, True)
    s.text("Two identical 2 A converters: +3V3 feeds the probe (520 mA max), +3V3_AUX feeds the 3V3_OUT eFuse\n"
           "(1 A ceiling), so a shield or target short never pulls the probe rail down.\n"
           "Layout: input capacitor against VIN and GND, short SW node, FB divider away from the inductor.",
           20.32, 25.4)
    rows = (("U9", "L2", "C27", "C28", "R17", "R18", "+3V3", "B3V3", 68.58,
             "To the MCU, FPGA LDO, PHYs and logic"),
            ("U10", "L3", "C29", "C30", "R19", "R20", "+3V3_AUX", "B3V3A", 124.46,
             "To the 3V3_OUT eFuse (shield)"))
    for u, l, cin, cout, rt, rb, out, tag, uy, dest in rows:
        ux = 101.6
        yi = uy - 2.54                        # VIN pin row, also the SW pin row on the right
        s.place(u, ux, uy, ref_at=(ux - 5.08, uy - 10.16), val_at=(ux - 5.08, uy - 7.62))
        x0 = 50.8
        s.rail("+5V", x0, yi)
        s.w("+5V", (x0, yi), s.P(u, 4))
        xc = ux - 30.48
        s.w("+5V", (xc, yi), (xc, yi + 2.54))
        vpart(s, cin, xc, yi + 2.54)
        s.rail("GND", *s.P(cin, 2))
        ex, ey = s.P(u, 1)
        s.w("+5V", (ex, ey), (ex - 5.08, ey), (ex - 5.08, yi))
        s.rail("GND", *s.P(u, 2))
        sx, sy = s.P(u, 3)
        xl = ux + 30.48
        s.place(l, xl, sy, rot=90, ref_at=(xl, sy - 7.62), val_at=(xl, sy - 5.08))
        s.w(f"{tag}_SW", (sx, sy), s.P(l, 1))
        lx, ly = s.P(l, 2)
        xf = lx + 7.62
        xe = xf + 38.1
        s.w(out, (lx, ly), (xe, ly))
        s.rail(out, xe, ly)
        s.power("PWR_FLAG", xe - 5.08, ly, 0)
        s.w(out, (xf, ly), (xf, ly + 2.54))
        vpart(s, rt, xf, ly + 2.54)
        vpart(s, rb, xf, ly + 10.16)
        s.rail("GND", *s.P(rb, 2))
        fx, fy = s.P(u, 5)
        s.w(f"{tag}_FB", (fx, fy), (fx + 5.08, fy), (fx + 5.08, ly + 10.16), s.P(rt, 2))
        xo = xf + 20.32
        s.w(out, (xo, ly), (xo, ly + 2.54))
        vpart(s, cout, xo, ly + 2.54)
        s.rail("GND", *s.P(cout, 2))
        s.text(dest, xe - 12.7, ly - 12.7)


DEBUG_NETS = ("MCU_SWDIO", "MCU_SWCLK", "MCU_SWO", "CONSOLE_TX", "CONSOLE_RX")


def mcu(prj):
    s = prj.sheet("Core MCU", "core_mcu.kicad_sch", "Core: STM32H723ZGT6, decoupling, HSE, debug connector",
                  paper="A2")
    s.text("CORE: MCU", 20.32, 17.78, 2.54, True)
    s.text("STM32H723ZGT6, LQFP-144. Pin assignment: hardware/mcu-pins.csv (checked by pincheck.py); unlisted\n"
           "pins carry a no-connect flag. Layout: one 100 nF per VDD pin against the pin, VCAP capacitors\n"
           "against pins 71 and 106, crystal and load capacitors next to PH0/PH1 with a ground guard.",
           20.32, 25.4)
    x0, y0 = 304.8, 203.2
    s.place("U11", x0, y0, ref_at=(x0 + 25.4, y0 + 99.06), val_at=(x0 + 25.4, y0 + 101.6))
    nets = prj.parts["U11"]["pins"]
    local = {"+3V3", "GND", "VDDA", "VCAP", "BOOT0", "NRST", "HSE_IN", "HSE_OUT"}
    for (ref, num), (px, py) in list(s.pins.items()):
        net = nets.get(num)
        if ref != "U11" or net is None or net in local:
            continue
        rot = 180 if px < x0 else 0
        if net in DEBUG_NETS:
            s.label(net, px, py, rot)
        else:
            s.glabel(net, px, py, rot, "bidirectional")

    # supplies, top: VBAT, VDD x 11 and VDD33USB on one +3V3 bus with the decoupling row on its left
    yb = 101.6
    tops = sorted(s.P("U11", n) for n, net in nets.items() if net == "+3V3" and s.P("U11", n)[1] < y0 - 90)
    for px, py in tops:
        s.w("+3V3", (px, py), (px, yb))
    xr = 137.16
    s.w("+3V3", (xr, yb), (tops[-1][0], yb))
    s.rail("+3V3", xr, yb)
    for i, ref in enumerate([f"C{n}" for n in range(31, 43)] + ["C47"]):
        x = 147.32 + 10.16 * i
        vpart(s, ref, x, yb)
        s.rail("GND", *s.P(ref, 2))
    s.text("11 x 100 nF: one per VDD pin. C47: VDD33USB. C42: bulk", 147.32, 88.9)

    # VDDA / VREF+: ferrite from +3V3, 1 µF + 100 nF
    ax, ay = s.P("U11", "33")
    yv = 93.98
    s.w("VDDA", (ax, ay), (ax, yv), (ax + 35.56, yv))
    s.label("VDDA", ax + 2.54, yv, 0, tag="top")
    xf = ax + 10.16
    s.place("FB1", xf, yv - 2.54, ref_at=(xf + 2.54, yv - 5.08), val_at=(xf + 2.54, yv - 2.54))
    s.rail("+3V3", *s.P("FB1", "1"))
    for ref, x in (("C45", ax + 25.4), ("C46", ax + 35.56)):
        vpart(s, ref, x, yv)
        s.rail("GND", *s.P(ref, 2))
    s.power("PWR_FLAG", ax + 30.48, yv, 0)

    # PPS loopback: PG8 (ETH_PPS_OUT) to PA0 (TIM2_ETR)
    lx, ly = 431.8, 279.4
    s.text("PPS loopback", lx, ly - 10.16, 1.8, True)
    s.place("R175", lx + 12.7, ly, rot=90, ref_at=(lx + 12.7, ly - 4.57), val_at=(lx + 12.7, ly - 2.54))
    s.w("PPS", (lx, ly), s.P("R175", 1))
    s.glabel("PPS", lx, ly, 180, "bidirectional", "loop")
    s.w("PPS_IN", s.P("R175", 2), (lx + 25.4, ly))
    s.glabel("PPS_IN", lx + 25.4, ly, 0, "bidirectional", "loop")
    s.text("PG8 (ETH_PPS_OUT) to PA0 (TIM5_CH1): input capture of the PTP second.\n"
           "TIM2 (BUS_LATCH) is reset by ETH PPS internally (ITR4), no wire.", lx, ly + 7.62)

    # left column: NRST, BOOT0, VREF+, PDR_ON
    nx, ny = s.P("U11", "25")
    s.w("NRST", (nx, ny), (nx - 81.28, ny))
    vpart(s, "C48", nx - 81.28, ny, label_dx=-7.62)
    s.rail("GND", *s.P("C48", 2))
    s.label("NRST", nx - 58.42, ny, 0)
    bx, by = s.P("U11", "138")
    s.w("BOOT0", (bx, by), (bx - 55.88, by))
    vpart(s, "R21", bx - 50.8, by)
    s.rail("GND", *s.P("R21", 2))
    s.glabel("BOOT0", bx - 55.88, by, 180, "input")
    rx, ry = s.P("U11", "32")
    s.w("VDDA", (rx, ry), (rx - 12.7, ry))
    s.label("VDDA", rx - 12.7, ry, 180)
    px, py = s.P("U11", "143")
    s.w("+3V3", (px, py), (px - 22.86, py))
    s.rail("+3V3", px - 22.86, py)

    # HSE crystal below, load capacitors outside the crystal pins
    hx, hy = s.P("U11", "23")
    ox, oy = s.P("U11", "24")
    xc, yc = 227.33, 165.1
    s.place("Y1", xc, yc, ref_at=(xc - 2.54, yc - 7.62), val_at=(xc - 2.54, yc - 5.08))
    (ix, iy), (qx, qy) = s.P("Y1", 1), s.P("Y1", 3)
    s.w("HSE_IN", (ix - 15.24, iy), (ix, iy), (ix, hy), (hx, hy))      # first segment carries the label
    s.w("HSE_OUT", (qx + 15.24, qy), (qx, qy), (qx, oy), (ox, oy))
    s.rail("GND", *s.P("Y1", 2))
    for ref, x in (("C49", ix - 15.24), ("C50", qx + 15.24)):
        vpart(s, ref, x, iy)
        s.rail("GND", *s.P(ref, 2))

    # VCAP
    v1x, v1y = s.P("U11", "71")
    v2x, v2y = s.P("U11", "106")
    s.w("VCAP", (v1x, v1y), (v1x - 38.1, v1y))
    s.w("VCAP", (v2x, v2y), (v2x - 12.7, v2y), (v2x - 12.7, v1y))
    for ref, x in (("C43", v1x - 27.94), ("C44", v1x - 38.1)):
        vpart(s, ref, x, v1y)
        s.rail("GND", *s.P(ref, 2))

    # ground: the VSS pins share one point, VSSA joins it
    gx, gy = s.P("U11", "16")
    s.rail("GND", gx, gy, drop=5.08)
    ax2, ay2 = s.P("U11", "31")
    s.w("GND", (ax2, ay2), (ax2, gy + 2.54), (gx, gy + 2.54))

    # Tag-Connect TC2030 debug footprint (as on Bornier), right of the SWD pins
    jx, jy = 419.1, 165.1
    s.place("J4", jx, jy, ref_at=(jx + 5.08, jy - 15.24), val_at=(jx + 5.08, jy - 12.7))
    s.rail("+3V3", *s.P("J4", 1))
    s.rail("GND", *s.P("J4", 5))
    jn = prj.parts["J4"]["pins"]
    for n in (2, 3, 4, 6):
        s.label(jn[str(n)], *s.P("J4", n), 0, tag="j4")
    s.text("TC2030 footprint, nothing to fit: J-Link through the\nSEGGER 6-pin Needle Adapter or a TC2030-CTX cable.",
           jx - 7.62, jy + 20.32)

    # ROM bootloader: GO held at reset raises BOOT0 (R24 on the UI sheet); DFU on J2 (USB-C sheet)
    s.text("Programming with no probe: ROM bootloader (AN2606)", 444.5, 162.56, 1.8, True)
    s.text("Hold GO at power-up or reset: R24 (1k, UI sheet) lifts BOOT0 to 3.16 V against R21.\n"
           "DFU through the internal FS PHY on J2 (USB-C sheet). AN2606 rev 71 table 143: USART3 on PD8/PD9\n"
           "is now FMC_AD13/14, so J6 (UART8 console) is no bootloader port; SWD stays on J4.", 444.5, 170.18)

    # J6: console terminal (GND, RXD, TXD) as an external port: terminal on the left, 100 Ω series, labels to the
    # MCU on the right, ESD array below on the terminal side
    x6, y6 = 447.04, 205.74
    s.place("J6", x6, y6, mirror="y", ref_at=(x6 - 7.62, y6 - 7.62), val_at=(x6 - 7.62, y6 + 7.62))
    px, gy = s.P("J6", 1)
    s.w("GND", (px, gy), (px + 2.54, gy))
    s.power("GND", px + 2.54, gy, 90, show=False)
    for n, r in ((2, "R270"), (3, "R271")):
        ex, ey = s.P("J6", n)
        net = prj.parts[r]["pins"]["2"]
        xr = ex + 25.4
        s.place(r, xr, ey, rot=90, ref_at=(xr - 2.54, ey - 2.54) if n == 2 else (xr - 2.54, ey + 2.54),
                val_at=(xr + 2.54, ey - 2.54) if n == 2 else (xr + 2.54, ey + 2.54))
        s.w(net + "_J", (ex, ey), s.P(r, 1))
        s.label(net + "_J", ex + 5.08, ey, 0)
        s.w(net, s.P(r, 2), (510.54, ey))
        s.label(net, 510.54, ey, 0)
    ux, uy = 462.28, y6 + 30.48
    s.place("U72", ux, uy, ref_at=(ux + 6.35, uy + 12.7), val_at=(ux + 6.35, uy + 15.24))
    for pin in ("1", "2"):
        qx, qy = s.P("U72", pin)
        net = prj.parts["U72"]["pins"][pin]
        ex = qx - 5.08 if qx < ux else qx + 5.08
        s.w(net, (qx, qy), (ex, qy))
        s.label(net, ex, qy, 180 if ex < qx else 0, "esd")
    s.rail("GND", *s.P("U72", "3"))
    s.text("J6 CONSOLE (GND, RXD, TXD): 3.5 mm pluggable terminal at the board edge, also usable toward the target or\n"
           "other devices. 100 Ω series (R270, R271) and ESD (U72) per line. PE0 / PE1 are FT pins: a 5 V device is\n"
           "accepted while the probe is powered (DS13313 table 9); probe off, the 100 Ω limits the current into PE0.\n"
           "Same family and pole count as J9 FIELD: silkscreen CONSOLE / FIELD.", 444.5, uy + 22.86)


FPGA_SHAPE = {"in": "input", "out": "output", "io": "bidirectional"}
CAP_PITCH = 15.24                                    # room for a "10µF 25V" value between two capacitors


def fpga_pad(s, tp, x, y, right=True):
    """Test pad on a pin or wire end, pad circle outward: a 17.78 mm wire carrying the net label, then the pad."""
    xt = x + 17.78 if right else x - 17.78
    net = s.prj.parts[tp]["pins"]["1"]
    s.w(net, (x, y), (xt, y))
    s.label(net, x + (1.27 if right else -1.27), y, 0 if right else 180)
    s.place(tp, xt, y, rot=270 if right else 90, show_value=False, ref_at=(xt + 5.08 if right else xt - 10.16, y))


def probe_pad(s, tp, x, y):
    """Probe pad reached by a global label: label at (x, y), wire to the right, pad at its end."""
    net = s.prj.parts[tp]["pins"]["1"]
    s.glabel(net, x, y, 180, "passive", f"probe-{tp}")
    s.w(net, (x, y), (x + 17.78, y))
    s.place(tp, x + 17.78, y, rot=270, show_value=False, ref_at=(x + 22.86, y))


def fpga_io_unit(s, unit, x, y, banks, skip=()):
    """One IO unit of U13 (two banks, left and right): a global label per IO pin, spare IOs on pads, and per bank
    a VCCIO bus above the body with its capacitors hanging outward. banks: ((side -1|1, VCCIO pins, caps), ...)."""
    before = set(s.pins)
    s.place("U13", x, y, unit=unit, show_value=False, ref_at=(x - 5.08, y + 2.54))
    io = fpga_io()
    pads = {s.prj.parts[r]["pins"]["1"]: r for r in s.prj.parts if r.startswith("TP")}
    for ref, num in sorted(set(s.pins) - before):
        if ref != "U13" or num not in io or io[num][0] in skip:
            continue
        net, d = io[num]
        px, py = s.P("U13", num)
        if net in pads and net.startswith("SPARE_"):
            fpga_pad(s, pads[net], px, py, px > x)
        else:
            s.glabel(net, px, py, 180 if px < x else 0, FPGA_SHAPE[d])
    ytop = min(s.P("U13", p)[1] for _, pins, _ in banks for p in pins)
    yv = ytop - 15.24
    for side, pins, caps in banks:
        for p in pins:
            px, py = s.P("U13", p)
            s.w("+3V3", (px, py), (px, yv))
        inner = x + side * min(abs(s.P("U13", p)[0] - x) for p in pins)
        xe = x + side * (53.34 + CAP_PITCH * len(caps))
        s.w("+3V3", (inner, yv), (xe, yv))
        s.rail("+3V3", xe, yv)
        for k, ref in enumerate(caps):
            vpart(s, ref, x + side * (53.34 + CAP_PITCH * k), yv)
            s.rail("GND", *s.P(ref, 2))


def buck_row(s, u, l, cin, couts, rt, rb, out, tag, ux, uy):
    """TLV62569 from +3V3 drawn as on the +3V3 sheet: input on the left, inductor, FB divider and output capacitors
    on the output line. Returns (x after the last output capacitor, y of the output line)."""
    yi = uy - 2.54
    s.place(u, ux, uy, ref_at=(ux - 5.08, uy - 10.16), val_at=(ux - 5.08, uy - 7.62))
    x0 = ux - 50.8
    s.rail("+3V3", x0, yi)
    s.w("+3V3", (x0, yi), s.P(u, 4))
    xc = ux - 30.48
    s.w("+3V3", (xc, yi), (xc, yi + 2.54))
    vpart(s, cin, xc, yi + 2.54)
    s.rail("GND", *s.P(cin, 2))
    ex, ey = s.P(u, 1)
    s.w("+3V3", (ex, ey), (ex - 5.08, ey), (ex - 5.08, yi))
    s.rail("GND", *s.P(u, 2))
    sx, sy = s.P(u, 3)
    xl = ux + 30.48
    s.place(l, xl, sy, rot=90, ref_at=(xl, sy - 7.62), val_at=(xl, sy - 5.08))
    s.w(f"{tag}_SW", (sx, sy), s.P(l, 1))
    lx, ly = s.P(l, 2)
    xf = lx + 7.62
    s.w(out, (xf, ly), (xf, ly + 2.54))
    vpart(s, rt, xf, ly + 2.54)
    vpart(s, rb, xf, ly + 10.16)
    low = s.prj.parts[rb]["pins"]["2"]
    if low == "GND":
        s.rail("GND", *s.P(rb, 2))
    else:                                     # +2V5: 47 kΩ + 470 Ω, the second resistor below the first
        rl = next(r for r, p in s.prj.parts.items() if r.startswith("R") and r != rb and low in p["pins"].values())
        vpart(s, rl, xf, ly + 17.78)
        s.rail("GND", *s.P(rl, 2))
    fx, fy = s.P(u, 5)
    s.w(f"{tag}_FB", (fx, fy), (fx + 5.08, fy), (fx + 5.08, ly + 10.16), s.P(rt, 2))
    x = xf + 20.32
    for cout in couts:
        s.w(out, (x, ly), (x, ly + 2.54))
        vpart(s, cout, x, ly + 2.54)
        s.rail("GND", *s.P(cout, 2))
        x += CAP_PITCH
    s.w(out, (lx, ly), (x, ly))
    s.label(out, lx + 1.27, ly, 0)
    return x, ly


def fpga_power(prj):
    s = prj.sheet("Core FPGA power", "core_fpga_power.kicad_sch",
                  "Core: ECP5 supplies, +1V1 (VCC) and +2V5 (VCCAUX) bucks from +3V3, decoupling", paper="A2")
    s.text("CORE: FPGA SUPPLIES", 20.32, 17.78, 2.54, True)
    s.text("ECP5 LFE5U-25F: VCC 1.1 V, VCCAUX 2.5 V (mandatory), every VCCIO at 3.3 V (decoupled on the Core FPGA sheet).\n"
           "Two TLV62569 from +3V3, as the +3V3 / +3V3_AUX bucks; 2 A each for 77 mA VCC and 16 mA VCCAUX static "
           "(FPGA-DS-02012 table 3.8) plus the dynamic current of the gateware.\n"
           "Sequencing (FPGA-TN-02038 section 4): VCCIO before or together with VCC and VCCAUX. Both bucks run from "
           "the +3V3 that feeds every VCCIO, EN tied to VIN: they cannot start first.\n"
           "Ramp (FPGA-DS-02012 table 3.3: monotonic, 0.01-10 V/ms): TLV62569DBV soft start 800 µs (SLVSDG1C): "
           "1.4 V/ms on +1V1, 3.1 V/ms on +2V5. Not simulated.\n"
           "Decoupling (FPGA-TN-02038 table 3.1): VCC 3 x 10 µF + 100 nF per pin; VCCAUX 120 Ω ferrite + 10 µF + "
           "100 nF per pin. Layout: each capacitor against the pin in its Decouple field.", 20.32, 25.4)
    xu, yu = 431.8, 213.36                                  # power unit: VCC left, VCCAUX right, GND below
    s.place("U13", xu, yu, unit=1, show_value=True, ref_at=(xu - 20.32, yu - 15.24), val_at=(xu - 20.32, yu + 20.32))
    nets = prj.parts["U13"]["pins"]
    xv, xa = xu - 33.02, xu + 33.02
    pins = sorted({n for r, n in s.pins if r == "U13"}, key=int)
    vcc = [n for n in pins if nets.get(n) == "+1V1"]
    aux = [n for n in pins if nets.get(n) == "FPGA_VCCAUX"]
    gnd = [n for n in pins if nets.get(n) == "GND"]
    for n in vcc:
        s.w("+1V1", s.P("U13", n), (xv, s.P("U13", n)[1]))
    for n in aux:
        s.w("FPGA_VCCAUX", s.P("U13", n), (xa, s.P("U13", n)[1]))
    yg = s.P("U13", gnd[0])[1] + 2.54
    for n in gnd:
        px, py = s.P("U13", n)
        s.w("GND", (px, py), (px, yg))
    gx = sorted(s.P("U13", n)[0] for n in gnd)
    s.w("GND", (gx[0], yg), (gx[-1], yg))
    s.rail("GND", xu, yg)

    # --- +2V5 row on top: buck, ferrite FB3, FPGA_VCCAUX line over the unit to the VCCAUX pins on the right ---
    x, ly = buck_row(s, "U71", "L7", "C52", ("C172",), "R248", "R249", "+2V5", "B2V5", 101.6, 93.98)
    xb = x + 10.16
    s.place("FB3", xb, ly, rot=90, ref_at=(xb - 2.54, ly - 5.08), val_at=(xb - 2.54, ly - 2.54))
    p1, p2 = sorted((s.P("FB3", 1), s.P("FB3", 2)))
    s.w("+2V5", (x, ly), p1)
    xc = p2[0] + 12.7
    caps = [ref for ref, _, rail, _ in FPGA_DECOUPLING if rail == "FPGA_VCCAUX"]
    s.w("FPGA_VCCAUX", p2, (xa, ly), (xa, max(s.P("U13", n)[1] for n in aux)))
    s.label("FPGA_VCCAUX", p2[0] + 1.27, ly, 0)
    s.power("PWR_FLAG", p2[0] + 5.08, ly, 0)
    for k, ref in enumerate(caps):
        s.w("FPGA_VCCAUX", (xc + CAP_PITCH * k, ly), (xc + CAP_PITCH * k, ly + 2.54))
        vpart(s, ref, xc + CAP_PITCH * k, ly + 2.54)
        s.rail("GND", *s.P(ref, 2))
    s.text("FB3: BLM18PG121SN1D, 120 Ω at 100 MHz, 50 mΩ (TN-02038 section 3.2:\n120-240 Ω, ESR 0.025-0.10 Ω on "
           "non-PLL rails). VCCAUX: 10 µF + 100 nF per pin.", xc, ly + 20.32)

    # --- +1V1 row below: buck, VCC capacitors on the line, bus down to the VCC pins on the left ---
    x, ly = buck_row(s, "U14", "L6", "C51", ("C170",), "R246", "R247", "+1V1", "B1V1", 101.6, 175.26)
    caps = [ref for ref, _, rail, _ in FPGA_DECOUPLING if rail == "+1V1"]
    for k, ref in enumerate(caps):
        cx = x + 10.16 + CAP_PITCH * k
        s.w("+1V1", (cx, ly), (cx, ly + 2.54))
        vpart(s, ref, cx, ly + 2.54)
        s.rail("GND", *s.P(ref, 2))
    vy = [s.P("U13", n)[1] for n in vcc]
    s.w("+1V1", (x, ly), (xv, ly), (xv, max(vy)))
    s.power("PWR_FLAG", x + 2.54, ly, 0)
    s.text("VCC: 3 x 10 µF + 100 nF per pin (6).\nOutput: 22 µF + the 30.6 µF of the VCC pins, close to the 2 x 22 µF\n"
           "of TLV62569 table 4 for 0.6-1.2 V (C171 removed, 12/12/2026).", x + 10.16, ly + 20.32)


def fpga(prj):
    s = prj.sheet("Core FPGA", "core_fpga.kicad_sch",
                  "Core: ECP5 LFE5U-25F IO banks, slave SPI configuration, JTAG and rescue pads", paper="A2")
    s.text("CORE: FPGA", 20.32, 17.78, 2.54, True)
    s.text("Lattice ECP5 LFE5U-25F-6TG144C (grade C, first spin). IO assignment: hardware/fpga-io-ecp5.csv "
           "(hardware/gen/fpga_pins.py), provisional until the board is placed; the Swap / Swap_Pins fields of U13 let the "
           "router exchange pins within a bank.\nEvery bank at 3.3 V (VCCIO 10 µF + 100 nF per pin, TN-02038 table "
           "3.1). Supplies: Core FPGA power sheet. Configured by the MCU in slave SPI mode over SPI3.\n"
           "Unconfigured FPGA: user IOs tristated with a weak pull-down, 30-150 µA (TN-02039 p. 23, DS-02012 table 3.7);"
           " D[7:0] of bank 8 have no pull; CS1N, WRITEN, SN, HOLDN, DOUT are pulled up (TN-02039 table 4.5).",
           20.32, 25.4)
    caps = {b: [ref for ref, _, _, pin in FPGA_DECOUPLING if pin in ps] for b, ps in VCCIO_PINS.items()}
    x1, x2, y0, y1 = 152.4, 381.0, 147.32, 325.12
    fpga_io_unit(s, 2, x1, y0, ((-1, VCCIO_PINS[0], caps[0]), (1, VCCIO_PINS[1], caps[1])), skip=("SHIELD_OE_N",))
    fpga_io_unit(s, 3, x2, y0, ((-1, VCCIO_PINS[2], caps[2]), (1, VCCIO_PINS[3], caps[3])))
    fpga_io_unit(s, 4, x1, y1, ((-1, VCCIO_PINS[6], caps[6]), (1, VCCIO_PINS[7], caps[7])))
    s.text("Bank 0 (left): target port. Bank 1 (right): target nRST / IO0 / RTCK / detect, shield services, sync.",
           x1 - 76.2, y0 + 30.48)
    s.text("Bank 2 (left): FMC (FMC_CLK on PCLKT2_0). Bank 3 (right): FMC_AD12-15, PLL reference,\n"
           "MCU link, bus listeners, handler.", x2 - 76.2, y0 + 33.02)
    s.text("Bank 6 (left): shield IO 0-14 (IO14 on the PLL 2 input). Bank 7 (right): shield IO 15-25,\n"
           "spare IO on a pad. Bank 8 (right, below): handler OUT3, LEDs, buzzer, GO.", x1 - 76.2, y1 + 33.02)
    # SHIELD_OE_N (bank 1): pull-up beyond the labels, the shield stays disabled until the bitstream drives it
    sx, sy = s.P("U13", "127")
    s.w("SHIELD_OE_N", (sx, sy), (sx + 38.1, sy))
    vpart(s, "R29", sx + 33.02, sy - 7.62)
    s.rail("+3V3", *s.P("R29", 1))
    s.glabel("SHIELD_OE_N", sx + 38.1, sy, 0, "output")
    s.text("R29 4.7 kΩ: 2.6 V against the 150 µA\nconfiguration pull-down (VIH 2.0 V).", sx + 5.08, sy + 5.08)

    # --- configuration and JTAG unit: each pulled pin wired to its resistor, label at the node, staircase columns ---
    x3, y3 = 330.2, 325.12
    s.place("U13", x3, y3, unit=5, show_value=False, ref_at=(x3 - 5.08, y3 + 2.54))
    P = lambda n: s.P("U13", n)                                   # noqa: E731
    xl = P("46")[0]
    s.glabel("FPGA_MISO", *P("46"), 180, "output")
    s.glabel("FPGA_MOSI", *P("47"), 180, "input")
    cl = xl - 27.94                                               # left column, beyond the MISO / MOSI labels
    px, py = P("48")
    s.w("FPGA_SN", (px, py), (cl, py))
    vpart(s, "R184", cl, py - 7.62, label_dx=-7.62)
    s.rail("+3V3", *s.P("R184", 1))
    s.glabel("FPGA_SN", cl, py, 180, "input")
    px, py = P("49")                                              # HOLDN: horizontal pull-up
    s.place("R185", px - 19.05, py, rot=90, ref_at=(px - 22.86, py + 2.54), val_at=(px - 17.78, py + 2.54))
    s.w("FPGA_HOLDN", (px, py), s.P("R185", 2))
    s.label("FPGA_HOLDN", px - 13.97, py, 0)
    s.w("+3V3", s.P("R185", 1), (px - 25.4, py))
    s.power("+3V3", px - 25.4, py, 90)
    px, py = P("54")                                              # CCLK through R26 (layout: at the MCU pin)
    s.place("R26", px - 24.13, py, rot=90, ref_at=(px - 27.94, py - 2.54), val_at=(px - 22.86, py - 2.54))
    s.w("FPGA_CCLK_IN", (px, py), s.P("R26", 2))
    s.label("FPGA_CCLK_IN", px - 17.78, py, 0)
    s.w("FPGA_CCLK", s.P("R26", 1), (cl - 7.62, py))
    s.glabel("FPGA_CCLK", cl - 7.62, py, 180, "input")
    # CCLK pull-up R267 (TN-02038 figure 6.2) on the FPGA side, reached by its label beyond the CCLK global label
    xk = cl - 38.1
    s.w("FPGA_CCLK_IN", (xk - 12.7, py), (xk, py))
    s.label("FPGA_CCLK_IN", xk - 12.7, py, 0, "pu")
    vpart(s, "R267", xk, py - 7.62, label_dx=-7.62)
    s.rail("+3V3", *s.P("R267", 1))
    px, py = P("57")
    s.w("FPGA_PROGRAMN", (px, py), (cl, py))
    vpart(s, "R27", cl, py, label_dx=-7.62)
    s.rail("GND", *s.P("R27", 2))
    s.glabel("FPGA_PROGRAMN", cl, py, 180, "input")
    # right side: INITN, DONE, CFG_0 pull-ups; CFG_1, CFG_2 to ground; JTAG pulls and pads
    xr = P("55")[0]
    col = [xr + 17.78, xr + 58.42, xr + 88.9, xr + 119.38]
    for num, ref, k, shape in (("55", "R182", 0, None), ("56", "R28", 1, "output"), ("62", "R183", 2, None)):
        px, py = P(num)
        net = prj.parts["U13"]["pins"][num]
        s.w(net, (px, py), (col[k], py))
        vpart(s, ref, col[k], py - 7.62)
        s.rail("+3V3", *s.P(ref, 1))
        if shape:
            s.glabel(net, col[k], py, 0, shape)
    # INITN: R252 1 kΩ in series toward the MCU (layout: at PC11), pin 1 (MCU side) on the right
    py = P("55")[1]
    s.place("R252", col[0] + 10.16, py, rot=270, ref_at=(col[0] + 7.62, py - 3.81), val_at=(col[0] + 7.62, py + 3.81))
    s.w("FPGA_INITN_IN", (col[0], py), s.P("R252", 2))
    s.label("FPGA_INITN_IN", P("55")[0] + 1.27, py, 0)
    s.w("FPGA_INITN", s.P("R252", 1), (col[0] + 17.78, py))
    s.glabel("FPGA_INITN", col[0] + 17.78, py, 0, "output")
    for num in ("59", "58"):
        px, py = P(num)
        s.w("GND", (px, py), (px + 5.08, py))
        s.power("GND", px + 5.08, py, 90, show=False)
    pads = {s.prj.parts[r]["pins"]["1"]: r for r in s.prj.parts if r.startswith("TP")}
    for num, ref, k in (("61", "R241", 0), ("64", "R242", 1), ("60", "R243", 2), ("63", "R240", 3)):
        px, py = P(num)
        net = prj.parts["U13"]["pins"][num]
        s.w(net, (px, py), (col[k], py))
        if ref == "R240":                                         # TCK: pull-down
            vpart(s, ref, col[k], py)
            s.rail("GND", *s.P(ref, 2))
        else:
            vpart(s, ref, col[k], py - 7.62)
            s.rail("+3V3", *s.P(ref, 1))
        fpga_pad(s, pads[net], col[k], py)
    tx, ty = col[3] + 17.78, P("63")[1] + 7.62                    # ground pad beside the JTAG pads
    s.place("TP5", tx, ty, rot=270, show_value=False, ref_at=(tx + 5.08, ty))
    gx, gy = s.P("TP5", 1)
    s.w("GND", (gx, gy), (gx - 5.08, gy))
    s.power("GND", gx - 5.08, gy, 0)
    # JTAG rescue, completed (TN-02038 section 6): VCCIO8 (+3V3) pad right of the ground pad, PROGRAMN pad under R27
    vref, prog = (pads[n] for n in JTAG_EXTRA)
    s.place(vref, tx + 25.4, ty, rot=270, show_value=False, ref_at=(tx + 30.48, ty))
    vx_, vy_ = s.P(vref, 1)
    s.w("+3V3", (vx_, vy_), (vx_ - 5.08, vy_))
    s.power("+3V3", vx_ - 5.08, vy_, 90)
    probe_pad(s, prog, cl - 35.56, P("57")[1] + 15.24)
    # VCCIO8 (configuration bank): bus up and right, capacitors above the right-hand pulls
    vx, vy = P("43")
    yv = vy - 35.56
    c8 = [ref for ref, _, _, pin in FPGA_DECOUPLING if pin == 43]
    s.w("+3V3", (vx, vy), (vx, yv), (x3 + 25.4 + CAP_PITCH * len(c8), yv))
    s.rail("+3V3", x3 + 25.4 + CAP_PITCH * len(c8), yv)
    for k, ref in enumerate(c8):
        vpart(s, ref, x3 + 25.4 + CAP_PITCH * k, yv)
        s.rail("GND", *s.P(ref, 2))
    s.text("Slave SPI (FPGA-TN-02039 v2.6): CFGMDN[2:0] = 001 (table 4.6): CFG_0 high through R183 (4.7 kΩ, 4.6.1),\n"
           "CFG_1 and CFG_2 grounded (< 500 Ω for a 0; TN-02038 table 6.2: 0 = GND). SN 4.7 kΩ pull-up (table 6.3 note 1);\n"
           "HOLDN 4.7 kΩ pull-up (table 4.5 says pull-up, 4.7.1 weak pull-down: 4.7 kΩ gives 2.6 V against 150 µA).\n"
           "INITN 4.7 kΩ (TN-02038 table 6.2), DONE 4.7 kΩ (open drain, 4.6.4).\n"
           "INITN: R252 1 kΩ series at PC11: limits the current if the ROM bootloader drives PC11 (SPI3 MISO, AN2606)\n"
           "while the ECP5 holds INITN low (3.3 mA); the MCU only reads INITN.\n"
           "DOUT (pin 51) drives high from power-up (4.7.2): left open, never reused; MISO, MOSI, SN, HOLDN never reused.\n"
           "CCLK: R26 33 Ω series at the MCU pin PC10 (TN-02038 table 6.2 note 1: 22-80 Ω, near the TX side); R267 1 kΩ\n"
           "pull-up to VCCIO8 on the FPGA side, as TN-02038 figure 6.2 and table 6.2 (510 Ω-1 kΩ). 60 MHz max (DS-02012).\n"
           "PROGRAMN: R27 1 kΩ to ground keeps the FPGA cleared until the MCU drives it (internal pull-up 150 µA max:\n"
           "0.15 V). TN-02038 table 6.2 gives a 4.7 kΩ pull-up, for a board that boots on its own from a flash.\n"
           "Firmware: PROGRAMN low longer than tINITL, then wait for INITN high before a new pulse (TN-02039 4.6.2).\n"
           "JTAG (TN-02038 table 6.1): TDI, TMS, TDO 4.7 kΩ to VCCIO8, TCK 4.7 kΩ to ground; pads TP1-TP4, ground pad\n"
           "TP5, VCCIO8 and PROGRAMN pads (section 6), bottom side: solder a wire, no connector.", x3 - 101.6, y3 + 40.64)


ULPI_SHAPE = {"1": "output", "31": "output", "2": "output", "29": "input", "27": "input"}


def ulpi(prj):
    s = prj.sheet("Core USB HS PHY", "core_usb_hs.kicad_sch", "Core: USB3320C ULPI PHY, 24 MHz oscillator, 1.8 V LDO")
    s.text("CORE: USB HS PHY", 20.32, 17.78, 2.54, True)
    s.text("USB3320C ULPI transceiver for the OTG_HS controller (480 Mbit/s); D+/D- come from the USB-C connector "
           "after the ESD array.\nR33 holds RESETB low: PHY suspended, ULPI outputs high-Z, so CLKOUT stays off PA5 "
           "(SPI1_SCK of the ROM bootloader)\nuntil the firmware drives ULPI_RST (PA8) high. "
           "REFSEL[2:0] = 111: 24 MHz reference, from the X1 oscillator.", 20.32, 25.4)
    ux, uy = 190.5, 127
    s.place("U15", ux, uy, ref_at=(ux - 20.32, uy + 27.94), val_at=(ux - 20.32, uy + 30.48))
    nets = prj.parts["U15"]["pins"]

    # --- cable side: VBUS through RVBUS, D+ / D- ---
    xg = 127
    vx, vy = s.P("U15", "22")
    s.place("R30", 147.32, vy, rot=90, ref_at=(147.32, vy - 2.54), val_at=(147.32, vy + 2.54))
    s.w("PHY_VBUS", s.P("R30", 2), (vx, vy))
    s.label("PHY_VBUS", s.P("R30", 2)[0] + 1.27, vy, 0)
    s.w("VBUS_HS_CONN", s.P("R30", 1), (xg, vy))
    s.glabel("VBUS_HS_CONN", xg, vy, 180, "input")
    for pin in ("18", "19"):
        px, py = s.P("U15", pin)
        s.w(nets[pin], (px, py), (xg, py))
        s.glabel(nets[pin], xg, py, 180, "bidirectional")
    # ID and REFSEL[2:0] to +3V3
    xs = 160.02
    for pin in ("23", "8", "11", "14"):
        px, py = s.P("U15", pin)
        s.w("+3V3", (px, py), (xs, py))
    iy, ry = s.P("U15", "23")[1], s.P("U15", "14")[1]
    s.w("+3V3", (xs, iy), (xs, ry))
    s.w("+3V3", (xs, iy), (xs - 7.62, iy))
    s.power("+3V3", xs - 7.62, iy, 90)
    s.text("ID unused (device only).\nREFSEL[2:0] = 111: 24 MHz.", xs - 38.1, iy + 7.62)

    # --- 24 MHz oscillator X1 on REFCLK, XO open (no-connect flag), OE and VDD to +3V3 ---
    rx, ry = s.P("U15", "26")
    xo, yo = 121.92, 165.1
    s.place("X1", xo, yo, ref_at=(xo + 5.08, yo + 7.62), val_at=(xo + 5.08, yo + 10.16))
    ox, oy = s.P("X1", 3)
    s.w("PHY_REFCLK", (ox, oy), (ox + 12.7, oy), (ox + 12.7, ry), (rx, ry))
    s.label("PHY_REFCLK", ox + 15.24, ry, 0)
    s.rail("GND", *s.P("X1", 2))
    vx, vy = s.P("X1", 4)
    ex, ey = s.P("X1", 1)
    yt = vy - 12.7
    s.w("+3V3", (vx, vy), (vx, yt), (ex - 5.08, yt), (ex - 5.08, ey), (ex, ey))
    s.w("+3V3", (vx, yt), (vx + 15.24, yt))
    s.rail("+3V3", vx + 15.24, yt)
    vpart(s, "C173", vx + 7.62, yt)
    s.rail("GND", *s.P("C173", 2))
    s.text("X1: 24 MHz 3.3 V CMOS oscillator on REFCLK (DS00001792F 5.4.2: square wave up to 3.6 V),\n"
           "XO left open (pin 25). OE tied high. C173 against VDD.", xo - 20.32, yo + 15.24)
    bx, by = s.P("U15", "24")
    s.w("PHY_RBIAS", (bx, by), (bx - 15.24, by))
    s.label("PHY_RBIAS", bx - 13.97, by, 0)
    vpart(s, "R31", bx - 15.24, by, label_dx=-7.62)
    s.rail("GND", *s.P("R31", 2))
    vpart(s, "R274", bx - 7.62, by)                    # 8.2 kΩ // 470 kΩ = 8.06 kΩ
    s.rail("GND", *s.P("R274", 2))

    # --- ULPI to the MCU, RESETB pull-down ---
    xl = 238.76
    for pin, net in nets.items():
        if not net.startswith("ULPI_"):
            continue
        px, py = s.P("U15", pin)
        if net.endswith("_PHY"):                     # DIR / NXT: series resistor at the PHY pin (first spin rescue)
            r = "R244" if pin == "31" else "R245"
            s.place(r, px + 7.62, py, rot=90, show_ref=True, show_value=False, ref_at=(px + 5.08, py - 1.27))
            s.w(net, (px, py), s.P(r, 1))
            net = net[:-4]
            s.w(net, s.P(r, 2), (xl, py))
        else:
            s.w(net, (px, py), (xl, py))
        s.glabel(net, xl, py, 0, ULPI_SHAPE.get(pin, "bidirectional"))
    s.text("R244 / R245 (100 Ω, provisional): series on DIR / NXT at the PHY,\nvalue to be set with the answer of ST "
           "(PC2_C / PC3_C, 1 mA).", xl - 50.8, s.P("U15", "1")[1] - 12.7)
    pads = {s.prj.parts[r]["pins"]["1"]: r for r in s.prj.parts if r.startswith("TP")}
    for k, net in enumerate(n for n in RESCUE if n.startswith("ULPI_")):
        probe_pad(s, pads[net], xl + 38.1, s.P("U15", "1")[1] + 5.08 * k)
    s.text("Probe pads (bottom side): ULPI timing at the MCU.", xl + 30.48, s.P("U15", "1")[1] - 7.62)
    px, py = s.P("U15", "27")
    vpart(s, "R33", xl - 10.16, py)
    s.rail("GND", *s.P("R33", 2))
    # CLKOUT strap: R260 47 kΩ to ground, reached by label beside the probe pads
    kx, ky = xl + 38.1, s.P("U15", "1")[1] + 5.08 * 4
    s.glabel("ULPI_CK", kx, ky, 180, "output", "strap")
    s.w("ULPI_CK", (kx, ky), (kx + 10.16, ky))
    vpart(s, "R260", kx + 10.16, ky)
    s.rail("GND", *s.P("R260", 2))
    s.text("R260 47 kΩ: CLKOUT low at start-up, ULPI output\nclock mode (DS00001792F 5.4.1, < 0.4 VDDIO).",
           kx - 7.62, ky + 15.24)
    s.rail("GND", *s.P("U15", "33"))

    # --- 3.3 V supplies: one capacitor per pin, on the left of the rail ---
    y3 = 81.28
    xa = s.P("U15", "21")[0]
    for pin in ("21", "20", "32"):
        px, py = s.P("U15", pin)
        s.w("+3V3", (px, py), (px, y3))
    s.w("+3V3", (s.P("U15", "32")[0], y3), (127, y3))
    s.power("+3V3", 127, y3, 90)
    for ref, x in (("C66", xa - 38.1), ("C65", xa - 25.4), ("C67", xa - 12.7)):
        vpart(s, ref, x, y3)
        s.rail("GND", *s.P(ref, 2))
    s.text("C66 VBAT, C65 VDD33 (COUT of the internal\n3.3 V regulator), C67 VDDIO: against their pins.",
           139.7, y3 - 5.08)

    # --- 1.8 V: ME6211 from +5V, so VDD18 is up before VDDIO (+3V3, buck from +5V) ---
    yb = 63.5
    s.place("U16", 78.74, yb + 2.54, ref_at=(73.66, yb - 10.16), val_at=(73.66, yb - 7.62))
    lx, ly = s.P("U16", 1)
    s.w("+5V", (45.72, ly), (lx, ly))
    s.power("+5V", 45.72, ly, 90)
    vpart(s, "C61", 55.88, ly)
    s.rail("GND", *s.P("C61", 2))
    ex, ey = s.P("U16", 3)
    s.w("+5V", (ex, ey), (ex - 5.08, ey), (ex - 5.08, ly))
    s.rail("GND", *s.P("U16", 2))
    tx, ty = s.P("U16", 5)
    x18 = s.P("U15", "30")[0] + 20.32
    s.w("+1V8", (tx, ty), (x18, ty))
    s.label("+1V8", tx + 5.08, ty, 0)
    for pin in ("28", "30"):
        px, py = s.P("U15", pin)
        s.w("+1V8", (px, py), (px, ty))
    for ref, x in (("C62", 96.52), ("C63", x18 - 10.16), ("C64", x18)):
        vpart(s, ref, x, ty)
        s.rail("GND", *s.P(ref, 2))
    s.text("C63, C64: VDD18 pins 28 and 30", x18 - 12.7, ty + 15.24)
    s.text("U16 runs from +5V: 1.8 V is up before +3V3, as the absolute\n"
           "maximum ratings require (VDDIO 0.7 V max while VDD18 is off).", 40.64, yb + 25.4)


RMII_SHAPE = {"7": "output", "8": "output", "11": "output", "12": "bidirectional", "13": "input",
              "14": "output", "15": "input", "16": "input", "17": "input", "18": "input"}


def rmii(prj):
    s = prj.sheet("Core Ethernet PHY", "core_ethernet.kicad_sch",
                  "Core: LAN8742A RMII PHY, 25 MHz crystal, line termination, RJ45 LEDs")
    s.text("CORE: ETHERNET PHY", 20.32, 17.78, 2.54, True)
    s.text("LAN8742A 10/100 PHY on the RMII of the MCU. REF_CLK Out mode: the PHY makes the 50 MHz REF_CLK from its "
           "own 25 MHz crystal\nand drives PA1 (nINTSEL low through R41); its nINT output is then lost, the link is "
           "polled over MDIO.\nR42 holds the PHY in reset until the firmware drives ETH_PHY_RST (PG6) high; the "
           "straps are latched at that edge:\nMODE[2:0] = 111 (all capable, auto-negotiation) and PHYAD = 0, both by "
           "the internal pulls. Internal 1.2 V regulator (REGOFF low).", 20.32, 25.4)
    ux, uy = 152.4, 116.84
    s.place("U17", ux, uy, ref_at=(ux + 5.08, uy + 30.48), val_at=(ux + 5.08, uy + 33.02))
    nets = prj.parts["U17"]["pins"]

    # --- RMII and management to the MCU; pulls on MDIO and nRST further left ---
    xd, xm = 121.92, 88.9
    for pin, net in nets.items():
        if net.startswith("RMII_") or net == "ETH_PHY_RST":
            px, py = s.P("U17", pin)
            xl = xm if pin in ("12", "13", "15") else xd
            s.w(net, (px, py), (xl, py))
            s.glabel(net, xl, py, 180, RMII_SHAPE[pin])
    xp = 99.06
    my = s.P("U17", "12")[1]
    vpart(s, "R43", xp, my - 7.62)
    s.rail("+3V3", *s.P("R43", 1))
    vpart(s, "R42", xp, s.P("U17", "15")[1])
    s.rail("GND", *s.P("R42", 2))
    s.text("To the MCU", xm - 12.7, 93.98)

    # --- 25 MHz crystal, load capacitors outside its pins ---
    xc, yc = 114.3, 152.4
    s.place("Y3", xc, yc, ref_at=(xc + 5.08, yc + 5.08), val_at=(xc + 5.08, yc + 7.62))
    (ix, _), (qx, _) = s.P("Y3", 1), s.P("Y3", 3)
    (_, y1), (_, y2) = s.P("U17", "5"), s.P("U17", "4")
    s.w("ETH_XTAL1", (ix - 10.16, yc), (ix, yc), (ix, y1), (s.P("U17", "5")[0], y1))
    # XTAL2 through RS (R254 // R276, 1 kΩ each: 500 Ω) to the crystal: the crystal side is ETH_XTAL2_Y
    yr = yc - 12.7
    vpart(s, "R254", qx, yr)
    vpart(s, "R276", qx + 10.16, yr)
    s.w("ETH_XTAL2", (qx + 10.16, yr), (qx, yr), (qx, y2), (s.P("U17", "4")[0], y2))
    s.w("ETH_XTAL2_Y", s.P("R276", 2), s.P("R254", 2), (qx, yc), (qx + 10.16, yc))
    s.label("ETH_XTAL1", ix + 2.54, y1, 0)
    s.label("ETH_XTAL2", qx + 2.54, y2, 0)
    s.label("ETH_XTAL2_Y", qx + 1.27, yc, 0)
    s.rail("GND", *s.P("Y3", 2))
    for ref, x in (("C70", ix - 10.16), ("C71", qx + 10.16)):
        vpart(s, ref, x, yc)
        s.rail("GND", *s.P(ref, 2))

    # --- supplies: VDDIO on the left rail, VDD1A/VDD2A on the right one, VDDCR up between them ---
    y3, ycr = 68.58, 50.8
    vx = s.P("U17", "9")[0]
    s.w("+3V3", s.P("U17", "9"), (vx, y3), (116.84, y3))
    s.power("+3V3", 116.84, y3, 90)
    for ref, x in (("C77", 129.54), ("C74", 139.7)):
        vpart(s, ref, x, y3)
        s.rail("GND", *s.P(ref, 2))
    ax, bx = s.P("U17", "19")[0], s.P("U17", "1")[0]
    for pin in ("19", "1"):
        px, py = s.P("U17", pin)
        s.w("+3V3", (px, py), (px, y3))
    s.w("+3V3", (ax, y3), (170.18, y3))
    s.rail("+3V3", 170.18, y3)
    for ref, x in (("C75", 160.02), ("C76", 170.18)):
        vpart(s, ref, x, y3)
        s.rail("GND", *s.P(ref, 2))
    cx, cy = s.P("U17", "6")
    s.w("ETH_VDDCR", (cx, cy), (cx, ycr), (129.54, ycr))
    s.label("ETH_VDDCR", 141.0, ycr, 0)
    s.power("PWR_FLAG", 134.62, ycr, 0)
    for ref, x in (("C73", 129.54), ("C72", 139.7)):
        vpart(s, ref, x, ycr)
        s.rail("GND", *s.P(ref, 2))
    s.text("C74 VDDIO, C75 VDD1A, C76 VDD2A, C72/C73 VDDCR\n(1.2 V regulator output): against their pins.",
           20.32, 55.88)
    s.rail("GND", *s.P("U17", "25"))

    # --- line side: pairs fanned out, 49.9 ohm terminations in series across each pair, middle = centre tap ---
    xj, xr, xg = 180.34, 203.2, 226.06
    fan = (("21", 66.04, 0), ("20", 83.82, 2.54), ("23", 93.98, 5.08), ("22", 111.76, None))
    for pin, yt, dx in fan:
        px, py = s.P("U17", pin)
        net = nets[pin]
        if dx is None:
            s.w(net, (px, py), (xg, py))
        else:
            s.w(net, (px, py), (xj + dx, py), (xj + dx, yt), (xg, yt))
        s.glabel(net, xg, yt, 0, "passive")
    for top, bot, ya, tag in (("R35", "R36", 66.04, "tx"), ("R37", "R38", 93.98, "rx")):
        vpart(s, top, xr, ya)
        vpart(s, bot, xr, ya + 10.16)
        my = s.P(top, 2)[1]
        s.w("ETH_CT", (xr, my), (xr, my + 2.54))
        s.w("ETH_CT", (xr, my), (xr + 10.16, my))
        s.glabel("ETH_CT", xr + 10.16, my, 0, "passive", tag)
    s.text("To J3 (PoE sheet)", xg - 2.54, 58.42)
    # centre-tap supply: +3V3 through FB2
    fx, fy = 177.8, 38.1
    s.place("FB2", fx, fy, ref_at=(fx + 2.54, fy - 1.27), val_at=(fx + 2.54, fy + 1.27))
    s.rail("+3V3", *s.P("FB2", 1))
    tx, ty = s.P("FB2", 2)
    s.w("ETH_CT", (tx, ty), (tx, ty + 5.08), (xr + 2.54, ty + 5.08))
    s.glabel("ETH_CT", xr + 2.54, ty + 5.08, 0, "passive", "fb")
    vpart(s, "C78", 190.5, ty + 5.08)
    s.rail("GND", *s.P("C78", 2))

    # --- RBIAS, LEDs (anodes in J3, cathodes to GND on the PoE sheet) ---
    rx, ry = s.P("U17", "24")
    s.w("ETH_RBIAS", (rx, ry), (187.96, ry))
    s.label("ETH_RBIAS", rx + 2.54, ry, 0)
    vpart(s, "R34", 187.96, ry)
    vpart(s, "R275", 187.96, ry + 7.62)                  # 12 kΩ + 100 Ω = 12.1 kΩ
    s.rail("GND", *s.P("R275", 2))
    for pin, yt, dx, r, net in (("3", 139.7, 5.08, "R39", "ETH_LEDL_A"), ("2", 147.32, 2.54, "R40", "ETH_LEDR_A")):
        px, py = s.P("U17", pin)
        s.place(r, 195.58, yt, rot=90, ref_at=(195.58, yt - 4.57), val_at=(195.58, yt - 2.54))
        s.w(nets[pin], (px, py), (170.18 + dx, py), (170.18 + dx, yt), s.P(r, 1))
        s.label(nets[pin], 170.18 + dx + 2.54, yt, 0)
        s.w(net, s.P(r, 2), (xg, yt))
        s.glabel(net, xg, yt, 0, "passive")
    vpart(s, "R41", 185.42, 147.32)
    s.rail("GND", *s.P("R41", 2))
    s.text("LED1 green (link/activity), LED2 yellow (speed).\nR41 pulls LED2/nINTSEL low: REF_CLK Out.",
           172.72, 165.1)


def xlate_power(s, u, ca, cb, top):
    """Translator supplies: VCCA up and left to +3V3, VCCB up and right to TGT_VCC, a 100 nF on each."""
    yt = top - 7.62
    (ax, ay), (bx, by) = s.P(u, "1"), s.P(u, "6" if s.prj.parts[u]["sym"].endswith("1T45DBV") else "8")
    s.w("+3V3", (ax, ay), (ax, yt), (ax - 15.24, yt))
    s.power("+3V3", ax - 15.24, yt, 90)
    s.w("TGT_VCC", (bx, by), (bx, yt), (bx + 15.24, yt))
    s.glabel("TGT_VCC", bx + 15.24, yt, 0, "passive", u)
    for ref, x in ((ca, ax - 10.16), (cb, bx + 10.16)):
        vpart(s, ref, x, yt)
        s.rail("GND", *s.P(ref, 2))


def target(prj):
    s = prj.sheet("Target", "target.kicad_sch",
                  "Target: STDC14 and ESP-Prog connectors, translators, ESD")
    s.text("Target interface", 20.32, 17.78, 2.54, True)
    s.text("FPGA signals (3.3 V) on the left, translated to TGT_VCC, the logic rail the target returns on T_VCC.\n"
           "With TGT_VCC at 0 V the translators are high-Z on both sides. FPGA unconfigured: its IOs "
           "tristated (weak pull-down),\nso the 1 kΩ pull-downs set every DIR to B to A (port not driven) and keep Q5 / Q6 off. nRST "
           "and IO0 open drain, as on the ESP-Prog.\nPort release (TGT_OUT_DIR, TGT_UART_DIR low): U19 / U21 then "
           "drive their A side, so the gateware sets the FPGA pins\nhigh-Z before dropping DIR. TDO: same wire as "
           "SWO, TGT_SWO_3V3 reaches two FPGA pins.", 20.32, 25.4)
    xg, xu, xe = 63.5, 101.6, 154.94
    # SWDIO / SWCLK / TDI keep a label between translator and series resistor: it carries their Frequency
    s.quiet.update({"TGT_UART_TX_B", "TGT_DIR_BUF"})

    def line(net, pin, u, xe_net=None, r=None):
        """FPGA glabel to translator A, or translator B through the series R to a connector label."""
        px, py = s.P(u, pin)
        if px < xu:
            s.w(net, (xg, py), (px, py))
            s.glabel(net, xg, py, 180, "input" if net.startswith(("TGT_SWO", "TGT_UART_RX")) else
                     "bidirectional" if net == "TGT_SWDIO_3V3" else "output")
            return py
        if r:
            s.place(r, px + 12.7, py, rot=90, ref_at=(px + 10.16, py - 2.54), val_at=(px + 15.24, py - 2.54))
            s.w(prj.parts[r]["pins"]["1"], (px, py), s.P(r, 1))
            s.w(xe_net, s.P(r, 2), (xe, py))
        else:
            s.w(xe_net, (px, py), (xe, py))
        s.label(xe_net, xe, py, 0)
        return py

    def pullup(r, x, y_line, below=False):
        """100k between TGT_VCC and the line at y_line, above it (pin 2 on the line) or below (pin 1)."""
        vpart(s, r, x, y_line if below else y_line - 7.62)
        ex, ey = s.P(r, 2 if below else 1)
        s.w("TGT_VCC", (ex, ey), (ex, ey + 2.54 if below else ey - 2.54))
        s.glabel("TGT_VCC", ex, ey + 2.54 if below else ey - 2.54, 270 if below else 90, "passive", r)

    # --- SWDIO: U18, direction from the FPGA ---
    s.place("U18", xu, 66.04, ref_at=(xu + 3.81, 78.74), val_at=(xu + 3.81, 81.28))
    xlate_power(s, "U18", "C79", "C80", 55.88)
    s.power("PWR_FLAG", s.P("U18", "6")[0] + 5.08, 55.88 - 7.62, 0)   # TGT_VCC: the target's rail, J7 pin 3
    line("TGT_SWDIO_3V3", "3", "U18")
    y = line(None, "4", "U18", "TGT_SWDIO", "R45")
    pullup("R49", 142.24, y)
    dy = s.P("U18", "5")[1]
    s.w("TGT_SWDIO_DIR", (xg, dy), s.P("U18", "5"))
    s.glabel("TGT_SWDIO_DIR", xg, dy, 180, "input")
    vpart(s, "R44", 78.74, dy)
    s.rail("GND", *s.P("R44", 2))
    s.rail("GND", *s.P("U18", "2"))

    # --- SWCLK and TDI: U19, A to B ---
    s.place("U19", xu, 114.3, ref_at=(xu + 3.81, 129.54), val_at=(xu + 3.81, 132.08))
    xlate_power(s, "U19", "C81", "C82", 101.6)
    for a, b, net, r in (("2", "7", "TGT_SWCLK", "R46"), ("3", "6", "TGT_TDI", "R47")):
        line(net + "_3V3", a, "U19")
        line(None, b, "U19", net, r)
    # port released (DIR low): B inputs held by R255 (SWCLK low, SWD idle) and R256 (TDI high), beyond the labels
    ysw, ytd = s.P("U19", "7")[1], s.P("U19", "6")[1]
    s.w("TGT_TDI", (xe, ytd), (xe + 7.62, ytd))
    pullup("R256", xe + 7.62, ytd, below=True)
    s.w("TGT_SWCLK", (xe, ysw), (xe + 20.32, ysw))
    vpart(s, "R255", xe + 20.32, ysw)
    s.rail("GND", *s.P("R255", 2))
    s.text("R255 / R256: B inputs defined\nwhile the port is released.", xe + 12.7, ysw - 12.7)
    for u, r, net in (("U19", "R188", "TGT_OUT_DIR"),):
        dy = s.P(u, "5")[1]
        s.w(net, (xg, dy), s.P(u, "5"))
        s.glabel(net, xg, dy, 180, "input")
        vpart(s, r, 78.74, dy)
        s.rail("GND", *s.P(r, 2))
    s.rail("GND", *s.P("U19", "4"))

    # --- SWO and UART RX: U20, B to A ---
    s.place("U20", xu, 165.1, ref_at=(xu + 3.81, 180.34), val_at=(xu + 3.81, 182.88))
    xlate_power(s, "U20", "C83", "C84", 152.4)
    for a, b, net in (("2", "7", "TGT_SWO"), ("3", "6", "TGT_UART_RX")):
        line(net + "_3V3", a, "U20")
        line(None, b, "U20", net)
    # A side idle high with no target supply (U20 high-Z on both sides): R195 above SWO, R196 below UART RX
    vpart(s, "R195", 71.12, s.P("U20", "2")[1] - 7.62)
    s.rail("+3V3", *s.P("R195", 1))
    vpart(s, "R196", 71.12, s.P("U20", "3")[1])
    s.rail("+3V3", *s.P("R196", 2), drop=7.62, up=False)     # symbol name clear of R196
    s.text("R193-R196: target unpowered, translators\nhigh-Z on both sides. External pulls: the LPF\n"
           "ones only exist once the FPGA is configured.", 20.32, 187.96)
    pullup("R50", 137.16, s.P("U20", "7")[1])
    pullup("R51", 147.32, s.P("U20", "6")[1], below=True)
    s.w("GND", s.P("U20", "5"), (86.36, s.P("U20", "5")[1]))
    s.rail("GND", 86.36, s.P("U20", "5")[1])
    s.rail("GND", *s.P("U20", "4"))

    # --- UART TX: U21, A to B ---
    s.place("U21", xu, 213.36, ref_at=(xu + 3.81, 226.06), val_at=(xu + 3.81, 228.6))
    xlate_power(s, "U21", "C85", "C86", 203.2)
    line("TGT_UART_TX_3V3", "3", "U21")
    y = line(None, "4", "U21", "TGT_UART_TX", "R48")
    pullup("R257", 137.16, y)
    dy = s.P("U21", "5")[1]
    s.w("TGT_UART_DIR", (xg, dy), s.P("U21", "5"))
    s.glabel("TGT_UART_DIR", xg, dy, 180, "input")
    vpart(s, "R189", 78.74, dy)
    s.rail("GND", *s.P("R189", 2))
    s.rail("GND", *s.P("U21", "2"))

    # --- nRST and IO0: open drain ---
    for q, r, net, yq in (("Q5", "R53", "TGT_NRST", 246.38), ("Q6", "R54", "TGT_IO0", 271.78)):
        s.place(q, xu, yq, ref_at=(xu + 6.35, yq - 1.27), val_at=(xu + 6.35, yq + 1.27))
        gx, gy = s.P(q, 1)
        s.w(net + "_3V3", (xg, gy), (gx, gy))
        s.glabel(net + "_3V3", xg, gy, 180, "output")
        vpart(s, r, 78.74, gy)
        s.rail("GND", *s.P(r, 2))
        dx, dyy = s.P(q, 3)
        s.w(net, (dx, dyy), (dx, dyy - 2.54), (xe, dyy - 2.54))
        s.label(net, xe, dyy - 2.54, 0)
        s.rail("GND", *s.P(q, 2))
        if net == "TGT_NRST":                                # U54 B input defined with no target pull-up
            pullup("R258", 147.32, dyy - 2.54)
    s.text("Gate high: line pulled low.\nR53/R54 keep the lines released\nwhile the FPGA is unconfigured.",
           119.38, 254.0)

    # --- RTCK and nRST read back by the FPGA: U54, B to A ---
    ux, uy = 294.64, 231.14
    s.place("U54", ux, uy, ref_at=(ux + 3.81, uy + 16.51), val_at=(ux + 3.81, uy + 19.05))
    xlate_power(s, "U54", "C158", "C159", uy - 12.7)
    # A side: pull-downs R193 (RTCK, left of the nRST label) and R194 (nRST: unpowered target = held in reset)
    for pin, net, r, xr, xl in (("2", "TGT_RTCK_3V3", "R193", 45.72, 55.88), ("3", "TGT_NRST_IN", "R194", 12.7, 15.24)):
        px, py = s.P("U54", pin)
        s.w(net, (px, py), (px - xl, py))
        s.glabel(net, px - xl, py, 180, "input")
        vpart(s, r, px - xr, py)
        s.rail("GND", *s.P(r, 2))
    px, py = s.P("U54", "5")
    s.w("GND", (px, py), (px - 5.08, py))
    s.rail("GND", px - 5.08, py)
    s.rail("GND", *s.P("U54", "4"))
    bx, by = s.P("U54", "7")
    s.w("TGT_RTCK", (bx, by), (bx + 25.4, by))
    s.label("TGT_RTCK", bx + 25.4, by, 0)
    vpart(s, "R190", bx + 20.32, by)
    s.rail("GND", *s.P("R190", 2))
    nx, ny = s.P("U54", "6")
    s.w("TGT_NRST", (nx, ny), (nx + 5.08, ny))
    s.label("TGT_NRST", nx + 5.08, ny, 0, tag="u54")
    s.text("RTCK and nRST to the FPGA: LVC inputs take 5.5 V\nwhatever TGT_VCC; R190 defines an unwired RTCK.",
           ux - 60.96, uy + 22.86)

    # --- STDC14 pin 2: copy of the SWDIO direction ---
    bx, by = 215.9, 66.04
    s.place("U22", bx, by, ref_at=(bx + 3.81, by + 12.7), val_at=(bx + 3.81, by + 15.24))
    ix, iy = s.P("U22", 2)
    s.w("TGT_SWDIO_DIR", (ix - 12.7, iy), (ix, iy))
    s.glabel("TGT_SWDIO_DIR", ix - 12.7, iy, 180, "input", "buf")
    ox, oy = s.P("U22", 1)
    s.w("GND", (ox, oy), (ox, oy - 5.08), (ox + 7.62, oy - 5.08))
    s.rail("GND", ox + 7.62, oy - 5.08)
    vx, vy = s.P("U22", 5)
    s.w("+3V3", (vx, vy), (vx, vy - 7.62), (vx - 12.7, vy - 7.62))
    s.power("+3V3", vx - 12.7, vy - 7.62, 90)
    vpart(s, "C87", vx - 7.62, vy - 7.62)
    s.rail("GND", *s.P("C87", 2))
    s.rail("GND", *s.P("U22", 3))
    yx, yy = s.P("U22", 4)
    s.place("R52", yx + 7.62, yy, rot=90, ref_at=(yx + 5.08, yy - 2.54), val_at=(yx + 10.16, yy - 2.54))
    s.w("TGT_DIR_BUF", (yx, yy), s.P("R52", 1))
    s.w("TGT_DIR_OUT", s.P("R52", 2), (yx + 20.32, yy))
    s.label("TGT_DIR_OUT", yx + 20.32, yy, 0)
    s.text("STDC14 pin 2, as on the STLINK-V3SET:\nhigh when the probe drives SWDIO.\nLimit: always driven "
           "through R52,\neven with the port released.", 190.5, 86.36)

    # --- target VCC sense ---
    rx, ry = 203.2, 111.76
    s.w("TGT_VCC", (rx, ry), (rx, ry - 2.54))
    s.glabel("TGT_VCC", rx, ry - 2.54, 90, "passive", "sense")
    vpart(s, "R55", rx, ry)
    vpart(s, "R56", rx, ry + 7.62)
    s.rail("GND", *s.P("R56", 2))
    s.w("VTREF_SENSE", (rx, ry + 7.62), (rx + 22.86, ry + 7.62))
    s.glabel("VTREF_SENSE", rx + 22.86, ry + 7.62, 0, "output")
    vpart(s, "C88", rx + 10.16, ry + 7.62)
    s.rail("GND", *s.P("C88", 2))
    s.text("T_VCC sense, ADC PF11 (5.5 V -> 2.75 V).\nAlso discharges TGT_VCC with no target.", 190.5, 139.7)

    # --- ESD at the connectors ---
    for u, y in (("U23", 165.1), ("U24", 205.74), ("U55", 246.38)):
        s.place(u, 215.9, y, ref_at=(222.25, y + 12.7), val_at=(222.25, y + 15.24))
        for pin in ("1", "2", "4", "5"):
            if pin not in prj.parts[u]["pins"]:
                continue
            px, py = s.P(u, pin)
            ex = px - 5.08 if px < 215.9 else px + 5.08
            net = prj.parts[u]["pins"][pin]
            s.w(net, (px, py), (ex, py))
            if net == "TGT_VCC":                            # U55: the target rail, a global net on this sheet
                s.glabel(net, ex, py, 180 if ex < px else 0, "passive", u)
            else:
                s.label(net, ex, py, 180 if ex < px else 0)
        s.rail("GND", *s.P(u, "3"))

    # --- connectors ---
    jx, jy = 317.5, 127.0
    s.place("J7", jx, jy, ref_at=(jx, jy - 12.7), val_at=(jx, jy - 10.16))
    nets = prj.parts["J7"]["pins"]
    for pin in ("2", "4", "6", "8", "10", "12", "14"):
        px, py = s.P("J7", pin)
        s.w(nets[pin], (px, py), (px + 5.08, py))
        s.label(nets[pin], px + 5.08, py, 0)
    for pin, shape in (("1", "input"), ("3", "passive")):
        px, py = s.P("J7", pin)
        s.w(nets[pin], (px, py), (px - 15.24, py))
        s.glabel(nets[pin], px - 15.24, py, 180, shape, "J7")
    px, py = s.P("J7", "13")
    s.w(nets["13"], (px, py), (px - 15.24, py))
    s.label(nets["13"], px - 15.24, py, 180)
    gx = s.P("J7", "5")[0] - 5.08
    for pin in ("5", "7"):
        px, py = s.P("J7", pin)
        s.w("GND", (px, py), (gx, py))
    s.w("GND", (gx, s.P("J7", "5")[1]), (gx, jy), (gx - 5.08, jy))
    s.power("GND", gx - 5.08, jy, 270, show=False)   # pins 9 and 11 below: ground symbol on its side
    px, py = s.P("J7", "9")
    s.w("TGT_RTCK", (px, py), (px - 17.78, py))
    s.label("TGT_RTCK", px - 17.78, py, 180, tag="J7")
    # pin 11 GNDDetect: pull-up beyond the labels, 1 kΩ in series to the FPGA
    px, py = s.P("J7", "11")
    xd = px - 35.56
    s.place("R192", px - 45.72, py, rot=270, ref_at=(px - 45.72, py - 2.54), val_at=(px - 45.72, py + 2.54))
    s.w("TGT_DETECT", (px, py), s.P("R192", 1))
    s.label("TGT_DETECT", px - 27.94, py, 0)
    vpart(s, "R191", xd, py - 7.62)
    s.rail("+3V3", *s.P("R191", 1))
    s.w("TGT_DETECT_N", s.P("R192", 2), (px - 55.88, py))
    s.glabel("TGT_DETECT_N", px - 55.88, py, 180, "output")
    s.text("J7 STDC14 (STLINK-V3). A 10-pin Cortex\ntarget plugs on pins 3-12. Pin 9 RTCK to U54,\n"
           "pin 11 GNDDetect: low = target seated; the FPGA\npin is bidirectional, the firmware may drive it\n"
           "low (0.3 V through R192 against R191).", 294.64, 88.9)

    kx, ky = 317.5, 180.34
    s.place("J8", kx, ky, ref_at=(kx, ky - 7.62), val_at=(kx, ky - 5.08))
    nets = prj.parts["J8"]["pins"]
    for pin in ("1", "3", "5"):
        px, py = s.P("J8", pin)
        s.w(nets[pin], (px, py), (px - 10.16, py))
        s.label(nets[pin], px - 10.16, py, 180)
    px, py = s.P("J8", "2")
    s.w("TGT_VCC", (px, py), (px + 15.24, py))
    s.glabel("TGT_VCC", px + 15.24, py, 0, "passive", "J8")
    px, py = s.P("J8", "6")
    s.w("TGT_IO0", (px, py), (px + 5.08, py))
    s.label("TGT_IO0", px + 5.08, py, 0)
    px, py = s.P("J8", "4")
    s.w("GND", (px, py), (px + 20.32, py))
    s.rail("GND", px + 20.32, py)
    s.text("J8 ESP-Prog PROG: EN, VDD, ESP_TXD,\nGND, ESP_RXD, IO0. Same lines as J7:\none connector at a time.",
           294.64, 195.58)
    s.text("TGT_VSUP: target supply sheet.", 294.64, 147.32)


def tgt_supply(prj):
    s = prj.sheet("Target supply", "tgt_supply.kicad_sch",
                  "Target supply: TPS63020 buck-boost set by DAC, INA226 monitor")
    s.text("TARGET SUPPLY", 20.32, 17.78, 2.54, True)
    s.text("+5V -> TGT_VSUP 1.4-5.2 V (5.44 V worst case), 1 A limit enforced by the firmware from the INA226.\n"
           "TGT_VSET (DAC1_OUT1) injects into the FB node: 0 V -> 5.29 V, 3.3 V -> 1.17 V, ~1 mV per step "
           "(hardware/sim/tgt_vsup.py).\nFirmware: set the DAC before EN, DAC buffer on, ramp the setpoint, stay "
           "within 1.65-5.04 V; DAC pin high-Z -> 4.67 V. PS/SYNC low: power save,\nthe converter never sinks current from a "
           "back-driving target. PG unused. INA226 at 0x45 on I2C4.\n"
           "Layout: input capacitors against VIN/PGND, FB divider next to pin 2 (GND), shunt with Kelvin traces.",
           20.32, 25.4)
    ux, uy = 116.84, 91.44
    s.place("U25", ux, uy, ref_at=(ux - 12.7, uy + 15.24), val_at=(ux - 12.7, uy + 17.78))
    x0 = 40.64

    # --- input: +5V row on top, bus down to VIN, VIN, VINA ---
    yt, xb = uy - 33.02, ux - 20.32
    s.rail("+5V", x0, yt)
    s.w("+5V", (x0, yt), (xb, yt), (xb, s.P("U25", 1)[1]))
    for pin in ("10", "11", "1"):
        px, py = s.P("U25", pin)
        s.w("+5V", (px, py), (xb, py))
    for i, ref in enumerate(("C89", "C90", "C91")):
        x = x0 + 12.7 + 15.24 * i
        s.w("+5V", (x, yt), (x, yt + 2.54))
        vpart(s, ref, x, yt + 2.54)
        s.rail("GND", *s.P(ref, 2))
    s.text("C91: VINA bypass, against pin 1", x0 + 30.48, yt - 7.62)

    # --- enable (pulled low), PS/SYNC to ground, ground pins ---
    ex, ey = s.P("U25", 12)
    s.glabel("TGT_VSUP_EN", x0, ey, 180, "input")
    s.w("TGT_VSUP_EN", (x0, ey), (ex, ey))
    s.w("TGT_VSUP_EN", (x0 + 20.32, ey), (x0 + 20.32, ey + 2.54))
    vpart(s, "R60", x0 + 20.32, ey + 2.54)
    s.rail("GND", *s.P("R60", 2))
    px, py = s.P("U25", 13)
    s.w("GND", (px, py), (px - 2.54, py))
    s.rail("GND", px - 2.54, py)
    for pin in ("2", "15"):
        s.rail("GND", *s.P("U25", pin))

    # --- inductor across L1 / L2 ---
    yj, yl = uy - 17.78, uy - 22.86
    s.place("L4", ux, yl, rot=90, ref_at=(ux, yl - 7.62), val_at=(ux, yl - 5.08))
    for a, b, lp in (("8", "9", 1), ("6", "7", 2)):
        (xa, ya), (xb2, _) = s.P("U25", a), s.P("U25", b)
        net = prj.parts["U25"]["pins"][a]
        s.w(net, s.P("U25", b), (xb2, yj), (xa, yj))
        outer = xa if lp == 1 else xb2
        s.w(net, (xa, ya), (xa, yj))
        s.w(net, (outer, yj), (outer, yl), s.P("L4", lp))
        s.label(net, outer, yj, 180 if lp == 1 else 0)

    # --- output: VOUT bus, FB divider, ceramics, shunt ---
    yo = s.P("U25", 4)[1]
    xr, xf, xfb = ux + 20.32, ux + 27.94, ux + 17.78
    s.w("TGT_VSUP_REG", s.P("U25", 5), (xr, s.P("U25", 5)[1]), (xr, yo))
    caps = [ux + 38.1 + 15.24 * i for i in range(4)]
    xs = ux + 99.06
    s.place("R61", xs, yo, rot=90, ref_at=(xs - 2.54, yo + 3.81), val_at=(xs + 2.54, yo + 3.81))
    s.w("TGT_VSUP_REG", s.P("U25", 4), (xr, yo), (xf, yo), *[(x, yo) for x in caps], s.P("R61", 1))
    s.label("TGT_VSUP_REG", caps[-1], yo, 0)
    for x, ref in zip(caps, ("C92", "C93", "C94", "C174")):
        s.w("TGT_VSUP_REG", (x, yo), (x, yo + 2.54))
        vpart(s, ref, x, yo + 2.54)
        s.rail("GND", *s.P(ref, 2))
    s.w("TGT_VSUP_REG", (xf, yo), (xf, yo + 2.54))
    vpart(s, "R57", xf, yo + 2.54)
    vpart(s, "R58", xf, yo + 10.16)
    s.rail("GND", *s.P("R58", 2))
    ym = yo + 10.16
    fx, fy = s.P("U25", 3)
    assert abs(fy - ym) < 0.01, (fy, ym)
    s.w("TGSUP_FB", (fx, fy), (xfb, fy), (xf, ym))

    # --- DAC injection, from the left under the converter ---
    yi = uy + 25.4
    xR = ux - 12.7
    s.place("R59", xR, yi, rot=90, ref_at=(xR - 2.54, yi - 2.54), val_at=(xR + 2.54, yi - 2.54))
    s.w("TGSUP_FB", (xfb, ym), (xfb, yi), s.P("R59", 2))
    s.glabel("TGT_VSET", x0, yi, 180, "input")
    xr8 = x0 + 12.7                                      # R178 isolates the DAC buffer from C95
    s.place("R178", xr8, yi, rot=90, ref_at=(xr8 - 2.54, yi - 2.54), val_at=(xr8 + 2.54, yi - 2.54))
    s.w("TGT_VSET", (x0, yi), s.P("R178", 1))
    s.w("TGT_VSET_F", s.P("R178", 2), s.P("R59", 1))
    s.w("TGT_VSET_F", (x0 + 25.4, yi), (x0 + 25.4, yi + 2.54))
    vpart(s, "C95", x0 + 25.4, yi + 2.54)
    s.rail("GND", *s.P("C95", 2))
    s.text("From DAC1_OUT1 (PA4)", x0 - 12.7, yi + 5.08)

    # --- shunt output, INA226 ---
    xe, xB = ux + 152.4, ux + 106.68
    s.w("TGT_VSUP", s.P("R61", 2), (xB, yo), (xB + 10.16, yo), (xe, yo))
    s.glabel("TGT_VSUP", xe, yo, 0, "output")
    s.text("To J7 pin 1 (Target sheet)", xe - 5.08, yo - 7.62)
    s.w("TGT_VSUP", (xB + 10.16, yo), (xB + 10.16, yo + 2.54))
    vpart(s, "C97", xB + 10.16, yo + 2.54)
    s.rail("GND", *s.P("C97", 2))
    xi, yn = ux + 124.46, yo + 30.48
    s.place("U26", xi, yn, ref_at=(xi + 5.08, yn + 15.24), val_at=(xi + 5.08, yn + 17.78))
    bx, by = s.P("U26", 8)
    s.w("TGT_VSUP", (bx, by), (xB, by), (xB, yo))
    for pin, net in (("10", "TGT_VSUP_REG"), ("9", "TGT_VSUP")):   # Kelvin sense, from the shunt pads
        px, py = s.P("U26", pin)
        s.w(net, (px, py), (px - 7.62, py))
        if net == "TGT_VSUP":
            s.glabel(net, px - 7.62, py, 180, "output", "U26")
        else:
            s.label(net, px - 7.62, py, 180)
    vx, vy = s.P("U26", 6)
    yv = vy - 7.62
    s.w("+3V3", (vx, vy), (vx, yv), (vx + 22.86, yv), (vx + 22.86, yv + 2.54))
    s.rail("+3V3", vx, yv)
    vpart(s, "C96", vx + 22.86, yv + 2.54)
    s.rail("GND", *s.P("C96", 2))
    s.rail("GND", *s.P("U26", 7))
    (a1x, a1y), (a0x, a0y) = s.P("U26", 1), s.P("U26", 2)
    s.w("+3V3", (a0x, a0y), (a0x + 2.54, a0y), (a0x + 2.54, a1y))
    s.w("+3V3", (a1x, a1y), (a1x + 2.54, a1y))
    s.rail("+3V3", a1x + 2.54, a1y)
    xg = xi + 35.56
    # I2C4 pull-ups hang from +3V3; the SCL one stands past the SDA label so it crosses no wire.
    for pin, net, shape, ref, xr, xl in (("4", "SYS_SDA", "bidirectional", "R63", xg - 5.08, xg),
                                         ("5", "SYS_SCL", "input", "R64", xg + 15.24, xg + 17.78)):
        px, py = s.P("U26", pin)
        s.w(net, (px, py), (xl, py))
        s.glabel(net, xl, py, 0, shape)
        vpart(s, ref, xr, py - 7.62)
        s.rail("+3V3", *s.P(ref, 1))
    px, py = s.P("U26", 3)
    ya = yn + 20.32
    s.w("INA_ALERT", (px, py), (px + 5.08, py), (px + 5.08, ya), (px + 15.24, ya), (xg, ya))
    s.glabel("INA_ALERT", xg, ya, 0, "output")
    vpart(s, "R62", px + 15.24, ya - 7.62)
    s.rail("+3V3", *s.P("R62", 1))
    s.text("Address 0x45 (A1 = A0 = VS)", xi - 7.62, yn + 22.86)


def fmc_link(prj):
    s = prj.sheet("Core FMC link", "core_fmc.kicad_sch", "Core: MCU to FPGA link, FMC 16-bit multiplexed, probe pads")
    s.text("CORE: MCU-FPGA LINK", 20.32, 17.78, 2.54, True)
    s.text("FMC bank 1, synchronous multiplexed PSRAM mode, 16 bits (DS13313, RM0468): FMC_AD0-15, FMC_NL (address valid),\n"
           "FMC_NE1, FMC_NOE, FMC_NWE, FMC_NWAIT (kept, Thomas 11/12/2026), FMC_CLK continuous to PCLKT2_0 (pin 90):\n"
           "50 / 66.7 MHz without PLL, 100 MHz with PLL 2. Point to point: the nets join the Core MCU and Core FPGA sheets\n"
           "by their global labels; parts: R261 (FMC_CLK series), R259 (NWAIT pull-up). Layout: this link is the reusable\n"
           "part of the routing (keep it compact). Also between MCU and FPGA: FPGA_REFCLK (MCO2, 50 MHz, R262 series, PLL 1\n"
           "input pin 69), PPS, FPGA_IRQ, and the slave SPI configuration (FPGA_CCLK, FPGA_MOSI, FPGA_MISO, FPGA_SN,\n"
           "FPGA_PROGRAMN, FPGA_INITN, FPGA_DONE).",
           20.32, 25.4)
    pads = {s.prj.parts[r]["pins"]["1"]: r for r in s.prj.parts if r.startswith("TP")}
    for k, net in enumerate(n for n in RESCUE if n.startswith("FMC_")):
        probe_pad(s, pads[net], 76.2, 76.2 + 7.62 * k)
    s.text("Probe pads, first spin (bottom side): FMC_CLK, NE1, NWAIT\nand one data bit, timing measured at the MCU.",
           50.8, 66.04)
    # --- clocks from the MCU: 33 Ω series at the MCU pin, the _IN net runs to the FPGA ---
    xg, xr, xo = 165.1, 177.8, 193.04
    for k, (net, r) in enumerate(zip(SERIES_AT_MCU, ("R261", "R262"))):
        y = 76.2 + 10.16 * k
        s.place(r, xr, y, rot=90, ref_at=(xr - 2.54, y - 2.54), val_at=(xr + 2.54, y - 2.54))
        s.w(net, (xg, y), s.P(r, 1))
        s.glabel(net, xg, y, 180, "input", "series")
        s.w(net + "_IN", s.P(r, 2), (xo, y))
        s.glabel(net + "_IN", xo, y, 0, "output")
    s.text("R261 / R262: 33 Ω series, layout at the MCU pin\n(FMC_CLK PD3, FPGA_REFCLK PC9), as R26 on CCLK.", xg - 17.78, 63.5)
    # --- NWAIT: pull-up, inactive while the FPGA is unconfigured ---
    y = 109.22
    s.glabel("FMC_NWAIT", xg, y, 180, "output", "pu")
    s.w("FMC_NWAIT", (xg, y), (xr, y))
    vpart(s, "R259", xr, y - 7.62)
    s.rail("+3V3", *s.P("R259", 1))
    s.text("R259 4.7 kΩ: NWAIT high (inactive) before DONE, 2.6 V against\nthe 150 µA pull-down: an FMC access does "
           "not stall.\nFirmware rule: WAITPOL = 0 (NWAIT active low).", xg - 17.78, y + 5.08)


def nand(prj):
    s = prj.sheet("Core NAND", "core_nand.kicad_sch", "Core: W25N01KV SPI NAND on OCTOSPI1")
    s.text("CORE: NAND FLASH", 20.32, 17.78, 2.54, True)
    s.text("128 MB SPI NAND on OCTOSPI1: standalone images, SWD / SWO trace records, FPGA bitstream (provisional choice:\n"
           "two copies with a CRC). Read through the page buffer, no memory mapping.", 20.32, 25.4)

    # --- QSPI flash: every signal on the left; IO2 / IO3 step down so their pull-ups cross nothing ---
    ux, uy, xg = 106.68, 78.74, 63.5
    s.text("Standalone image flash (OCTOSPI1)", 40.64, 45.72, 1.524, True)
    s.place("U27", ux, uy, ref_at=(ux + 3.81, uy - 15.24), val_at=(ux + 3.81, uy + 15.24))
    shapes = {"FLASH_NCS": "input", "FLASH_CLK": "input"}
    for pin in ("1", "6", "5", "2"):
        px, py = s.P("U27", pin)
        net = prj.parts["U27"]["pins"][pin]
        s.w(net, (px, py), (xg, py))
        s.glabel(net, xg, py, 180, shapes.get(net, "bidirectional"))
    for pin, xb, yb in (("3", 91.44, 99.06), ("7", 93.98, 116.84)):
        px, py = s.P("U27", pin)
        net = prj.parts["U27"]["pins"][pin]
        s.w(net, (px, py), (xb, py), (xb, yb), (xg, yb))
        s.glabel(net, xg, yb, 180, "bidirectional")
    for ref, x, y in (("R65", 81.28, s.P("U27", 1)[1]), ("R66", 78.74, 99.06), ("R67", 78.74, 116.84)):
        vpart(s, ref, x, y - 7.62)
        s.rail("+3V3", *s.P(ref, 1))
    vx, vy = s.P("U27", 8)
    s.w("+3V3", (vx, vy), (vx, vy - 7.62), (vx + 15.24, vy - 7.62), (vx + 15.24, vy - 5.08))
    s.rail("+3V3", vx, vy - 7.62)
    vpart(s, "C98", vx + 15.24, vy - 5.08)
    s.rail("GND", *s.P("C98", 2))
    s.rail("GND", *s.P("U27", 4))
    s.rail("GND", *s.P("U27", 9))
    s.text("R65: deselected until OCTOSPI1 runs.\nR66 / R67: /WP and /HOLD off in SPI mode.", 40.64, 124.46)


def ui_field(prj):
    s = prj.sheet("UI and field bus", "ui_field.kicad_sch", "UI, CAN FD / RS-485 field bus")
    s.quiet.update({"LED_STATUS_A", "LED_PASS_A", "LED_FAIL_A", "LED_LINK_A", "LED_SPARE_A", "FIELD_TERM"})
    s.text("USER INTERFACE, FIELD BUS", 20.32, 17.78, 2.54, True)
    s.text("Standalone programming: image in the NAND (Core NAND sheet), GO starts it, PASS / FAIL / buzzer report it, STOP cuts the target.\n"
           "Field bus on J9: CAN FD (U28) or RS-485 (U29), picked by FIELD_SEL_485 (low = CAN, also the reset state).",
           20.32, 25.4)

    # --- buttons: 10k, 100 nF debounce, level out to the MCU on the right. GO: switch to +3V3 (above the
    # line), pull-down, and R24 to BOOT0; STOP: switch to GND (below the line), pull-up ---
    s.text("Buttons", 40.64, 137.16, 1.524, True)
    for sw, r, cf, net, yb, high in (("SW2", "R68", "C99", "GO_BTN", 147.32, True),
                                     ("SW3", "R69", "C100", "STOP_BTN", 180.34, False)):
        if high:
            s.place(sw, 55.88, yb - 5.08, rot=270, ref_at=(59.69, yb - 6.35), val_at=(59.69, yb - 3.81))
            s.rail("+3V3", *s.P(sw, 1))
            s.w(net, s.P(sw, 2), (106.68, yb))
            vpart(s, r, 71.12, yb)
            s.rail("GND", *s.P(r, 2))
            vpart(s, "R24", 96.52, yb)
            s.glabel("BOOT0", *s.P("R24", 2), 270, "output")
        else:
            s.place(sw, 55.88, yb + 5.08, rot=270, ref_at=(59.69, yb + 3.81), val_at=(59.69, yb + 6.35))
            s.rail("GND", *s.P(sw, 2))
            s.w(net, s.P(sw, 1), (106.68, yb))
            vpart(s, r, 71.12, yb - 7.62)
            s.rail("+3V3", *s.P(r, 1))
        s.glabel(net, 106.68, yb, 0, "output")
        vpart(s, cf, 86.36, yb)
        s.rail("GND", *s.P(cf, 2))

    # --- LEDs: driver on the left (sinks), anodes to a +3V3 bus on the right ---
    s.text("Indicators", 40.64, 200.66, 1.524, True)
    xb, rows = 106.68, [210.82 + 11.43 * i for i in range(5)]
    for d, r, y in zip(("D10", "D11", "D12", "D13", "D14"), ("R70", "R71", "R72", "R186", "R187"), rows):
        s.place(d, 76.2, y, ref_at=(76.2, y - 3.81), val_at=(76.2, y + 3.81))
        kx, ky = s.P(d, 1)
        net = prj.parts[d]["pins"]["1"]
        s.w(net, (kx, ky), (53.34, y))
        s.glabel(net, 53.34, y, 180, "input")
        if r:
            s.place(r, 93.98, y, rot=270, ref_at=(93.98, y - 2.54), val_at=(93.98, y + 2.54))
            s.w(net + "_A", s.P(d, 2), s.P(r, 2))
            s.w("+3V3", s.P(r, 1), (xb, y))
        else:
            s.w("+3V3", s.P(d, 2), (xb, y))
    s.w("+3V3", (xb, rows[0]), (xb, rows[-1]))
    s.rail("+3V3", xb, rows[0])
    s.text("D12: MCU (PA10). D10, D11, D13, D14: FPGA bank 8 (pins 50, 52,\n44, 45), dark until DONE. All active low, "
           "1 kΩ, ~1.3 mA.\nGO_BTN: FPGA pin 41, and BOOT0 through R24.", 40.64, 266.7)

    # --- buzzer: +5V through R73, coil and flyback diode, low-side MOSFET ---
    s.text("Buzzer", 160.02, 45.72, 1.524, True)
    xc = 190.5
    vpart(s, "R73", xc, 50.8)
    s.rail("+5V", *s.P("R73", 1))
    s.place("D15", 177.8, 66.04, rot=270, ref_at=(162.56, 64.77), val_at=(162.56, 67.31))
    s.place("BZ1", xc + 2.54, 66.04, ref_at=(xc + 7.62, 64.77), val_at=(xc + 7.62, 67.31))
    kx, ky = s.P("D15", 1)
    ax, ay = s.P("D15", 2)
    s.w("BUZ_P", s.P("R73", 2), s.P("BZ1", 1))
    s.w("BUZ_P", (kx, ky), (xc, ky))
    s.place("Q7", xc - 2.54, 81.28, ref_at=(xc + 3.81, 80.01), val_at=(xc + 3.81, 82.55))
    s.w("BUZ_N", s.P("BZ1", 2), s.P("Q7", 3))
    s.w("BUZ_N", (ax, ay), (xc, ay))
    s.rail("GND", *s.P("Q7", 2))
    gx, gy = s.P("Q7", 1)
    s.w("BUZZER", (gx, gy), (160.02, gy))
    s.glabel("BUZZER", 160.02, gy, 180, "input")
    vpart(s, "R74", 170.18, gy)
    s.rail("GND", *s.P("R74", 2))
    s.text("FPGA PWM (pin 40) sets the tone;\nnever left high (R73 sized for the tone).", 160.02, 101.6)

    # --- field bus: CAN FD and RS-485 transceivers on one H / L pair, termination, ESD, J9 ---
    s.text("Field bus", 236.22, 45.72, 1.524, True)
    tx, ty, xl = 299.72, 76.2, 264.16
    s.place("U28", tx, ty, ref_at=(tx + 3.81, ty + 12.7), val_at=(tx + 3.81, ty + 15.24))
    px, py = s.P("U28", 1)
    s.w("FIELD_TX", (px, py), (xl, py))
    s.glabel("FIELD_TX", xl, py, 180, "input")
    vpart(s, "R253", xl + 12.7, py - 7.62)              # TXD recessive while PB9 and the FPGA pin are high-Z
    s.rail("+3V3", *s.P("R253", 1))
    px, py = s.P("U28", 4)
    s.w("CAN_RXD", (px, py), (px - 5.08, py))
    s.label("CAN_RXD", px - 5.08, py, 180)
    px, py = s.P("U28", 5)
    s.w("+3V3", (px, py), (px - 15.24, py))
    s.power("+3V3", px - 15.24, py, 90)                 # left of the CAN_RXD label: its text rises past RXD
    px, py = s.P("U28", 8)
    s.w("FIELD_SEL_485", (px, py), (xl, py))
    s.glabel("FIELD_SEL_485", xl, py, 180, "input")
    vpart(s, "R76", xl + 7.62, py)
    s.rail("GND", *s.P("R76", 2))
    vx, vy = s.P("U28", 3)
    s.w("+3V3", (vx, vy), (vx, 53.34), (vx + 10.16, 53.34))
    s.rail("+3V3", vx, 53.34)
    vpart(s, "C101", vx + 10.16, 53.34)
    s.rail("GND", *s.P("C101", 2))
    vpart(s, "C102", vx - 10.16, 53.34)
    s.rail("+3V3", *s.P("C102", 1))
    s.rail("GND", *s.P("C102", 2))
    s.rail("GND", *s.P("U28", 2))

    yh, xj = 55.88, 393.7
    hx, hy = s.P("U28", 7)
    s.w("FIELD_H", (hx, hy), (hx + 5.08, hy), (hx + 5.08, yh), (xj - 5.08, yh))
    s.label("FIELD_H", hx + 10.16, yh, 0)
    lx, ly = s.P("U28", 6)
    s.w("FIELD_L", (lx, ly), (381.0, ly), (381.0, yh + 2.54), (xj - 5.08, yh + 2.54))
    s.label("FIELD_L", lx + 10.16, ly, 0)
    vpart(s, "R77", 330.2, yh)
    s.place("SW4", 335.28, yh + 10.16, ref_at=(335.28, yh + 15.24), val_at=(335.28, yh + 17.78))
    s.w("FIELD_TERM", s.P("R77", 2), s.P("SW4", 2))
    s1x, s1y = s.P("SW4", 1)
    s.w("FIELD_L", (s1x, s1y), (s1x + 2.54, s1y), (s1x + 2.54, ly))
    s.place("D16", 355.6, yh + 7.62, ref_at=(365.76, yh + 7.62), val_at=(365.76, yh + 10.16))
    s.w("FIELD_H", s.P("D16", 1), (s.P("D16", 1)[0], yh))
    d2x, d2y = s.P("D16", 2)
    s.w("FIELD_L", (d2x, d2y), (d2x + 5.08, d2y), (d2x + 5.08, ly))
    s.rail("GND", *s.P("D16", 3))
    s.place("J9", xj, yh + 2.54, ref_at=(xj + 2.54, yh - 5.08), val_at=(xj + 2.54, yh - 2.54))
    gx, gy = s.P("J9", 3)
    s.w("GND", (gx, gy), (gx - 5.08, gy))
    s.rail("GND", gx - 5.08, gy)
    s.text("SW4 on 1-2: 120 R across H / L\n(set at both ends of the bus only).", 320.04, 88.9)
    s.text("D16: 24 V, H / L to GND.", 345.44, 81.28)

    # RS-485: same pair, reached by label (a second wire pair would cross the first)
    rx, ry = 299.72, 129.54
    s.place("U29", rx, ry, ref_at=(rx + 3.81, ry + 17.78), val_at=(rx + 3.81, ry + 20.32))
    px, py = s.P("U29", 1)
    s.w("RS485_RO", (px, py), (px - 10.16, py))
    s.label("RS485_RO", px - 10.16, py, 180)
    px, py = s.P("U29", 2)
    s.w("GND", (px, py), (px - 2.54, py))
    s.power("GND", px - 2.54, py, 270, show=False)      # /RE low: receiver always on
    px, py = s.P("U29", 3)
    s.w("RS485_DE", (px, py), (236.22, py))
    s.glabel("RS485_DE", 236.22, py, 180, "input")
    vpart(s, "R75", 241.3, py)
    s.rail("GND", *s.P("R75", 2))
    px, py = s.P("U29", 4)
    s.w("FIELD_TX", (px, py), (xl, py))
    s.glabel("FIELD_TX", xl, py, 180, "input", "U29")
    for pin, net in (("6", "FIELD_H"), ("7", "FIELD_L")):
        px, py = s.P("U29", pin)
        s.w(net, (px, py), (px + 7.62, py))
        s.label(net, px + 7.62, py, 0, "U29")
    vx, vy = s.P("U29", 8)
    s.w("+3V3", (vx, vy), (vx, vy - 7.62), (vx - 10.16, vy - 7.62))
    s.rail("+3V3", vx, vy - 7.62)
    vpart(s, "C103", vx - 10.16, vy - 7.62)
    s.rail("GND", *s.P("C103", 2))
    s.rail("GND", *s.P("U29", 5))
    s.text("Receiver always on; DE (PG15) drives the bus.", rx - 12.7, ry + 25.4)

    # RX mux: one MCU input (PB8) for either receiver
    mx, my = 246.38, 172.72
    s.place("U30", mx, my, ref_at=(mx + 3.81, my - 10.16), val_at=(mx + 3.81, my + 10.16))
    for pin, net in (("3", "CAN_RXD"), ("1", "RS485_RO")):
        px, py = s.P("U30", pin)
        s.w(net, (px, py), (px - 10.16, py))
        s.label(net, px - 10.16, py, 180, "U30")
    px, py = s.P("U30", 6)
    s.w("FIELD_SEL_485", (px, py), (px - 17.78, py))
    s.glabel("FIELD_SEL_485", px - 17.78, py, 180, "input", "U30")
    px, py = s.P("U30", 4)
    s.w("FIELD_RX", (px, py), (px + 15.24, py))
    s.glabel("FIELD_RX", px + 15.24, py, 0, "output")
    vx, vy = s.P("U30", 5)
    s.w("+3V3", (vx, vy), (vx, vy - 12.7), (vx + 10.16, vy - 12.7))
    s.rail("+3V3", vx, vy - 12.7)
    vpart(s, "C104", vx + 10.16, vy - 12.7)
    s.rail("GND", *s.P("C104", 2))
    s.rail("GND", *s.P("U30", 2))
    s.text("S low (reset): CAN_RXD; S high: RS485_RO.", mx - 20.32, my + 15.24)


SHIELD_SHAPE = {"SYNC_IN": "input", "SYNC_OUT": "output", "SHIELD_OE_N": "output", "SHIELD_SWCLK": "output",
                "SHIELD_UART_TX": "output", "SHIELD_UART_RX": "input", "SHIELD_RESET_N": "output",
                "SHIELD_PRESENT_N": "input"}


def shield(prj):
    s = prj.sheet("Shield", "shield.kicad_sch", "Shield headers: J_SHIELD_IO, J_SHIELD_SVC, series resistors, ESD",
                  paper="A2")
    s.text("Shield headers", 20.32, 17.78, 2.54, True)
    s.text("FPGA signals on the left, 33 Ω between the FPGA and the ESD on every line (_J: header side).\n"
           "I²C, reset (open drain) and presence: 33 Ω on the FPGA side of their pull-ups. ESD on all 37 lines.\n"
           "Pinout: hardware/connectors.csv. +3V3_OUT and +5V_OUT: shield power sheet.", 20.32, 25.4)
    parts = prj.parts
    direct = SVC_DIRECT

    def end(net, x, y, rot, tag):
        """Net leaving a wire end at the ESD or the headers: every one is a header-side (_J) local label."""
        s.label(net, x, y, rot, tag)

    # --- series resistors: glabel, 33 Ω, header-side label ---
    xg, xr, xl = 45.72, 66.04, 86.36
    by_net = {parts[r]["pins"]["1"]: r for r in parts if parts[r]["value"] == "33"}
    for k, net in enumerate(SHIELD_IOS + SVC_SERIES):
        r = by_net[net]
        y = 50.8 + 5.08 * k + (10.16 if k >= len(SHIELD_IOS) else 0)
        s.place(r, xr, y, rot=90, ref_at=(xr - 2.54, y - 2.54), val_at=(xr + 2.54, y - 2.54))
        s.w(net, (xg, y), s.P(r, 1))
        s.glabel(net, xg, y, 180, SHIELD_SHAPE.get(net, "bidirectional"))
        s.w(net + "_J", s.P(r, 2), (xl, y))
        s.label(net + "_J", xl, y, 0)
    s.text("Series 33 Ω at the header: IO 0-15 R78-R93, IO 16-25 R197-R206,\nservices R94-R100; I²C, reset, presence R263-R266 (below).", xg - 20.32, 40.64)

    # --- I2C, reset, presence: 33 Ω on the FPGA side, pull-up on the header side (_J) ---
    for k, (net, r) in enumerate(zip(direct, ("R101", "R102", "R103", "R104"))):
        y = 289.56 + 17.78 * k
        rs, xs = by_net[net], xg + 10.16
        s.place(rs, xs, y, rot=90, ref_at=(xs - 2.54, y - 2.54), val_at=(xs + 2.54, y - 2.54))
        s.w(net, (xg, y), s.P(rs, 1))
        s.glabel(net, xg, y, 180, SHIELD_SHAPE.get(net, "bidirectional"))
        s.w(net + "_J", s.P(rs, 2), (xl, y))
        s.label(net + "_J", xl, y, 0)
        vpart(s, r, xr, y - 7.62)
        if r == "R104":
            s.rail("+3V3", *s.P(r, 1))
        else:
            px, py = s.P(r, 1)
            s.w("+3V3_OUT", (px, py), (px, py - 2.54), (px + 7.62, py - 2.54))
            s.glabel("+3V3_OUT", px + 7.62, py - 2.54, 0, "passive", f"pu-{r}")
    s.text("I2C pull-ups 2 kΩ (as I2C4); RESET_N 4.7 kΩ (beats the 150 µA\nconfiguration pull-down: 2.6 V); "
           "presence 10 kΩ. The shield ties\nPRESENT_N to ground. SCL, SDA and RESET_N pulled to +3V3_OUT:\n"
           "no back-power into an unpowered shield.",
           xg - 20.32, 353.06)
    # --- idle-high pull-ups on the probe side of the 33 Ω (FPGA unconfigured): UART TX, SWDIO ---
    x0 = 127.0
    for k, (net, r) in enumerate((("SHIELD_UART_TX", "R250"), ("SHIELD_SWDIO", "R251"))):
        y = 289.56 + 17.78 * k
        s.glabel(net, x0, y, 180, SHIELD_SHAPE.get(net, "bidirectional"), "pu")
        s.w(net, (x0, y), (x0 + 12.7, y))
        vpart(s, r, x0 + 12.7, y - 7.62)
        px, py = s.P(r, 1)
        s.w("+3V3_OUT", (px, py), (px, py - 2.54), (px + 7.62, py - 2.54))
        s.glabel("+3V3_OUT", px + 7.62, py - 2.54, 0, "passive", f"pu-{r}")
    s.text("UART TX and SWDIO idle high while the FPGA is\nunconfigured (150 µA pull-down: 2.6 V), on +3V3_OUT.\n"
           "SWCLK and SYNC_OUT stay low with no pull: no edge\n(SYNC_OUT low accepted, 11/12/2026).", x0 - 20.32, 320.04)

    # --- ESD, flow-through at the headers: three columns of four arrays ---
    for k, u in enumerate(SHIELD_ESD):
        ex, ey = 152.4 + 88.9 * (k // 4), 63.5 + 38.1 * (k % 4)
        s.place(u, ex, ey, ref_at=(ex + 6.35, ey + 12.7), val_at=(ex + 6.35, ey + 15.24))
        for pin in ("1", "2", "4", "5"):
            net = parts[u]["pins"].get(pin)
            if net is None:
                continue
            px, py = s.P(u, pin)
            qx = px - 5.08 if px < ex else px + 5.08
            s.w(net, (px, py), (qx, py))
            end(net, qx, py, 180 if qx < px else 0, u)
        s.rail("GND", *s.P(u, "3"))
    s.text("ESD at the headers (TPD4E05U06, flow-through).", 129.54, 43.18)

    # --- headers ---
    def header(j, x, y, npins):
        top = npins // 2 * 1.27 + 3.81
        s.place(j, x, y, ref_at=(x, y - top), val_at=(x, y - top + 2.54))
        nets = parts[j]["pins"]
        px1 = s.P(j, "1")[0]
        gx = px1 - 5.08
        run = []                                             # odd pins grounded from pin 1: one bus
        for p in range(1, npins + 1, 2):
            if nets[str(p)] != "GND":
                break
            run.append(p)
        if len(run) < 2:
            run = []
        else:
            for p in run:
                s.w("GND", s.P(j, str(p)), (gx, s.P(j, str(p))[1]))
            s.w("GND", (gx, s.P(j, str(run[0]))[1]), (gx, s.P(j, str(run[-1]))[1]))
            ym = s.P(j, str(run[len(run) // 2]))[1]
            s.w("GND", (gx, ym), (gx - 2.54, ym))
            s.power("GND", gx - 2.54, ym, 270, show=False)
        for p in range(1, npins + 1):
            net = nets[str(p)]
            px, py = s.P(j, str(p))
            left = px < x
            if p in run:
                continue
            if net == "GND":
                s.w("GND", (px, py), (px - 2.54 if left else px + 2.54, py))
                s.power("GND", px - 2.54 if left else px + 2.54, py, 270 if left else 90, show=False)
            elif net in ("+3V3_OUT", "+5V_OUT", "VIN_EXT_P"):
                qx = px - 12.7 if left else px + 12.7
                s.w(net, (px, py), (qx, py))
                s.glabel(net, qx, py, 180 if left else 0, "passive", f"{j}-{p}")
            elif left:
                s.w(net, (px, py), (px - 5.08, py))
                end(net, px - 5.08, py, 180, j)
            else:                                            # second of two adjacent global labels: further out
                qx = px + (27.94 if net in ("SHIELD_SDA", "SHIELD_PRESENT_N") else 5.08)
                s.w(net, (px, py), (qx, py))
                end(net, qx, py, 0, j)

    header("J10", 457.2, 114.3, 40)
    header("J11", 457.2, 243.84, 34)
    s.text("J10 J_SHIELD_IO, IDC 2 x 20 (LAIL-SI-2.54-2X20P-ZC), 26 IOs:\nground, IO, IO, ground... on the ribbon "
           "(pins 1, 4, ..., 37, 40\ngrounded): every IO has a ground beside it.\n"
           "2 x 20 against the 2 x 17 of the Bornier bus: a ribbon cannot\ngo to the wrong header.", 419.1, 157.48)
    s.text("J11 J_SHIELD_SVC: services, then +3V3_OUT,\n+5V_OUT (0.5 A per pin), VIN_EXT both ways (F2).",
           434.34, 271.78)
    # F2: 2 A fuse between VIN_EXT_P and the J11 VIN_EXT pins (VIN_EXT_SH)
    fy, fx = 297.18, 421.64
    s.place("F2", fx, fy, rot=90, ref_at=(fx - 2.54, fy - 5.08), val_at=(fx - 2.54, fy - 2.54))
    s.w("VIN_EXT_P", (fx - 15.24, fy), s.P("F2", 1))
    s.glabel("VIN_EXT_P", fx - 15.24, fy, 180, "passive", "F2")
    s.w("VIN_EXT_SH", s.P("F2", 2), (fx + 15.24, fy))
    s.label("VIN_EXT_SH", fx + 15.24, fy, 0)
    s.text("F2 12H1200C, 2 A 63 V: the ribbon VIN_EXT pins, fused whichever side\nfeeds (shield into the probe, "
           "or J1 out to the shield; ~1.3 A budget).", fx - 15.24, fy + 5.08)


def handler(prj):
    s = prj.sheet("Handler", "handler.kicad_sch", "Isolated handler port: two inputs, four outputs, optocouplers")
    parts = prj.parts
    s.quiet.update({f"HANDLER_IN{i}_LED" for i in range(2)} | {f"HANDLER_OUT{i}_LED" for i in range(4)})
    s.text("Handler port", 20.32, 17.78, 2.54, True)
    s.text("Test handler or machine interface: two isolated 5-24 V inputs, four isolated open-collector outputs, all on "
           "FPGA IOs\n(HANDLER_IN0-1 bank 3, HANDLER_OUT0-2 bank 3, HANDLER_OUT3 bank 8). The Pmod ports are gone "
           "(decision of 11/12/2026).", 20.32, 25.4)

    # --- handler: two inputs, four outputs, all through LTV-817S ---
    xg2, xc = 266.7, 320.04
    s.text("Handler port (isolated)", xg2 - 7.62, 33.02, 1.8, True)
    for i, (u, rin, d, rpu) in enumerate((("U64", "R229", "D22", "R231"), ("U65", "R230", "D23", "R232"))):
        n, yo = f"HANDLER_IN{i}", 63.5 + 33.02 * i
        # mirrored: fields are right-justified, they end at their anchor
        s.place(u, xc, yo, mirror="y", ref_at=(xc + 2.54, yo - 7.62), val_at=(xc + 15.24, yo + 7.62))
        cx, cy = s.P(u, 4)
        s.w(n, (cx, cy), (xg2, cy))
        s.glabel(n, xg2, cy, 180, "output")
        vpart(s, rpu, xg2 + 17.78, cy - 7.62)
        s.rail("+3V3", *s.P(rpu, 1))
        exx, eyy = s.P(u, 3)
        s.w("GND", (exx, eyy), (exx - 5.08, eyy))
        s.rail("GND", exx - 5.08, eyy)
        ax, ay = s.P(u, 1)
        s.place(rin, ax + 15.24, ay, rot=270, ref_at=(ax + 15.24, ay - 2.54), val_at=(ax + 15.24, ay + 2.54))
        s.w(n + "_LED", (ax, ay), s.P(rin, 2))
        s.w(n + "_EXT", s.P(rin, 1), (ax + 27.94, ay))
        s.label(n + "_EXT", ax + 27.94, ay, 0)
        kx, ky = s.P(u, 2)
        s.w("HANDLER_IN_COM", (kx, ky), (kx + 27.94, ky))
        s.label("HANDLER_IN_COM", kx + 27.94, ky, 0, u if i else "")
        s.place(d, ax + 5.08, yo, rot=270, ref_at=(ax + 10.16, yo + 6.35), val_at=(ax + 10.16, yo + 8.89))
        dk, da = s.P(d, 1), s.P(d, 2)
        s.w(n + "_LED", dk, (dk[0], ay))
        s.w("HANDLER_IN_COM", da, (da[0], ky))
        # LED shunt (threshold ~3.3 V) beside the antiparallel diode, pin 1 on the anode row
        rp, xp = ("R268", "R269")[i], ax + 10.16
        s.place(rp, xp, yo, rot=0 if ay < ky else 180, show_value=True,
                ref_at=(xp - 2.54, min(ay, ky) - 6.35), val_at=(xp - 2.54, min(ay, ky) - 3.81))
        s.w(n + "_LED", s.P(rp, 1), (xp, ay))
        s.w("HANDLER_IN_COM", s.P(rp, 2), (xp, ky))
    s.text("Inputs: 3.3-24 V between INx and IN_COM, LED through 4.7 kΩ 1206 (250 mW), shunted by\n"
           "3.3 kΩ (R268 / R269): activation ~2.75 V typical, inactive below ~2.1 V (VF ~0.9-1.0 V, fig. 4).\n"
           "3.3 V: 0.23 mA in the LED, ~0.14 mA collector (CTR ~60 %, fig. 5) against the 70 µA of the\n"
           "47 kΩ pull-up: margin 1.9; 5 V: 5.3 (rank C >= 200 % at 5 mA, the curve 118 %: pessimistic).\n"
           "24 V: 4.9 mA in R229 / R230, 111 mW (< 125 mW); 163 mW at 28.8 V. D22 / D23 take a\n"
           "reversed input. Debounce / glitch filter: in the gateware.", xg2 - 7.62, 112.52)
    for i, (u, r) in enumerate(zip(("U66", "U67", "U68", "U69"), ("R233", "R234", "R235", "R236"))):
        n, yo = f"HANDLER_OUT{i}", 142.24 + 22.86 * i
        s.place(u, xc, yo, ref_at=(xc - 2.54, yo - 7.62), val_at=(xc - 2.54, yo + 7.62))
        ax, ay = s.P(u, 1)
        s.place(r, ax - 15.24, ay, rot=90, ref_at=(ax - 15.24, ay - 2.54), val_at=(ax - 15.24, ay + 2.54))
        s.w(n, (xg2, ay), s.P(r, 1))
        s.glabel(n, xg2, ay, 180, "input")
        s.w(n + "_LED", s.P(r, 2), (ax, ay))
        kx, ky = s.P(u, 2)
        s.w("GND", (kx, ky), (kx - 5.08, ky))
        s.rail("GND", kx - 5.08, ky)
        cx, cy = s.P(u, 4)
        s.w(n + "_EXT", (cx, cy), (cx + 20.32, cy))
        s.label(n + "_EXT", cx + 20.32, cy, 0)
        exx, eyy = s.P(u, 3)
        s.w("HANDLER_OUT_COM", (exx, eyy), (exx + 20.32, eyy))
        s.label("HANDLER_OUT_COM", exx + 20.32, eyy, 0, u if i else "")
    s.text("Outputs: open collector to OUT_COM, 35 V max (VCEO), 50 mA abs. max.\nIF ~9.5 mA (220 Ω): >= 10 mA "
           "guaranteed (CTR >= 200 % at IF = 5 mA).\nFPGA unconfigured: pin high-Z, LED off, output open.",
           xg2 - 7.62, 233.68)
    jx, jy = 381.0, 109.22                            # mirrored: pins on the right, toward the machine
    s.place("J15", jx, jy, mirror="y", ref_at=(jx + 2.54, jy - 12.7), val_at=(jx + 2.54, jy - 10.16))
    for p, net in parts["J15"]["pins"].items():
        px, py = s.P("J15", p)
        left = px < jx
        ex = px - 5.08 if left else px + 5.08
        s.w(net, (px, py), (ex, py))
        s.label(net, ex, py, 180 if left else 0, "J15")
    s.text("J15: KF2EDGR-3.5-8P pluggable header\n(plug KF2EDGK-3.5-8P). Inputs 1-3,\noutputs 4-8. No link "
           "between the\ncommons and the probe ground:\nHANDLER net class, 0.6 mm.", jx - 12.7, jy + 15.24)


def shield_supply(prj):
    s = prj.sheet("Shield supply", "shield_supply.kicad_sch",
                  "Shield supply: eFuses and INA226 monitors")
    s.text("SHIELD SUPPLY", 20.32, 17.78, 2.54, True)
    s.text("Two limits: the eFuse ceiling set by ILM (2.04 A, 1.04 A, ±7.5 %), and the firmware budget from the "
           "INA226 below it (EN dropped on overrun).\nOvercurrent is limited, not flagged: FLT goes low on thermal "
           "shutdown only, then the eFuse retries on its own.\n3V3_OUT comes on with SHIELD_PRESENT_N (ID EEPROM), "
           "5V_OUT after a valid descriptor. Enables pulled low: off in reset and bootloader.",
           20.32, 25.4)
    x0 = 40.64
    rails = (("U38", "U39", "+5V", "SH5V_RAW", "+5V_OUT", "5V", "R106", "R105", "C105", "R107", "R108", "C106",
              "C107", "C108", 81.28, "Address 0x40 (A1 = A0 = GND)"),
             ("U40", "U41", "+3V3_AUX", "SH3V3_RAW", "+3V3_OUT", "3V3", "R110", "R109", "C109", "R111", "R112",
              "C110", "C111", "C112", 182.88, "Address 0x44 (A1 = VS, A0 = GND)"))
    for u, ina, src, raw, out, tag, rilm, rs, cdv, ren, rflt, cin, cout, cina, uy, addr in rails:
        ux = 101.6
        s.place(u, ux, uy, ref_at=(ux - 10.16, uy - 15.24), val_at=(ux - 10.16, uy - 12.7))
        # --- input: source row on top, bus down to the two IN pins ---
        yt, xb = uy - 17.78, ux - 20.32
        s.rail(src, x0, yt)
        s.w(src, (x0, yt), (xb, yt), (xb, uy - 5.08))
        for pin in ("3", "4"):
            px, py = s.P(u, pin)
            s.w(src, (px, py), (xb, py))
        s.w(src, (x0 + 12.7, yt), (x0 + 12.7, yt + 2.54))
        vpart(s, cin, x0 + 12.7, yt + 2.54)
        s.rail("GND", *s.P(cin, 2))
        # --- enable (pulled low), dVdt capacitor, ground pins ---
        en = f"EFUSE_{tag}_EN"
        ex, ey = s.P(u, 2)
        s.glabel(en, x0, ey, 180, "input")
        s.w(en, (x0, ey), (ex, ey))
        s.w(en, (x0 + 7.62, ey), (x0 + 7.62, ey + 2.54))
        vpart(s, ren, x0 + 7.62, ey + 2.54)
        s.rail("GND", *s.P(ren, 2))
        dx, dy = s.P(u, 1)
        s.w(f"EFUSE_{tag}_DVDT", (dx, dy), (dx - 10.16, dy))
        vpart(s, cdv, dx - 10.16, dy)
        s.label(f"EFUSE_{tag}_DVDT", dx - 10.16, dy, 180)
        s.rail("GND", *s.P(cdv, 2))
        for pin in ("8", "9"):
            s.rail("GND", *s.P(u, pin))
        # --- current limit resistor, fault line with its pull-up ---
        lx, ly = s.P(u, 7)
        s.w(f"EFUSE_{tag}_ILM", (lx, ly), (lx + 5.08, ly))
        vpart(s, rilm, lx + 5.08, ly)
        s.rail("GND", *s.P(rilm, 2))
        flt = f"EFUSE_{tag}_FLT"
        fx, fy = s.P(u, 6)
        s.w(flt, (fx, fy), (ux + 40.64, fy))
        s.glabel(flt, ux + 40.64, fy, 0, "output")
        vpart(s, rflt, ux + 25.4, fy - 7.62)
        s.rail("+3V3", *s.P(rflt, 1))
        # --- output: raised row, shunt, output capacitor, global label ---
        ox, oy = s.P(u, 5)
        yo, xs, xe = uy - 17.78, ux + 50.8, ux + 127.0
        s.w(raw, (ox, oy), (ox + 2.54, oy), (ox + 2.54, yo))
        s.place(rs, xs, yo, rot=90, ref_at=(xs - 2.54, yo - 3.81), val_at=(xs + 2.54, yo - 3.81))
        s.w(raw, (ox + 2.54, yo), s.P(rs, 1))
        s.label(raw, ox + 12.7, yo, 0)
        xc, xB = xs + 15.24, xs + 25.4
        s.w(out, s.P(rs, 2), (xc, yo), (xB, yo), (xe, yo))
        s.glabel(out, xe, yo, 0, "output")
        s.w(out, (xc, yo), (xc, yo + 2.54))
        vpart(s, cout, xc, yo + 2.54)
        s.rail("GND", *s.P(cout, 2))
        ina_monitor(s, ina, cina, raw, out, ux + 96.52, uy + 20.32, xB, yo, addr)


def ina_monitor(s, ina, cina, raw, out, xi, yi, xB, yo, addr, raw_global=False):
    """INA226 at (xi, yi): Vbus tapped on the output row at xB, Kelvin sense across the shunt, I2C4 out."""
    s.place(ina, xi, yi, ref_at=(xi + 5.08, yi + 15.24), val_at=(xi + 5.08, yi + 17.78))
    bx, by = s.P(ina, 8)
    s.w(out, (bx, by), (xB, by), (xB, yo))
    for pin, net in (("10", raw), ("9", out)):
        px, py = s.P(ina, pin)
        s.w(net, (px, py), (px - 7.62, py))
        if net == out or raw_global:
            s.glabel(net, px - 7.62, py, 180, "output" if net == out else "bidirectional", ina)
        else:
            s.label(net, px - 7.62, py, 180, ina)
    a1, a0 = s.prj.parts[ina]["pins"]["1"], s.prj.parts[ina]["pins"]["2"]
    vx, vy = s.P(ina, 6)
    yv = vy - 7.62
    xc = vx + (33.02 if a0 == "+3V3" else 22.86)   # clear of the A0 supply arrow
    s.w("+3V3", (vx, vy), (vx, yv), (xc, yv), (xc, yv + 2.54))
    s.rail("+3V3", vx, yv)
    vpart(s, cina, xc, yv + 2.54)
    s.rail("GND", *s.P(cina, 2))
    s.rail("GND", *s.P(ina, 7))
    (a1x, a1y), (a0x, a0y) = s.P(ina, 1), s.P(ina, 2)
    if a1 == "+3V3":
        s.w("+3V3", (a1x, a1y), (a1x + 2.54, a1y))
        s.rail("+3V3", a1x + 2.54, a1y)
    elif a0 == "GND":
        s.w("GND", (a1x, a1y), (a1x + 2.54, a1y), (a1x + 2.54, a0y))
    else:
        s.w("GND", (a1x, a1y), (a1x + 5.08, a1y))
        s.power("GND", a1x + 5.08, a1y, 90, show=False)
    if a0 == "+3V3":
        s.w("+3V3", (a0x, a0y), (a0x + 12.7, a0y))
        s.power("+3V3", a0x + 12.7, a0y, 270)
    else:
        s.w("GND", (a0x, a0y), (a0x + 5.08, a0y))
        s.power("GND", a0x + 5.08, a0y, 90, show=False)
    xg = xi + 35.56
    for pin, net, shape in (("4", "SYS_SDA", "bidirectional"), ("5", "SYS_SCL", "input"),
                            ("3", "INA_ALERT", "output")):
        px, py = s.P(ina, pin)
        s.w(net, (px, py), (xg, py))
        s.glabel(net, xg, py, 0, shape, ina)
    s.text(addr, xi - 7.62, yi + 22.86)


def local_bus(prj):
    s = prj.sheet("Local bus", "local_bus.kicad_sch",
                  "Local bus: IDC 2 x 17 ribbon to the Bornier modules, +3V3_BUS and VIN_BUS switches")
    s.text("LOCAL BUS", 20.32, 17.78, 2.54, True)
    s.text("Ribbon to the Bornier extension modules, pinout and terminations identical to Bornier. SPI2 at 8 MHz, "
           "mode 0; CS0-CS11 shifted by each module;\nLATCH on TIM2_CH1; OE active low. Series 49.9 Ω at the source "
           "(RB_: ribbon side); pulls keep every line defined while the MCU pins are not configured.",
           20.32, 25.4)
    parts = prj.parts

    def on(net, prefix, value=None):
        return sorted((r for r in parts if r.startswith(prefix) and net in parts[r]["pins"].values()
                       and (value is None or parts[r]["value"] == value)), key=lambda r: int(r[1:]))

    # --- signal rows: global label, pull, series 49.9 Ω, ribbon-side label ---
    series = [f"CS{i}" for i in range(12)] + ["LATCH", "OE", "SCK", "MOSI"]
    rows = series + ["IRQ", "SDA", "SCL", "MISO"]
    y0, pitch = 50.8, 5.08
    for k, sig in enumerate(rows):
        y = y0 + pitch * k
        if sig.startswith("CS") and int(sig[2:]) >= BUS_CS_MCU:
            # not wired to the MCU: pull-up on the ribbon side only, module deselected
            net = f"RB_{sig}"
            pull = next(r for r in on(net, "R"))
            s.place(pull, 80.01, y, rot=270, show_ref=False, show_value=False)    # pin 1 (RB_) on the right
            px, py = s.P(pull, 2)
            s.w("+3V3_BUS", (px, py), (px - 2.54, py))
            s.label("+3V3_BUS", px - 2.54, py, 180, tag=f"pu-{sig}")
            s.w(net, s.P(pull, 1), (93.98, y))
            s.label(net, 93.98, y)
            continue
        net = f"BUS_{sig}"
        shape = "output" if sig in ("MISO", "IRQ") else "bidirectional" if sig == "SDA" else "input"
        end = 76.2 if sig in series else 50.8
        s.w(net, (40.64, y), (end, y))
        s.glabel(net, 40.64, y, 180, shape)
        pull = next(r for r in on(net, "R") if parts[r]["value"] != "49.9")
        kind = "GND" if "GND" in parts[pull]["pins"].values() else "+3V3_BUS"
        s.place(pull, 57.15, y + 2.54, rot=90, show_ref=False, show_value=False)
        s.w(net, (50.8, y), (50.8, y + 2.54), s.P(pull, 1))
        if kind == "GND":
            s.power(kind, *s.P(pull, 2), 90, show=False)
        else:
            px, py = s.P(pull, 2)
            s.w(kind, (px, py), (px + 2.54, py))
            s.label(kind, px + 2.54, py, 0, tag=f"pu-{sig}")
        if sig in series:
            r1, *r2 = on(net, "R", "49.9")
            s.place(r1, 80.01, y, rot=90, show_ref=False, show_value=False)
            s.w(f"RB_{sig}", s.P(r1, 2), (93.98, y))
            if r2:                                              # SCK, MOSI, LATCH: 2 x 49.9 in parallel
                s.place(r2[0], 80.01, y + 2.54, rot=90, show_ref=False, show_value=False)
                s.w(net, (76.2, y), s.P(r2[0], 1))
                s.w(f"RB_{sig}", s.P(r1, 2), s.P(r2[0], 2))
            s.label(f"RB_{sig}", 93.98, y)
    s.text("CS0-CS5 from the MCU. CS6-CS11 not wired to the MCU (decision of 11/12/2026, decoder later):\n"
           "R141-R146 hold them high on the ribbon side, modules deselected.\n"
           "Pull-ups 10 kΩ to +3V3_BUS on CS0-CS11, LATCH, OE, IRQ (R135-R148, R168);\n"
           "2 kΩ on SDA, SCL (R172-R173): no back-power into the modules with the rail off.\n"
           "Pull-downs 100 kΩ on SCK, MOSI, MISO (R169-R171): SPI mode 0 idle;\n"
           " MISO tri-stated with no module selected.\n"
           "Series 49.9 Ω R149-R154 (CS0-CS5), R161-R164; SCK, MOSI, LATCH: second 49.9 Ω in parallel\n"
           "(R165-R167), 25 Ω for the multipoint edges.", 20.32, y0 + pitch * len(rows) + 2.54)

    # --- ESD, flow-through at the header ---
    esds = ["U47", "U48", "U49", "U50", "U51"]   # the ribbon ESD arrays (circuit.py, local bus block)
    s.text("ESD of every ribbon line\nat the header (TPD4E05U06).", 134.62, 48.26)
    for k, u in enumerate(esds):
        ex, ey = 147.32, 66.04 + 30.48 * k
        s.place(u, ex, ey, ref_at=(ex + 6.35, ey + 12.7), val_at=(ex + 6.35, ey + 15.24))
        for pin in ("1", "2", "4", "5"):
            px, py = s.P(u, pin)
            net = parts[u]["pins"][pin]
            qx = px - 5.08 if px < ex else px + 5.08
            s.w(net, (px, py), (qx, py))
            rot = 180 if qx < px else 0
            if net.startswith("BUS_"):
                s.glabel(net, qx, py, rot, "bidirectional", u)
            else:
                s.label(net, qx, py, rot, u)
        s.rail("GND", *s.P(u, "3"))

    # --- header ---
    j, jx, jy = "J12", 218.44, 109.22
    s.place(j, jx, jy, ref_at=(jx - 2.54, jy - 29.21), val_at=(jx - 2.54, jy - 26.67))
    for p, net in parts[j]["pins"].items():
        px, py = s.P(j, p)
        left = px < jx
        d = -7.62 if left else 7.62
        if net == "GND":
            s.w(net, (px, py), (px + d / 3, py))
            s.power("GND", px + d / 3, py, 270 if left else 90, show=False)
        elif net.startswith("BUS_"):
            s.w(net, (px, py), (px + d, py))
            s.glabel(net, px + d, py, 180 if left else 0, "bidirectional", j)
        else:
            s.w(net, (px, py), (px + d, py))
            s.label(net, px + d, py, 180 if left else 0, j)
    s.text("Ribbon conductor n = pin n. CS0-CS11 on pins 1-12; every other\nline on an even pin facing a ground; "
           "+VIN_BUS1/2 on pins 33-34,\ntheir only neighbour a ground (pin 32).", jx - 20.32, jy + 27.94)

    # --- +3V3_BUS: TPS2553 ---
    ux, uy, x0 = 294.64, 71.12, 251.46
    s.text("+3V3_BUS: TPS2553, 505-616 mA limit; FAULT low (LED on) while in current limit.\n"
           "EN pulled low: off in reset and bootloader. A short leaves the probe +3V3 up.", x0, 40.64)
    s.place("U44", ux, uy, ref_at=(ux - 10.16, uy - 8.89), val_at=(ux - 10.16, uy + 10.16))
    ix, iy = s.P("U44", 1)
    yr = iy - 10.16
    s.w("+3V3", (ix, iy), (ix - 5.08, iy), (ix - 5.08, yr), (x0 + 12.7, yr))
    s.rail("+3V3", x0 + 12.7, yr)
    s.w("+3V3", (ix - 15.24, yr), (ix - 15.24, yr + 2.54))
    vpart(s, "C127", ix - 15.24, yr + 2.54)
    s.rail("GND", *s.P("C127", 2))
    ex, ey = s.P("U44", 3)
    s.glabel("BUS_3V3_EN", x0, ey, 180, "input")
    s.w("BUS_3V3_EN", (x0, ey), (ex, ey))
    s.w("BUS_3V3_EN", (x0 + 10.16, ey), (x0 + 10.16, ey + 2.54))
    vpart(s, "R128", x0 + 10.16, ey + 2.54)
    s.rail("GND", *s.P("R128", 2))
    s.rail("GND", *s.P("U44", 2))
    lx, ly = s.P("U44", 5)
    s.w("U44_ILIM", (lx, ly), (lx + 5.08, ly), (lx + 5.08, ly + 2.54))
    vpart(s, "R127", lx + 5.08, ly + 2.54)
    s.rail("GND", *s.P("R127", 2))
    fx, fy = s.P("U44", 4)
    s.w("BUS_3V3_FLT", (fx, fy), (fx + 48.26, fy))
    s.glabel("BUS_3V3_FLT", fx + 48.26, fy, 0, "output")
    vpart(s, "R133", fx + 12.7, fy - 7.62)
    s.rail("+3V3", *s.P("R133", 1))
    xl = fx + 30.48
    s.place("D19", xl, fy - 3.81, rot=90, ref_at=(xl + 12.7, fy - 6.35), val_at=(xl + 12.7, fy - 3.81))
    vpart(s, "R134", xl, fy - 17.78)
    s.w("U44_LED", s.P("R134", 2), s.P("D19", 2))
    s.rail("+3V3", *s.P("R134", 1))
    ox, oy = s.P("U44", 6)
    yo = fy - 27.94
    s.w("+3V3_BUS", (ox, oy), (ox + 2.54, oy), (ox + 2.54, yo), (ox + 63.5, yo))
    s.label("+3V3_BUS", ox + 63.5, yo)
    s.w("+3V3_BUS", (ox + 50.8, yo), (ox + 50.8, yo + 2.54))
    vpart(s, "C128", ox + 50.8, yo + 2.54)
    s.rail("GND", *s.P("C128", 2))

    # --- +VIN_BUS1, +VIN_BUS2: TPS27S100B ---
    s.text("+VIN_BUS1, +VIN_BUS2: VIN_BUS on ribbon pins 33 and 34, one TPS27S100B per pin, 525 mA limit\n"
           "(4.7 kΩ, TI minimum 0.5 A), auto-retry. DIAG_EN high: IMON and protections always on.\n"
           "IMON = I/500 from each switch, joined on one 2 kΩ load; half to PF7: 0.96 A -> 1.92 V, fault 2.15-2.45 V.",
           x0, 106.68)
    for u, out, en, rl, cin, cout, uy in (("U45", "+VIN_BUS1", "VIN_BUS1_EN", "R129", "C129", "C130", 142.24),
                                          ("U46", "+VIN_BUS2", "VIN_BUS2_EN", "R130", "C131", "C132", 205.74)):
        s.place(u, ux, uy, ref_at=(ux + 2.54, uy + 15.24), val_at=(ux + 2.54, uy + 17.78))
        yt = uy - 15.24
        xb = s.P(u, 9)[0] - 5.08
        for p in (9, 10, 11, 12):
            s.w("VIN_BUS", s.P(u, p), (xb, s.P(u, p)[1]))
        s.w("VIN_BUS", (xb, s.P(u, 12)[1]), (xb, yt), (x0, yt))
        s.glabel("VIN_BUS", x0, yt, 180, "input", u)
        s.w("VIN_BUS", (xb - 12.7, yt), (xb - 12.7, yt + 2.54))
        vpart(s, cin, xb - 12.7, yt + 2.54)
        s.rail("GND", *s.P(cin, 2))
        ex, ey = s.P(u, 3)
        s.glabel(en, x0, ey, 180, "input")
        s.w(en, (x0, ey), (ex, ey))
        dx, dy = s.P(u, 14)
        s.w("+3V3", (dx, dy), (dx - 7.62, dy))
        s.power("+3V3", dx - 7.62, dy, 90)
        s.rail("GND", *s.P(u, 2))
        s.rail("GND", *s.P(u, 17))
        xo = s.P(u, 5)[0] + 5.08
        for p in (5, 6, 7, 8):
            s.w(out, s.P(u, p), (xo, s.P(u, p)[1]))
        s.w(out, (xo, s.P(u, 8)[1]), (xo, yt), (xo + 45.72, yt))
        s.label(out, xo + 45.72, yt)
        s.w(out, (xo + 15.24, yt), (xo + 15.24, yt + 2.54))
        vpart(s, cout, xo + 15.24, yt + 2.54)
        s.rail("GND", *s.P(cout, 2))
        lx, ly = s.P(u, 15)
        s.w(f"{u}_ILIM", (lx, ly), (lx + 7.62, ly), (lx + 7.62, ly + 2.54))
        vpart(s, rl, lx + 7.62, ly + 2.54)
        s.rail("GND", *s.P(rl, 2))
        mx, my = s.P(u, 16)
        if u == "U45":
            s.w("VIN_BUS_IMON_RAW", (mx, my), (mx + 20.32, my))
            s.label("VIN_BUS_IMON_RAW", mx + 20.32, my, 0)
        else:
            s.w("VIN_BUS_IMON_RAW", (mx, my), (mx + 55.88, my))
            s.label("VIN_BUS_IMON_RAW", mx + 20.32, my, 0, u)
            sense(s, "R131", "R132", "C133", "VIN_BUS_IMON_RAW", "VIN_BUS_IMON", mx + 55.88, my)


def main():
    os.makedirs(KICAD, exist_ok=True)
    pro = os.path.join(KICAD, "archet.kicad_pro")
    if not os.path.exists(pro):
        with open(pro, "w", encoding="utf-8", newline="\n") as f:
            f.write('{"meta": {"filename": "archet.kicad_pro", "version": 3}}\n')
    prj = Project("archet", c, "Archet debug probe", "2026-11-26", libs=symbols.write())
    oring(prj)
    usbc(prj)
    usbc_hs(prj)
    poe(prj)
    buck5(prj)
    boost(prj)
    buck3v3(prj)
    # reusable core (docs/architecture.md): MCU, FPGA and its supplies, the link, NAND, USB HS and Ethernet PHYs
    mcu(prj)
    fpga_power(prj)
    fpga(prj)
    fmc_link(prj)
    nand(prj)
    ulpi(prj)
    rmii(prj)
    target(prj)
    tgt_supply(prj)
    ui_field(prj)
    shield(prj)
    handler(prj)
    shield_supply(prj)
    local_bus(prj)
    footprints.write()
    sch, ok = prj.write(KICAD)
    print(f"{len(c.parts)} parts -> {sch}")
    if not ok:
        print("drawing errors: fix them before checking")
        return 1
    rc = check(c, sch, PENDING_ERC, WAIVED_ERC, fp_libs={"Archet": os.path.join(KICAD, "archet.pretty")})
    # Every net of the Frequency table must carry it on at least one label, or the router never sees it
    labelled = {key for sh in prj.sheets for kind, key, _ in sh.items
                if kind in ("label", "tagged label", "glabel", "hlabel")}
    unlabelled = sorted(set(c.freq) - labelled)
    print(f"Frequency: {len(c.freq) - len(unlabelled)} of {len(c.freq)} nets labelled"
          + (f", no label on {', '.join(unlabelled)}" if unlabelled else ""))
    # The committed pull table (read by gen_lpf.py without KiCad) must match the circuit
    import circuit as circuit_module
    pulls_ok = circuit_module.fpga_pulls_up_to_date()
    print("FPGA pull table: " + ("up to date" if pulls_ok else
                                 "OUT OF DATE, run `python circuit.py` then gen_lpf.py"))
    return rc or (1 if unlabelled or not pulls_ok else 0)


if __name__ == "__main__":
    sys.exit(main())
