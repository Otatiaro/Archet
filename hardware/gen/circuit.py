# SPDX-License-Identifier: MIT
# SPDX-FileCopyrightText: 2026 Thomas Legrand
"""Archet probe: reference circuit (parts, values, footprints, LCSC codes, connections).

Single source of the schematic: schematic.py draws it, kicadgen.check proves the drawing matches.
Design rationale: docs/architecture.md. Pin assignments: hardware/*.csv.
"""
import csv
import os
import sys

sys.path[:0] = [os.path.dirname(os.path.abspath(__file__)),
                os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib")]
from kicadgen.circuit import Circuit, C0402, C0603, C0805, R0402  # noqa: E402,F401
from kicadgen.kicad import Libraries, pin_names  # noqa: E402
from fpga_pins import RESERVED, SERIES_AT_MCU, net_at_pin  # noqa: E402
from symbols import ecp5_tg144_pins  # noqa: E402

HW = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")

C1210 = "Capacitor_SMD:C_1210_3225Metric"
C1206 = "Capacitor_SMD:C_1206_3216Metric"
R0805 = "Resistor_SMD:R_0805_2012Metric"
R1206 = "Resistor_SMD:R_1206_3216Metric"
R0603 = "Resistor_SMD:R_0603_1608Metric"
SMB = "Diode_SMD:D_SMB"
# Bidirectional 600 W TVS, Hongjiacheng SMBJ24CA (C19077579, preferred; was C78416 extended): VRWM 24 V, VBR 26.7 V,
# VC 38.9 V at 15.42 A (10/1000 µs), same ratings as before. D1 (VIN_EXT), D2 (J2 VBUS), D7 (J5 VBUS).
TVS24 = "C19077579"

# Passive palette: every resistor and capacitor of the board is one of these lines (one feeder each
# on the pick-and-place). JLCPCB basic parts; 0402 by default. Values are pooled to keep the line count low:
# a new value or size needs a reason (datasheet, simulation, rating).
PALETTE = {
    ("R", "10k", R0402): "C25744",
    ("R", "100k", R0402): "C25741",
    ("R", "1k", R0402): "C11702",
    ("R", "47k", R0805): "C17713",         # 150 V: on the 57 V PoE input
    ("R", "1k", R1206): "C4410",           # 250 mW: PoE module minimum load
    ("C", "100nF", C0402): "C307331",      # 50 V X7R
    ("C", "1µF 50V", C0603): "C15849",
    ("C", "10µF 25V", C0805): "C15850",
    ("C", "10µF 50V", C1206): "C13585",
    ("C", "22µF 25V", C1206): "C12891",
    ("R", "22k", R0402): "C25768",
    ("R", "5.1k", R0402): "C25905",        # 1 %: USB-C Rd (J5)
    ("C", "2.2µF", C0402): "C12530",       # 6.3 V X5R: VCAP (1.2 V)
    ("C", "15pF", C0402): "C1548",         # 50 V C0G
    ("R", "100", R0402): "C25076",         # LM5155 CS filter; ULPI DIR / NXT series (provisional)
    # Odd 1 % values built from basic / preferred lines (decision of Thomas, 12/12/2026: no extended resistor):
    # 8.06 kΩ = 8.2 kΩ // 470 kΩ (8.060 kΩ), 12.1 kΩ = 12 kΩ + 100 Ω, 500 Ω = 1 kΩ // 1 kΩ
    ("R", "8.2k", R0402): "C25924",        # preferred, 1 %: USB3320 RBIAS and LMR33630 FB top (with 470k)
    ("R", "470k", R0402): "C25790",        # preferred, 1 %: trims 8.2 kΩ to 8.06 kΩ
    ("R", "12k", R0402): "C25752",         # 1 %: LAN8742A RBIAS (with 100 Ω)
    ("R", "49.9", R0402): "C25120",        # 1 %: Ethernet line termination
    ("R", "33", R0402): "C25105",          # series termination: target lines, shield lines, ECP5 CCLK, FMC_CLK, REFCLK
    ("C", "470pF", C0402): "C1537",        # preferred, X7R: LAN8742A VDDCR (datasheet 1 µF // 470 pF)
    ("R", "150k", R0402): "C25755",        # preferred: TPS63020 FB top
    ("R", "18k", R0402): "C25762",         # preferred: TPS63020 FB bottom
    ("R", "120k", R0402): "C25750",        # preferred: TPS63020 DAC injection (hardware/sim/tgt_vsup.py)
    ("R", "50m", R1206): "C844686",        # ext, Vishay WSL1206R0500FEA 75 ppm/°C: INA226 shunts
    ("R", "22", R1206): "C17958",          # 250 mW: buzzer series resistor
    ("R", "120", R0402): "C25079",         # RJ45 LEDs
    ("R", "120", R0603): "C22787",         # 100 mW: field bus termination (75 mW with 3 V differential)
    ("R", "2k", R0402): "C4109",           # TPS2595 ILM: 1.04 A; I2C pull-ups; LMR33630 FB bottom
    ("R", "15m", R1206): "C844483",        # ext, Vishay WSL1206R0150FEA: boost sense, VSYS and 5V_OUT shunts
    ("R", "51k", R0402): "C25794",         # LM5155 RT: 425 kHz
    ("R", "47k", R0402): "C25792",
    ("R", "470", R0402): "C25117",         # LM5155 slope resistor
    ("R", "3.3k", R0402): "C25890",        # LM5155 compensation; handler input LED shunts
    ("C", "22nF", C0402): "C1532",         # 50 V X7R: LM5155 soft start
    ("C", "100pF", C0402): "C1546",        # 50 V C0G: LM5155 CS filter
    ("R", "4.7k", R0402): "C25900",        # TPS27S100 ILIM: 525 mA; ECP5 configuration and JTAG pulls (TN-02038)
    ("R", "220", R0402): "C25091",         # handler output opto LEDs
    ("R", "4.7k", R1206): "C17936",        # 250 mW: handler input opto LEDs, 5-24 V (111 mW at 24 V)
}

c = Circuit(PALETTE, r_fp=R0402, c_fp=C0402)

# One 60 V logic-level N-MOS for the five ideal diodes and the VIN_BUS boost: one extended part.
NMOS = ("Transistor_FET:CSD18543Q3A", "CSD18543Q3A", "Package_SON:VSON-8_3.3x3.3mm_P0.65mm_NexFET", "C840100")
# Wuxi Maxin Micro MX74700T: pin-compatible LM74700 (KiCad symbol and SOT-23-6 kept). Datasheet V10 (LCSC):
# ANODE -100/+100 V (-90/+90 V operating), CATHODE-ANODE -5/+75 V, V(AK REV) -17 mV max, tReverse 0.75 µs max,
# 2.37 A gate sink: the LM74700 figures sim/oring.py was built on. 0.41 $ against 2.61 $ (2026-11-27).
IDEAL = ("Power_Management:LM74700", "MX74700T", "Package_TO_SOT_SMD:SOT-23-6", "C22468156")
SCHOTTKY = ("Device:D_Schottky", "1N5819WS", "Diode_SMD:D_SOD-323", "C191023")  # pin 1 = cathode
# 4-channel flow-through ESD array (VRWM 5.5 V): target, console, shield and ribbon lines
ESD = ("Power_Protection:TPD4E05U06DQA", "TPD4E05U06DQAR", "Package_SON:USON-10_2.5x1.0mm_P0.5mm", "C138714")
# Two-line bidirectional ESD for lines above 5.5 V (CC, field bus): Hongjiacheng H24VNT2B (C20615827, preferred),
# SOT-23, pins 1 and 2 the lines, 3 the common (datasheet rev 2.0): VRWM 24 V, VBR 26.7-30 V, VC 55 V at 7 A
# (8/20 µs), CJ 36 pF max. Common-anode symbol for the topology (pins 1, 2 lines, 3 common).
ESD24 = ("Device:D_TVS_Dual_AAC", "H24VNT2B", "Package_TO_SOT_SMD:SOT-23", "C20615827")   # two bidirectional TVS, 3 common
# Logic-level N-MOS for every small switch the gate rating allows (decision of Thomas, 12/12/2026: "MOSFET logique,
# qu'on essaye de placer partout ou c'est possible pour ne pas augmenter la BOM"). AO3400A (AOS rev 3): VDS 30 V,
# VGS ±12 V, VGS(th) 0.65-1.45 V, RDS(on) < 48 mΩ at VGS 2.5 V, Ciss 630 pF, Coss 75 pF; same SOT-23 G-S-D pinout as
# the 2N7002. JLCPCB basic.
LOGIC_NMOS = ("Transistor_FET:AO3400A", "AO3400A", "Package_TO_SOT_SMD:SOT-23", "C20917")


def ideal_diode(n, src, ctl, fet, cap, cin, note, out="VSYS_OR"):
    """MX74700T + N-MOS from `src` to `out`: source = anode (input), drain = cathode (output).
    EN tied to the anode (always on); charge pump capacitor between VCAP and ANODE (datasheet §9.2)."""
    c.part(fet, NMOS[0], NMOS[1], NMOS[2], NMOS[3], {1: src, 2: src, 3: src, 4: f"GATE{n}", 5: out},
           f"Ideal diode {n} switch; 60 V, 8.1 mΩ at 10 V: 73 mW at 3 A")
    c.part(ctl, IDEAL[0], IDEAL[1], IDEAL[2], IDEAL[3],
           {1: f"VCAP{n}", 2: "GND", 3: src, 4: out, 5: f"GATE{n}", 6: src}, note)
    c.C(cap, "1µF 50V", src, f"VCAP{n}", note="Charge pump, 0.1 µF minimum between VCAP and ANODE. 1 µF: ~0.5 µF left "
        "at the 12-13 V VCAP-ANODE bias (100 nF 0402 keeps ~65 nF); the 300 µA pump reaches its 6.6 V UVLO in ~22 ms, "
        "body diode meanwhile (the sims assume it)")
    if cin:
        c.C(cin, "1µF 50V", src, "GND", note="Local decoupling of the source cable")


def sense(rt, rb, cf, net, out):
    """ADC divider 100k / 10k: 24 V -> 2.18 V, 38.9 V (TVS clamp) -> 3.54 V through 100 k (35 µA)."""
    c.R(rt, "100k", net, out)
    c.R(rb, "10k", out, "GND")
    c.C(cf, "100nF", out, "GND", note="ADC sampling reservoir, 1.1 ms time constant")


# --------------------------------------------------------------------------------------------
c.block("Source OR-ing: VIN_EXT, USB-C VBUS, PoE 12 V into VSYS")
# Pluggable terminals: one family, Kefa KF2EDGR-3.5 (header) / KF2EDGK-3.5 (plug), 3.5 mm, at the board edge (decision
# of Thomas, 12/12/2026): J1, J6, J9, J15. Kefa drawings KF2EDGR-3.5 and KF2EDGK-3.5 rev. A: 300 V, 8 A (UL, use
# group B; 7 A IEC), AWG 28-16.
c.part("J1", "Connector:Screw_Terminal_01x02", "VIN_EXT", "Archet:KF2EDGR-3.5-2P", "C441171",
       {1: "VIN_EXT", 2: "GND"}, "KF2EDGR-3.5-2P pluggable header, 8 A UL (plug KF2EDGK-3.5-2P, C440847); "
       "pole 1 +10.8-24 V, pole 2 0 V; ~3 A worst case (F1)")
c.part("F1", "Device:Fuse", "5A 63V", "Fuse:Fuse_1206_3216Metric", "C2980745", {1: "VIN_EXT", 2: "VIN_EXT_P"},
       "12H1500C fast acting, 50 A breaking; worst case ~3 A at 10.8 V (probe, target, 11.5 W shield, VIN_BUS)")
c.part("D1", "Device:D_TVS", "SMBJ24CA", SMB, TVS24, {1: "GND", 2: "VIN_EXT_P"},
       "Bidirectional: 24 V standoff, 26.7 V breakdown, 38.9 V clamp; a reversed supply only meets the "
       "MX74700T ideal diodes U1 and U52 (anode -90 V; cathode to anode 75 V, 48.5 V with the boost running)")
ideal_diode(1, "VIN_EXT_P", "U1", "Q1", "C1", "C2", "Ideal diode, VIN_EXT")
ideal_diode(2, "VBUS_USB", "U2", "Q2", "C3", "C4", "Ideal diode, USB-C PD port (J2) VBUS after the sink switch")
ideal_diode(3, "POE_12V", "U3", "Q3", "C5", "C6", "Ideal diode, PoE module 12 V output")
c.part("C7", "Device:C_Polarized", "47µF 63V", "Capacitor_SMD:CP_Elec_6.3x7.7", "C46550423",
       {1: "VSYS_OR", 2: "GND"}, "Damps the hot-plug ringing of the cables and the ceramics")
c.C("C8", "1µF 50V", "VSYS_OR", "GND", note="Layout: at the Q1 drain. A short on VIN_EXT turns Q1 off with ~120 A reverse "
    "(sim/oring.py): 31 V on the drain with it, 83 V without (MX74700T cathode-anode 75 V)")
sense("R1", "R2", "C9", "VIN_EXT_P", "VIN_EXT_SENSE")
sense("R3", "R4", "C10", "VBUS_USB", "VBUS_USB_SENSE")
sense("R5", "R6", "C11", "POE_12V", "POE_12V_SENSE")
# VSYS itself: U43 bus voltage (no ADC divider; PA6 reads the J5 CC lines)
c.R("R126", "15m", "VSYS_OR", "VSYS", fp=R1206,
    note="VSYS shunt: 81.9 mV full scale = 5.46 A; 135 mW at 3 A")
c.part("U43", "Sensor_Energy:INA226", "INA226AIDGSR", "Package_SO:TSSOP-10_3x3mm_P0.5mm", "C49851",
       {10: "VSYS_OR", 9: "VSYS", 8: "VSYS", 6: "+3V3", 7: "GND", 4: "SYS_SDA", 5: "SYS_SCL",
        3: "INA_ALERT", 1: "GND", 2: "+3V3"},
       "VSYS monitor: everything drawn from the active source (probe, target, shield, boost), I2C4 address "
       "0x41. VIN_BUS fed from VIN_EXT through U52/Q10 bypasses it: the TPS27S100 IMON reads that current")
c.C("C126", "100nF", "+3V3", "GND", note="U43")

# --------------------------------------------------------------------------------------------
c.block("USB-C PD port (J2): STUSB4500 sink, VBUS switch, USB FS for the ROM DFU, ESD")
# Two USB-C ports (architecture.md, "USB ports"): J2 takes a PD charger (up to 20 V) and carries the FS
# lines of the internal PHY (ROM DFU only); J5 carries USB HS to the USB3320C at 5 V, from a PC.
# One OTG_HS controller: ULPI or the internal FS PHY, never both at once.
c.part("J2", "Connector:USB_C_Receptacle_USB2.0_16P", "TYPE-C-31-M-12",
       "Archet:USB_C_Receptacle_HRO_TYPE-C-31-M-12", "C165948",
       {"A4": "VBUS_CONN", "A9": "VBUS_CONN", "B4": "VBUS_CONN", "B9": "VBUS_CONN", "A5": "CC1", "B5": "CC2",
        "A6": "USB_FS_DP", "B6": "USB_FS_DP", "A7": "USB_FS_DM", "B7": "USB_FS_DM",
        "A1": "GND", "B1": "GND", "A12": "GND", "B12": "GND", "SH": "GND"},
       "PD and FS port, USB 2.0 receptacle, 5 A contacts; SBU unused")
c.part("D2", "Device:D_TVS", "SMBJ24CA", SMB, TVS24, {1: "GND", 2: "VBUS_CONN"},
       "Same TVS as VIN_EXT: 24 V standoff covers the 20 V PD contract")
c.C("C13", "1µF 50V", "VBUS_CONN", "GND", note="STUSB4500 VDD decoupling and USB cSnkBulk (1-10 µF)")
c.part("U4", "Interface_USB:STUSB4500QTR", "STUSB4500QTR", "Package_DFN_QFN:QFN-24-1EP_4x4mm_P0.5mm_EP2.7x2.7mm",
       "C2678061",
       {1: "CC1", 2: "CC1", 4: "CC2", 5: "CC2", 6: "GND", 7: "SYS_SCL", 8: "SYS_SDA", 10: "GND", 12: "GND",
        13: "GND", 16: "VBUS_EN_N", 18: "PD_DISCH", 19: "PD_ALERT", 21: "PD_1V2", 22: "+3V3", 23: "PD_2V7",
        24: "VBUS_CONN", 25: "GND"},
       "Auto-run sink, NVM holds the PDOs. CCxDB to CCx: dead battery mode, the probe is unpowered when the "
       "cable arrives. VDD from VBUS, VSYS from +3V3: I2C4 (shared with the INA226) is not clamped low "
       "when USB is absent. RESET grounded (soft reset over I2C), address 0x28. ALERT: MCU pull-up on PC13")
c.C("C14", "1µF 50V", "PD_1V2", "GND", note="VREG_1V2, 0.5-10 µF")
c.C("C15", "1µF 50V", "PD_2V7", "GND", note="VREG_2V7, 0.5-10 µF")
c.C("C16", "100nF", "+3V3", "GND", note="VSYS")
c.R("R9", "1k", "VBUS_CONN", "PD_DISCH", note="VBUS sense and discharge path, 20 mA at 20 V (50 mA max)")
c.part("Q4", "Transistor_FET:FDS9435A", "AO4407A", "Package_SO:SOIC-8_3.9x4.9mm_P1.27mm", "C2841482",
       {1: "VBUS_CONN", 2: "VBUS_CONN", 3: "VBUS_CONN", 4: "VBUS_GATE",
        5: "VBUS_USB", 6: "VBUS_USB", 7: "VBUS_USB", 8: "VBUS_USB"},
       "Sink switch, -30 V, 18.5 mΩ max at -4.5 V (5 V VBUS), 11.5 mΩ at -10 V: 0.17-0.22 W at 3 A. Closes at attach (VBUS_EN_SNK) "
       "with a Miller soft start (C141, R181): 0.27 A peak into VSYS; its body diode only conducts toward the connector, the MX74700T blocks VSYS")
c.R("R10", "100k", "VBUS_CONN", "VBUS_GATE", note="Gate off when VBUS_EN_SNK is released")
c.C("C134", "1µF 50V", "VBUS_CONN", "VBUS_GATE", note="Gate-source: Q4 turns on ~6 ms after VBUS_EN_N. Holds Vgs at "
    "-0.42 V on a 5 V hot plug (VGS(th) -1.3 V min)")
c.C("C141", "100nF", "VBUS_USB", "VBUS_MILLER", note="Gate-drain (Miller) soft start with R181: VSYS rises in 1.7 ms, "
    "0.27 A peak at 5 V attach (3 A with C134 alone, sim/vbus_switch.py)")
c.R("R181", "1k", "VBUS_MILLER", "VBUS_GATE", note="Damps the Miller loop: 1.45 A peak without it")
c.R("R11", "10k", "VBUS_GATE", "VBUS_EN_N", note="Vgs = -0.91 VBUS: -18.2 V at 20 V (±25 V max), -4.5 V at 5 V")
c.part("D3", *ESD24, {1: "CC2", 2: "CC1", 3: "GND"},
       "CC lines ESD, H24VNT2B: 24 V working, above the 22 V short-to-VBUS rating of the CC pins; 36 pF max, "
       "well inside the 200-600 pF cReceiver of a CC line")
c.part("U5", *ESD, {1: "USB_FS_DM", 2: "USB_FS_DP", 3: "GND", 8: "GND"},
       "D+/D- ESD at J2, TPD4E05U06 flow-through (decision of Thomas, 12/12/2026: TPD4E05U06 wherever 5.5 V is "
       "enough), channels 3-4 free; 0.5 pF per line. D+/D- swing 3.3 V at most")
c.R("R22", "100k", "GND", "USB_FS_DM", note="Known level with J2 open (AN2606 §4.4: no floating "
    "D+/D- while the ROM polls the other interfaces)")
c.R("R23", "100k", "USB_FS_DP", "GND", note="Same; against the 1.5 kΩ device pull-up D+ stays at 3.25 V")

# --------------------------------------------------------------------------------------------
c.block("USB-C HS port (J5): 5 V sink, soft start, ideal diode, CC current read-back, ESD")
c.part("J5", "Connector:USB_C_Receptacle_USB2.0_16P", "TYPE-C-31-M-12",
       "Archet:USB_C_Receptacle_HRO_TYPE-C-31-M-12", "C165948",
       {"A4": "VBUS_HS_CONN", "A9": "VBUS_HS_CONN", "B4": "VBUS_HS_CONN", "B9": "VBUS_HS_CONN",
        "A5": "CC1_HS", "B5": "CC2_HS", "A6": "USB_DP", "B6": "USB_DP", "A7": "USB_DM", "B7": "USB_DM",
        "A1": "GND", "B1": "GND", "A12": "GND", "B12": "GND", "SH": "GND"},
       "HS port, same receptacle as J2. 5 V only (no PD): a PC port, Type-A through a cable or Type-C")
c.part("D7", "Device:D_TVS", "SMBJ24CA", SMB, TVS24, {1: "GND", 2: "VBUS_HS_CONN"},
       "Same TVS as J2: survives a 20 V source plugged by mistake (the 5 V Rd sink asks for none)")
c.C("C138", "1µF 50V", "VBUS_HS_CONN", "GND", note="cSnkBulk (1-10 µF), the only capacitance seen at attach")
c.R("R25", "5.1k", "GND", "CC1_HS", note="Rd: the source turns VBUS on. Type-C sink without PD")
c.R("R176", "5.1k", "CC2_HS", "GND", note="Rd, flipped cable")
c.part("D20", *ESD24, {1: "CC2_HS", 2: "CC1_HS", 3: "GND"}, "CC lines ESD, as D3")
c.R("R7", "100k", "CC1_HS", "CC_HS_SENSE", note="CC read-back: the active CC (vRd of the source Rp) averaged with "
    "the open one at 0 V: 0.51 vRd on PA6. Default < 0.34 V, 1.5 A 0.34-0.63 V, 3 A > 0.63 V. Loads Rd to 4.98 kΩ "
    "(4.59-5.61 kΩ allowed)")
c.R("R8", "100k", "CC2_HS", "CC_HS_SENSE", note="Second CC into the average")
c.C("C12", "100nF", "CC_HS_SENSE", "GND", note="ADC sampling reservoir, 5 ms time constant (vRd is static)")
c.part("Q11", "Transistor_FET:FDS9435A", "AO4407A", "Package_SO:SOIC-8_3.9x4.9mm_P1.27mm", "C2841482",
       {1: "VBUS_HS_CONN", 2: "VBUS_HS_CONN", 3: "VBUS_HS_CONN", 4: "HS_GATE",
        5: "VBUS_HS", 6: "VBUS_HS", 7: "VBUS_HS", 8: "VBUS_HS"},
       "Self-biased soft start, as Q4 with no driver: USB 2.0 attach limit (10 µF / 50 µC) against ~90 µF on VSYS. "
       "sim/usb_hs_inrush.py: on 13 ms after attach, VSYS in 4 ms, 90 mA peak; D21 re-arms it on a dropout. Body diode toward the connector")
c.R("R179", "100k", "VBUS_HS_CONN", "HS_GATE", note="Gate-source: Vgs = -4.1 V once on (with R180)")
c.R("R180", "22k", "HS_GATE", "GND", note="Pulls the gate down: 20 ms time constant with C136 + C137")
c.C("C136", "1µF 50V", "VBUS_HS_CONN", "HS_GATE", note="Gate-source: Vgs -0.66 V on a 1 µs hot plug (VGS(th) -1.3 V min)")
c.C("C137", "100nF", "VBUS_HS", "HS_GATE", note="Gate-drain (Miller): ramp ~0.9 V/ms, ~80 mA into VSYS")
c.part("D21", *SCHOTTKY[:3], SCHOTTKY[3], {1: "HS_GATE", 2: "GND"},
       "Re-arms the soft start: VBUS falling drags the gate below GND through C136, D21 empties C136. Without it "
       "a hub port cycled for 1-10 ms finds Q11 on: 400-670 µC, 6-12 A into VSYS (sim/usb_hs_inrush.py)")
ideal_diode(5, "VBUS_HS", "U53", "Q12", "C139", "C140", "Ideal diode, USB-C HS port (J5) VBUS after the soft start")
c.part("U12", *ESD, {1: "USB_DM", 2: "USB_DP", 3: "GND", 8: "GND"},
       "J5 D+/D- ESD to the USB3320C, TPD4E05U06 flow-through as U5 (0.5 pF: USB HS)")

# --------------------------------------------------------------------------------------------
c.block("PoE+: RJ45 with PoE+ magnetics, bridges, isolated 12 V PD module")
c.part("J3", "Archet:ARJM11D7-104-AB-EW2", "ARJM11D7-104-AB-EW2", "Archet:ARJM11_Layout7_10P_LED", "C5554250",
       {9: "POE_DA", 10: "POE_DB", 7: "POE_SA", 8: "POE_SB", 1: "ETH_TXP", 2: "ETH_TXN", 5: "ETH_CT",
        3: "ETH_RXP", 4: "ETH_RXN", 13: "ETH_LEDL_A", 14: "GND", 11: "ETH_LEDR_A", 12: "GND",
        "SH": "GND"},
       "Schematic 104: 600 mA per pair (the -114 PoE variant only takes 350 mA, short of class 4). "
       "Through-hole, wave solder; 64 in stock: reserve it")
for ref, a, b, what in (("D4", "POE_DA", "POE_DB", "data pair centre taps (mode A)"),
                        ("D5", "POE_SA", "POE_SB", "spare pairs (mode B)")):
    c.part(ref, "Diode_Bridge:MB6S", "MB10S", "Package_TO_SOT_SMD:TO-269AA", "C2488",
           {1: b, 2: a, 3: "POE_VP", 4: "POE_VN"},
           f"Polarity bridge, {what}; 1 kV 1 A. MDD numbers its pins 1 +, 2 -, 3/4 ~ (KiCad: 3 +, 4 -): "
           "check the CPL orientation")
c.part("D6", "Device:D_TVS", "SMBJ58CA", SMB, "C19077592", {1: "POE_VP", 2: "POE_VN"},
       "Input TVS of the DP5700 typical circuit: Hongjiacheng SMBJ58CA (preferred; was SMAJ58A, extended), 58 V "
       "standoff, 93.6 V clamp at 6.41 A (10/1000 µs), 600 W in SMB (the SMA was 400 W); bidirectional, the bridge "
       "output is always positive (module surge rating 80 V for 1 ms)")
c.part("U6", "Archet:DP5700-12V2A", "DP5700-12V2A", "Archet:DP5700", "C22358555",
       {4: "POE_VP", 6: "POE_VN", 5: "POE_TYP2", 1: "POE_12V", 2: "GND"},
       "Class 4 PD, 12.07 V with ADJ open, 1500 V isolation. TYP2-DET: switch + 27 kΩ to VIN-, "
       "closed under a Type 2 PSE (copy of the Silvertel Ag5700: its datasheet §2.2.3, figure 4, opto LED from VIN+)")
c.R("R12", "47k", "POE_VP", "POE_OPTO_A", fp=R0805, note="Opto LED, in series with the 27 kΩ inside TYP2-DET: "
    "0.48-0.75 mA at 37-57 V; 26 mW, 150 V rating")
c.part("U7", "Isolator:PC817", "LTV-817S-TA1-C", "Package_DIP:SMDIP-4_W7.62mm", "C109227",
       {1: "POE_OPTO_A", 2: "POE_TYP2", 4: "POE_AT_N", 3: "GND"},
       "Carries TYP2-DET across the isolation barrier (5 kVrms). LTV-817S-TA1-C, the handler optocoupler (basic; was "
       "PC817X2, extended), same SMD-4 pinout: rank C, CTR 200-400 % at 5 mA; at 0.48-0.75 mA the typical curve "
       "(fig. 5) gives ~60-70 % (pessimistic for rank C): ~0.3 mA available, 33 µA needed")
c.R("R13", "100k", "+3V3", "POE_AT_N", note="POE_AT_N to PG4: low when a Type 2 (at) PSE powers the probe")
c.part("C17", "Device:C_Polarized", "100µF 25V", "Capacitor_SMD:CP_Elec_6.3x7.7", "C970685",
       {1: "POE_12V", 2: "GND"}, "Output capacitor of the DP5700 typical circuit")
c.C("C18", "10µF 25V", "POE_12V", "GND", note="Output capacitor of the DP5700 typical circuit")
c.R("R14", "1k", "POE_12V", "GND", fp=R1206,
    note="Minimum load, 12 mA (10 mA required): the module stays quiet and keeps the PSE MPS when "
         "VIN_EXT or USB PD wins the OR-ing; 144 mW")

# --------------------------------------------------------------------------------------------
c.block("+5V: VSYS (4.5-24 V) to 5 V 3 A synchronous buck, LMR33630A at 400 kHz")
c.part("U8", "Regulator_Switching:LMR33630ADDA", "LMR33630ADDAR",
       "Archet:Texas_HSOP-8-1EP_3.9x4.9mm_P1.27mm_ThermalVias", "C841384",
       {2: "VSYS", 3: "VSYS", 6: "BUCK5_VCC", 7: "BUCK5_BOOT", 8: "BUCK5_SW", 5: "BUCK5_FB", 1: "GND", 9: "GND"},
       "36 V input, 1.5 x the 24 V maximum. EN tied to VIN: the internal VIN UVLO is enough, the rail "
       "powers the MCU and stays on. PG unused: the MCU it would report to sits on this rail")
c.C("C19", "10µF 50V", "VSYS", "GND", fp=C1206, note="Input bulk, X5R: ~3 µF left at 24 V DC bias")
c.C("C20", "10µF 50V", "VSYS", "GND", fp=C1206, note="Input bulk, second half")
c.C("C21", "100nF", "VSYS", "GND", note="Input HF, against the VIN pin and the PGND pad")
c.C("C22", "1µF 50V", "BUCK5_VCC", "GND", note="Internal LDO output (VCC), datasheet 1 µF")
c.C("C23", "100nF", "BUCK5_BOOT", "BUCK5_SW", note="Bootstrap, datasheet 100 nF")
c.part("L1", "Device:L", "10µH", "Inductor_SMD:L_Changjiang_FXL1040", "C475915", {1: "BUCK5_SW", 2: "+5V"},
       "FXL1040-100-M, the boost inductor L5 (one BOM line, decision of Thomas, 12/12/2026; was FXL0630-100-M): "
       "Isat 8.5 A, 30 mΩ (0.27 W at 3 A). Ripple 1.0 A p-p at 24 V, 1.1 A at 36 V (~35 % of 3 A, same 10 µH); peak "
       "3.6 A, under the LMR33630 high-side limit and the saturation current")
for ref in ("C24", "C25", "C26"):
    c.C(ref, "22µF 25V", "+5V", "GND", fp=C1206, note="Output, X5R: ~13 µF each at 5 V DC bias")
c.R("R15", "8.2k", "+5V", "BUCK5_FB", note="Feedback top, 8.2 kΩ // 470 kΩ (R273) = 8.06 kΩ from preferred "
    "lines (datasheet 100 kΩ), divider 0.5 mA")
c.R("R273", "470k", "+5V", "BUCK5_FB", note="In parallel with R15")
c.R("R16", "2k", "BUCK5_FB", "GND", note="Feedback bottom: 1.0 V x (1 + 8.06/2) = 5.03 V")

# --------------------------------------------------------------------------------------------
c.block("VIN_BUS: LM5155 24.5 V boost from VSYS, or VIN_EXT through an ideal diode")
# Datasheet SNVSB75E; values simulated in hardware/sim/boost.py (loop and cycle by cycle, VSYS 4.5-20 V).
# VIN_BUS = the higher of the boost (24.5 V) and VIN_EXT. VIN_EXT present: the boost is held off.
c.part("U42", "Archet:LM5155", "LM5155DSSR", "Archet:WSON-12-1EP_3x2mm_P0.5mm_EP1x2.65", "C545416",
       {1: "VSYS", 2: "BOOST_VCC", 3: "BOOST_GATE", 4: "GND", 5: "BOOST_CS", 6: "BOOST_COMP", 7: "GND",
        8: "BOOST_FB", 9: "BOOST_SS", 10: "BOOST_RT", 12: "BOOST_UVLO", 13: "GND"},
       "Peak current mode, 425 kHz. BIAS on VSYS (>= 3.5 V). PGOOD unused: VIN_BUS_SENSE reads the output")
c.part("Q8", NMOS[0], NMOS[1], NMOS[2], NMOS[3],
       {1: "BOOST_ISNS", 2: "BOOST_ISNS", 3: "BOOST_ISNS", 4: "BOOST_GATE", 5: "BOOST_SW"},
       "Boost switch; QG 7.2 nC: 3.1 mA from VCC")
c.part("L5", "Device:L", "10µH", "Inductor_SMD:L_Changjiang_FXL1040", "C475915", {1: "VSYS", 2: "BOOST_SW"},
       "FXL1040-100-M: Isat 8.5 A, 30 mΩ. Peak 3.5 A at 4.5 V / 0.5 A, under the 5.27 A minimum limit")
c.part("D17", "Device:D_Schottky", "SS54", "Diode_SMD:D_SMA", "C22452", {1: "VIN_BUS", 2: "BOOST_SW"},
       "Boost diode, 40 V 5 A")
ideal_diode(4, "VIN_EXT_P", "U52", "Q10", "C135", None,
            "VIN_EXT straight to VIN_BUS, < 10 mW at 1 A. Blocks the boost output: ~2 µA cathode leakage (a "
            "Schottky would lift VIN_EXT_P, turn Q9 on and fake a VIN_EXT); a reversed VIN_EXT with the boost "
            "running puts 48.5 V across Q10 (60 V) and cathode to anode (75 V). Input decoupling: C2",
            out="VIN_BUS")
c.R("R116", "15m", "BOOST_ISNS", "GND", fp=R1206, note="Current sense: 100 mV limit -> 5.3-6.9 A over VSYS")
c.R("R117", "470", "BOOST_ISNS", "BOOST_CSF", note="Slope compensation, with R118: 79 % at 4.5 V")
c.R("R118", "100", "BOOST_CSF", "BOOST_CS", note="CS filter")
c.C("C113", "100pF", "BOOST_CS", "GND", note="CS filter, against the pin")
c.R("R113", "51k", "BOOST_RT", "GND", note="fsw = 2.21e10 / (RT + 955) = 425 kHz")
c.C("C116", "22nF", "BOOST_SS", "GND", note="Soft start 2.2 ms (10 µA)")
c.R("R119", "3.3k", "BOOST_COMP", "BOOST_CZ", note="Compensation: crossover 6-25 kHz, phase margin >= 53°")
c.C("C114", "100nF", "BOOST_CZ", "GND", note="Compensation zero")
c.C("C115", "470pF", "BOOST_COMP", "GND", note="Compensation high-frequency pole")
c.R("R114", "47k", "VIN_BUS", "BOOST_FB", note="1.0 V x (1 + 47/2) = 24.5 V; OVP 27 V")
c.R("R115", "2k", "BOOST_FB", "GND")
c.C("C117", "1µF 50V", "BOOST_VCC", "GND", note="VCC regulator, 1 µF minimum")
c.C("C118", "100nF", "VSYS", "GND", note="BIAS")
for ref in ("C119", "C120"):
    c.C(ref, "10µF 50V", "VSYS", "GND", fp=C1206, note="Boost input, against L5 and R116")
for ref in ("C121", "C122", "C123", "C124"):
    c.C(ref, "10µF 50V", "VIN_BUS", "GND", fp=C1206, note="Boost output: ~3 µF each at 24 V DC bias"
        + ("; layout: at the Q10 drain (VIN_EXT short, sim/oring.py)" if ref == "C121" else ""))
c.R("R120", "10k", "BOOST_EN", "BOOST_UVLO", note="3.3 V x 22/32 = 2.27 V, above the 1.5 V threshold")
c.R("R121", "22k", "BOOST_UVLO", "GND", note="Boost off while the MCU pin is high-Z")
c.part("Q9", "Transistor_FET:2N7002", "2N7002", "Package_TO_SOT_SMD:SOT-23", "C8545",
       {1: "BOOST_INH", 2: "GND", 3: "BOOST_UVLO"},
       "VIN_EXT present: UVLO held low in hardware, whatever BOOST_EN says (a 12 V VIN_EXT must not be "
       "boosted to 24 V). Stays a 2N7002 (VGS ±20 V): the gate reaches ±12.4 V at the TVS clamp (R122 / R123), "
       "above the ±12 V of the AO3400A")
c.R("R122", "100k", "VIN_EXT_P", "BOOST_INH", note="Gate 3.45 V at 10.8 V, 12.4 V at the 38.9 V TVS clamp")
c.R("R123", "47k", "BOOST_INH", "GND")
sense("R124", "R125", "C125", "VIN_BUS", "VIN_BUS_SENSE")

# --------------------------------------------------------------------------------------------
c.block("+3V3 and +3V3_AUX: two TLV62569 2 A bucks from +5V, 1.5 MHz")
# Probe rail: 550 mA max (docs/architecture.md, power budget), plus +3V3_BUS through U44 (616 mA limit): 1.17 A. AUX rail: the 3V3_OUT eFuse, 1 A ceiling.
# Ripple 3.3 x (1 - 3.3/5) / (2.2 µH x 1.5 MHz) = 0.34 A p-p; peak 2.2 A at the 2 A rating.
for u, l, cin, cout, rt, rb, out, tag in (("U9", "L2", "C27", "C28", "R17", "R18", "+3V3", "B3V3"),
                                         ("U10", "L3", "C29", "C30", "R19", "R20", "+3V3_AUX", "B3V3A")):
    c.part(u, "Regulator_Switching:TLV62569DBV", "TLV62569DBVR", "Package_TO_SOT_SMD:SOT-23-5", "C141836",
           {4: "+5V", 1: "+5V", 3: f"{tag}_SW", 5: f"{tag}_FB", 2: "GND"},
           "EN tied to VIN: always on (the AUX rail is switched downstream by the 3V3_OUT eFuse). "
           "Runs at 100 % duty when +5V sags to 4.8 V on a USB port")
    c.C(cin, "10µF 25V", "+5V", "GND", fp=C0805, note="Input, datasheet 4.7 µF minimum")
    c.part(l, "Device:L", "2.2µH", "Inductor_SMD:L_Changjiang_FXL0420", "C167206", {1: f"{tag}_SW", 2: out},
           "FXL0420-2R2-M: Isat 5 A, Irms 4.5 A, 58 mΩ. Datasheet standard pair: 2.2 µH with 10-22 µF")
    c.C(cout, "22µF 25V", out, "GND", fp=C1206, note="Output, X5R: ~15 µF at 3.3 V DC bias, within 10-47 µF")
    c.R(rt, "100k", out, f"{tag}_FB", note="Feedback top")
    c.R(rb, "22k", f"{tag}_FB", "GND", note="Feedback bottom: 0.6 V x (1 + 100/22) = 3.33 V; R2 under 200 kΩ")

# --------------------------------------------------------------------------------------------
c.block("MCU: STM32H723ZGT6, decoupling, 25 MHz HSE, debug connector")
MCU_SYM = "MCU_ST_STM32H7:STM32H723ZGTx"


def mcu_pins():
    """{pin number: net} for the MCU: signals from hardware/mcu-pins.csv (ARCHET_MCU_CSV overrides it: tests),
    supplies here."""
    sym = Libraries().resolve(MCU_SYM)
    by_name = {}
    for num, name in pin_names(sym).items():
        by_name.setdefault(name, []).append(num)
        by_name.setdefault(name.split("(")[0], []).append(num)   # "PA13(JTMS" -> "PA13"
    pins = {}
    with open(os.environ.get("ARCHET_MCU_CSV") or os.path.join(HW, "mcu-pins.csv"), encoding="utf-8") as f:
        for row in csv.DictReader(f):
            (num,) = set(by_name[row["pin"].split("-")[0]])          # "PH0-OSC_IN" -> "PH0"
            pins[num] = row["net"]
    supplies = {"VDD": "+3V3", "VSS": "GND", "VSSA": "GND", "VDDA": "VDDA", "VREF+": "VDDA",
                "VBAT": "+3V3", "VDD33USB": "+3V3", "PDR_ON": "+3V3", "VCAP": "VCAP",
                "BOOT0": "BOOT0", "NRST": "NRST"}
    for name, net in supplies.items():
        for num in by_name[name]:
            pins[num] = net
    return pins


c.part("U11", MCU_SYM, "STM32H723ZGT6", "Package_QFP:LQFP-144_20x20mm_P0.5mm", "C730146", mcu_pins(),
       "550 MHz Cortex-M7, LQFP-144 (no BGA). Signal pins: hardware/mcu-pins.csv; unlisted pins left "
       "unconnected (analog-capable inputs, reset state). PDR_ON high: internal power-on reset")
for i in range(31, 42):
    c.C(f"C{i}", "100nF", "+3V3", "GND", note="VDD decoupling, one per VDD pin (11), against the pin")
c.C("C42", "10µF 25V", "+3V3", "GND", fp=C0805, note="VDD bulk, datasheet 4.7 µF")
c.C("C43", "2.2µF", "VCAP", "GND", note="VCAP1, datasheet 2.2 µF ESR < 100 mΩ per pin (LDO supply)")
c.C("C44", "2.2µF", "VCAP", "GND", note="VCAP2")
c.part("FB1", "Device:FerriteBead_Small", "600Ω@100MHz", "Inductor_SMD:L_0603_1608Metric", "C1002",
       {1: "+3V3", 2: "VDDA"}, "GZ1608D601TF: 200 mA, 0.45 Ω. Separates VDDA/VREF+ (ADC, DAC) from VDD noise")
c.C("C45", "1µF 50V", "VDDA", "GND", note="VDDA/VREF+ bulk, datasheet 1 µF")
c.C("C46", "100nF", "VDDA", "GND", note="VDDA/VREF+ HF")
c.C("C47", "100nF", "+3V3", "GND", note="VDD33USB decoupling (internal FS PHY: ROM DFU on J2)")
c.R("R175", "33", "PPS", "PPS_IN", note="PPS loopback PG8 -> PA0 (TIM5_CH1, AF2): input capture of the "
    "PPS edge; TIM2_CH1 is BUS_LATCH (PA15). TIM2 reset needs no wire: ETH PPS is TIM2 ITR4 (RM0468 table 355)")
c.R("R21", "22k", "BOOT0", "GND", note="BOOT0 low: boot from flash. GO held through R24 (1k): 3.16 V, "
    "ROM bootloader at reset")
c.R("R24", "1k", "GO_BTN", "BOOT0", note="GO is also BOOT0: held at power-up or reset, it enters the ROM "
    "bootloader (DFU on J2); once running, BOOT0 is ignored. GO_BTN is read by the FPGA (pin 41)")

# Programming with no probe (architecture.md, "Programming a board with no debug probe"): the ROM bootloader through
# USB FS DFU (J2), GO held at reset. AN2606 rev 71 table 143 (STM32H72x/73x): USART1 PA9/PA10, USART2 PA2/PA3,
# USART3 PB10/PB11 or PD8/PD9, I2C1-3, SPI1/3/4, FDCAN1, DFU on PA11/PA12. PD8/PD9 now carry FMC_AD13/14: J6 is the
# UART8 console only, no bootloader port (no UART reaches the ROM bootloader in F-cs6); the DFU on J2 (PA11/PA12)
# and SWD on J4 stay.
# J6: a plain console (GND, RXD, TXD) treated as an external port (decision of Thomas, 12/12/2026: it may also go to
# the target or other devices of a HIL bench): pluggable 3.5 mm terminal at the board edge, 100 Ω series and ESD
# on each line. The FTDI pads (BOOT0, VCC, RTS) and D8, R177, D9 are gone.
c.part("J6", "Connector:Screw_Terminal_01x03", "CONSOLE GND/RX/TX", "Archet:KF2EDGR-3.5-3P", "C441172",
       {1: "GND", 2: "CONSOLE_RX_J", 3: "CONSOLE_TX_J"},
       "KF2EDGR-3.5-3P pluggable header (plug KF2EDGK-3.5-3P, C440848): 1 GND, 2 RXD (into the probe, UART8 RX "
       "PE0), 3 TXD (UART8 TX PE1), 3.3 V levels. Same family and pole count as J9 (FIELD H/L/GND): silkscreen "
       "'CONSOLE' against 'FIELD'. PE0 / PE1 are FT pins: a 5 V device is accepted while the probe is powered only "
       "(DS13313 table 9: FT inputs up to VDD + 4 V with VDD on); probe off, the 100 Ω limits the current a 5 V "
       "TXD pushes into PE0")
for r, net in (("R270", "CONSOLE_RX"), ("R271", "CONSOLE_TX")):
    c.R(r, "100", net + "_J", net, note="Series 100 Ω of the console port at the terminal: limits the current of a "
        "short, a 5 V or a wrong plug into PE0 / PE1" if r == "R270" else "")
c.part("U72", *ESD, {1: "CONSOLE_RX_J", 2: "CONSOLE_TX_J", 3: "GND", 8: "GND"},
       "Console ESD at J6, flow-through, channels 3 and 4 free; VRWM 5.5 V")
c.C("C48", "100nF", "NRST", "GND", note="NRST filter, datasheet 100 nF; internal pull-up")
c.part("Y1", "Device:Crystal_GND24", "25MHz", "Crystal:Crystal_SMD_3225-4Pin_3.2x2.5mm", "C9006",
       {1: "HSE_IN", 3: "HSE_OUT", 2: "GND", 4: "GND"},
       "X322525MOB4SI: ±10 ppm, CL 12 pF, ESR 50 Ω max. MCU HSE only: the RMII PHY has its own crystal (Y3), "
       "PA1 being the REF_CLK input")
c.C("C49", "15pF", "HSE_IN", "GND", note="Load: 2 x (12 pF - ~4.5 pF stray) = 15 pF")
c.C("C50", "15pF", "HSE_OUT", "GND", note="Load, second")
c.part("J4", "Connector:Conn_ARM_SWD_TagConnect_TC2030", "MCU debug (TC2030)",
       "Connector:Tag-Connect_TC2030-IDC-FP_2x03_P1.27mm_Vertical", "",
       {1: "+3V3", 2: "MCU_SWDIO", 3: "NRST", 4: "MCU_SWCLK", 5: "GND", 6: "MCU_SWO"},
       "Footprint only, nothing to buy (as on Bornier): J-Link through the SEGGER 6-pin Needle Adapter or "
       "the Tag-Connect TC2030-CTX cable. SWD, SWO and reset; the console goes over SWO or USB")

# --------------------------------------------------------------------------------------------
c.block("FPGA power: +1V1 (VCC) and +2V5 (VCCAUX) TLV62569 bucks from +3V3, ECP5 decoupling")
# Lattice FPGA-DS-02012 v3.4 (supplies: table 3.3 ramp 0.01-10 V/ms monotonic; table 3.8 static ICC 77 mA,
# ICCAUX 16 mA, ICCIO 0.5 mA per bank for the 25F), FPGA-TN-02038 v2.1 (hardware checklist: table 3.1 filtering,
# section 3.2 ferrite, section 4 power sequencing). TI TLV62569 SLVSDG1C (EN to VIN, tSS 800 µs for the DBV; Table 4
# output filter; R2 <= 200 kΩ).
# Sequencing (TN-02038 section 4): VCCIO before or together with VCC and VCCAUX. Every VCCIO is +3V3, and both
# bucks run from +3V3 with EN tied to VIN: they cannot start before the +3V3 they are fed from.
# Ramp: the 800 µs soft start gives 1.1 V / 0.8 ms = 1.4 V/ms and 2.5 V / 0.8 ms = 3.1 V/ms, inside 0.01-10 V/ms.
# Not simulated; while +3V3 itself rises (its own 800 µs soft start) the 2.5 V converter may track it at 100 % duty.
for u, l, cin, couts, rt, rb, out, tag, top, bottom, vout in (
        ("U14", "L6", "C51", ("C170",), "R246", "R247", "+1V1", "B1V1", "100k", "120k", "0.6 V x (1 + 100/120) = 1.100 V"),
        ("U71", "L7", "C52", ("C172",), "R248", "R249", "+2V5", "B2V5", "150k", "47k",
         "47 kΩ + R272 470 Ω (decision of Thomas, 12/12/2026: palette values): 0.6 V x (1 + 150/47.47) = 2.496 V; "
         "worst case with VFB 0.588-0.612 V (datasheet 6.5) and 1 % resistors 2.41-2.59 V, inside the "
         "2.375-2.625 V of VCCAUX (DS-02012 table 3.2)")):
    c.part(u, "Regulator_Switching:TLV62569DBV", "TLV62569DBVR", "Package_TO_SOT_SMD:SOT-23-5", "C141836",
           {4: "+3V3", 1: "+3V3", 3: f"{tag}_SW", 5: f"{tag}_FB", 2: "GND"},
           f"ECP5 {'VCC (core)' if out == '+1V1' else 'VCCAUX'} {out[1:].replace('V', '.')} V: EN tied to VIN, "
           "starts with +3V3 (VCCIO first, TN-02038 section 4); 2 A for "
           + ("77 mA static (DS-02012 table 3.8) plus the dynamic current of the gateware" if out == "+1V1"
              else "16 mA static (DS-02012 table 3.8)"))
    c.C(cin, "10µF 25V", "+3V3", "GND", fp=C0805, note="Input, datasheet 4.7 µF minimum")
    c.part(l, "Device:L", "2.2µH", "Inductor_SMD:L_Changjiang_FXL0420", "C167206", {1: f"{tag}_SW", 2: out},
           "FXL0420-2R2-M, as L2/L3. Datasheet table 4: 2.2 µH with " + ("2 x 22 µF for 0.6-1.2 V" if out == "+1V1"
                                                                       else "10, 22 or 2 x 22 µF above 1.8 V"))
    for k, cout in enumerate(couts):
        c.C(cout, "22µF 25V", out, "GND", fp=C1206,
            note="Output, X5R. " + ("Datasheet table 4 validates 2 x 22 µF below 1.2 V; here 22 µF at the inductor "
                                    "plus the 3 x 10 µF + 6 x 100 nF of the VCC pins (30.6 µF): 52.6 µF nominal, close "
                                    "to the validated point (decision of Thomas, 12/12/2026: C171 removed)"
                                    if out == "+1V1" else "Datasheet table 4: 22 µF, within 10-47 µF")
            if k == 0 else "")
    c.R(rt, top, out, f"{tag}_FB", note="Feedback top")
    low = "B2V5_FBL" if out == "+2V5" else "GND"
    c.R(rb, bottom, f"{tag}_FB", low, note=f"Feedback bottom: {vout}; R2 under 200 kΩ (datasheet 8.2.2.2)")
    if out == "+2V5":
        c.R("R272", "470", low, "GND", note="Feedback bottom, second half: 47.47 kΩ in all")
c.part("FB3", "Device:FerriteBead_Small", "120Ω@100MHz", "Inductor_SMD:L_0603_1608Metric", "C14709",
       {1: "+2V5", 2: "FPGA_VCCAUX"},
       "Murata BLM18PG121SN1D (basic): 120 Ω at 100 MHz, 50 mΩ DC, 2 A. TN-02038 section 3.2: 120-240 Ω at 100 MHz, "
       "ESR 0.025-0.10 Ω on non-PLL rails; 50 mΩ x 16 mA = 0.8 mV, under 1 % of 2.5 V")

c.block("FPGA: Lattice ECP5 LFE5U-25F-6TG144C, slave SPI configuration, safe states, JTAG and rescue pads")
# Sources: FPGA-SC-02033 rev 2.0 (TQFP144 pinout), FPGA-TN-02039 v2.6 (sysCONFIG: table 4.5 default pin states,
# table 4.6 CFGMDN, sections 4.6-4.7, table 6.3 slave SPI port, p. 23 GPIO default state), FPGA-TN-02038 v2.1
# (tables 6.1 JTAG and 6.2 configuration pull-ups), FPGA-DS-02012 v3.4 (table 3.7 IPU / IPD, slave SPI fCCLK 60 MHz).
# Grade C (0-85 °C) for the first spin (decision of Thomas, 11/12/2026); -6TG144I later, same footprint.
FPGA_SYM = "Archet:LFE5U-25F-6TG144"
# One ECP5 pin table (symbols.py, from Lattice FPGA-SC-02033 rev 2.0): supplies and dedicated pins by name.
_TG144 = ecp5_tg144_pins()
_by_name = lambda name: tuple(p for p, (n, _) in sorted(_TG144.items()) if n == name)   # noqa: E731
VCC_PINS = _by_name("VCC")
VCCAUX_PINS = _by_name("VCCAUX")
VCCIO_PINS = {b: _by_name(f"VCCIO{b}") for b in (0, 1, 2, 3, 6, 7, 8)}
FPGA_GND_PINS = _by_name("GND") + _by_name("VSSIO6")
FPGA_NC = _by_name("NC")
# Dedicated configuration and JTAG pins, and the bank 8 pins of the slave SPI port (TN-02039 table 6.3).
# CFGMDN[2:0] = 001 selects SSPI (TN-02039 table 4.6: CFGMDN2 = 0, CFGMDN1 = 0, CFGMDN0 = 1): CFG_0 pulled up,
# CFG_1 and CFG_2 grounded ("External <500 Ω pull-down resistors ensure that the CFGMDN pin senses a low", section
# 4.6.1; TN-02038 table 6.2: "0 = GND"). DOUT (51) drives high from power-up (section 4.7.2): open.
_CONFIG_NETS = {"CCLK": "FPGA_CCLK_IN", "INITN": "FPGA_INITN_IN", "DONE": "FPGA_DONE", "PROGRAMN": "FPGA_PROGRAMN",
                "CFG_0": "FPGA_CFG0", "CFG_1": "GND", "CFG_2": "GND",
                "TDO": "FPGA_TDO", "TDI": "FPGA_TDI", "TCK": "FPGA_TCK", "TMS": "FPGA_TMS"}
FPGA_RESERVED = set(RESERVED)               # the CSV "config" rows (fpga_pins.py): never reused
FPGA_CONFIG = ({_by_name(name)[0]: net for name, net in _CONFIG_NETS.items()}
               | {p: f"FPGA_{RESERVED[p][0]}" for p in sorted(FPGA_RESERVED) if RESERVED[p][0] != "DOUT"})
assert len(VCC_PINS) == 6 and len(VCCAUX_PINS) == 4 and len(FPGA_NC) == 2 and len(FPGA_CONFIG) == 15


def _fpga_rows():
    """Rows of the FPGA pin list (written by fpga_pins.py), read once; ARCHET_FPGA_CSV overrides the file (tests)."""
    if not hasattr(_fpga_rows, "rows"):
        path = os.environ.get("ARCHET_FPGA_CSV") or os.path.join(HW, "fpga-io-ecp5.csv")
        with open(path, encoding="utf-8") as f:
            _fpga_rows.rows = list(csv.DictReader(f))
    return _fpga_rows.rows


def fpga_io():
    """{pin: (net, dir)} of the user IOs. The net on the pin is the signal name, except where fpga_pins.NET_AT_PIN
    says otherwise: TDO on the SWO wire (no part), FMC_CLK and FPGA_REFCLK on their _IN net past the 33 Ω series at
    the MCU (R261, R262), as FPGA_CCLK / FPGA_CCLK_IN across R26."""
    rows = _fpga_rows()
    io = {row["pin"]: (net_at_pin(row["signal"]), row["dir"]) for row in rows if row["dir"]}
    config = {int(row["pin"]) for row in rows if row["group"] == "config"}
    assert config == FPGA_RESERVED, sorted(config ^ FPGA_RESERVED)
    supplies = set(VCC_PINS) | set(VCCAUX_PINS) | {p for ps in VCCIO_PINS.values() for p in ps} | set(FPGA_GND_PINS)
    assert not {int(p) for p in io} & (set(FPGA_CONFIG) | FPGA_RESERVED | supplies | set(FPGA_NC))
    assert len(io) + len(FPGA_RESERVED) == 98, len(io)
    return io


def fpga_groups():
    """{pin: (group, bank)} of the CSV rows that carry a signal (spare and configuration rows excluded)."""
    return {row["pin"]: (row["group"], row["bank"]) for row in _fpga_rows()
            if row["dir"] and row["group"] not in ("spare", "config")}


def fpga_pins():
    """{pin number: net} for the ECP5: IOs from the CSV, supplies and configuration here."""
    pins = {p: net for p, (net, _) in fpga_io().items()}
    pins.update({p: "+1V1" for p in VCC_PINS} | {p: "FPGA_VCCAUX" for p in VCCAUX_PINS}
                | {p: "+3V3" for bank in VCCIO_PINS.values() for p in bank} | {p: "GND" for p in FPGA_GND_PINS})
    pins.update(FPGA_CONFIG)
    return pins


c.part("U13", FPGA_SYM, "LFE5U-25F-6TG144C", "Package_QFP:TQFP-144_20x20mm_P0.5mm", "C19979187", fpga_pins(),
       "SWD/JTAG/SWO engine, configured by the MCU in slave SPI mode (SPI3: CCLK, MOSI, MISO; SN, PROGRAMN, INITN, "
       "DONE on GPIOs). IO pins: hardware/fpga-io-ecp5.csv. LCSC C19979187 is extended with no JLCPCB stock: "
       "consigned part (Mouser / DigiKey). Before DONE every user IO is tristated with a weak pull-down, 30-150 µA "
       "(TN-02039 p. 23, DS-02012 table 3.7); D[7:0] have none")
# TN-02038 table 3.1 (ECP5 1.1 V): VCC 3 x 10 µF + 100 nF per pin; VCCAUX 120 Ω ferrite + 10 µF + 100 nF per pin;
# VCCIO 10 µF + 100 nF per pin. 10 µF: the 0805 25 V line (TN-02038 table 3.2: 10 µF in 0603, 0805 next best).
# (reference, value, rail, pin served)
FPGA_DECOUPLING = (
    ("C53", "10µF 25V", "+1V1", 20), ("C54", "10µF 25V", "+1V1", 66), ("C55", "10µF 25V", "+1V1", 130),
    ("C56", "100nF", "+1V1", 20), ("C57", "100nF", "+1V1", 29), ("C58", "100nF", "+1V1", 38),
    ("C59", "100nF", "+1V1", 66), ("C60", "100nF", "+1V1", 83), ("C142", "100nF", "+1V1", 130),
    ("C143", "10µF 25V", "FPGA_VCCAUX", 53), ("C144", "100nF", "FPGA_VCCAUX", 17),
    ("C145", "100nF", "FPGA_VCCAUX", 53), ("C146", "100nF", "FPGA_VCCAUX", 96), ("C147", "100nF", "FPGA_VCCAUX", 132),
    ("C148", "10µF 25V", "+3V3", 137), ("C149", "100nF", "+3V3", 137),
    ("C150", "10µF 25V", "+3V3", 122), ("C151", "100nF", "+3V3", 122),
    ("C152", "10µF 25V", "+3V3", 100), ("C153", "100nF", "+3V3", 100),
    ("C154", "10µF 25V", "+3V3", 70), ("C155", "100nF", "+3V3", 70),
    ("C156", "10µF 25V", "+3V3", 86), ("C157", "100nF", "+3V3", 86),
    ("C162", "10µF 25V", "+3V3", 16), ("C163", "100nF", "+3V3", 16),
    ("C164", "10µF 25V", "+3V3", 36), ("C165", "100nF", "+3V3", 36),
    ("C166", "10µF 25V", "+3V3", 9), ("C167", "100nF", "+3V3", 9),
    ("C168", "10µF 25V", "+3V3", 43), ("C169", "100nF", "+3V3", 43))
for ref, val, rail, pin in FPGA_DECOUPLING:
    what = ("VCC" if pin in VCC_PINS else "VCCAUX" if pin in VCCAUX_PINS else
            "VCCIO" + str(next(b for b, ps in VCCIO_PINS.items() if pin in ps)))
    c.C(ref, val, rail, "GND", fp=C0805 if val.startswith("10µ") else None, note=f"{what} pin {pin}, TN-02038 table 3.1")
# Slave SPI configuration from the MCU (SPI3), TN-02039 tables 4.5, 4.6, 6.3; TN-02038 tables 6.1, 6.2
c.R("R26", "33", "FPGA_CCLK", "FPGA_CCLK_IN", note="CCLK series termination. Layout: at the MCU pin (PC10, SPI3_SCK). "
    "TN-02038 table 6.2 note 1: 22-80 Ω, near the TX side. Pull-up R267 on the FPGA side")
c.R("R267", "1k", "+3V3", "FPGA_CCLK_IN", note="CCLK pull-up 1 kΩ to VCCIO8, as TN-02038 v2.1 figure 6.2 (SRAM via "
    "SPI from a host) and table 6.2 (MCLK/CCLK: 510 Ω-1 kΩ pull-up) (decision of Thomas, 12/12/2026). CCLK high "
    "while the MCU pin is high-Z; 3.3 mA from PC10 while SCK sits low (SPI mode 0 idle)")
c.R("R27", "1k", "FPGA_PROGRAMN", "GND", note="FPGA held in initialization (configuration cleared, IOs tristated) "
    "while the MCU pin is high-Z. PROGRAMN 'always has an active pull-up' (DS-02012 pin description), 150 µA at "
    "most (table 3.7 IPU): 0.15 V across 1 kΩ, under VIL. TN-02038 table 6.2 gives a 4.7 kΩ pull-up, for a board "
    "that boots on its own from a flash; here the MCU loads the bitstream, so the FPGA stays cleared until the MCU "
    "drives PROGRAMN (decision of 11/12/2026). Firmware rule: hold PROGRAMN low longer than tINITL, then wait for "
    "INITN high before any new pulse (TN-02039 4.6.2 p. 15: no falling edge on PROGRAMN during initialization)")
c.R("R28", "4.7k", "+3V3", "FPGA_DONE", note="DONE: open drain with a weak pull-up (TN-02039 4.6.4); external 4.7 kΩ "
    "to VCCIO8, read by the MCU (PG5)")
c.R("R182", "4.7k", "+3V3", "FPGA_INITN_IN", note="INITN pull-up, TN-02038 table 6.2 (open drain, TN-02039 4.6.3)")
c.R("R252", "1k", "FPGA_INITN", "FPGA_INITN_IN", note="Layout: at the MCU pin (PC11). Limits the current if the ROM "
    "bootloader drives PC11 (SPI3 MISO, AN2606) while the ECP5 holds INITN low: 3.3 mA. The MCU only reads INITN.")
c.R("R183", "4.7k", "+3V3", "FPGA_CFG0", note="CFG_0 = CFGMDN0 = 1: slave SPI with CFG_1 and CFG_2 grounded "
    "(TN-02039 table 4.6; 4.7 kΩ recommended, 4.6.1)")
c.R("R184", "4.7k", "+3V3", "FPGA_SN", note="SN pull-up 4.7 kΩ, TN-02039 table 6.3 note 1: the FPGA ignores CCLK "
    "while the MCU pin is high-Z")
c.R("R185", "4.7k", "+3V3", "FPGA_HOLDN", note="HOLDN high: no suspend. TN-02039 v2.6 contradicts itself: table "
    "4.5 (p. 14) gives HOLDN a pull-up, section 4.7.1 (p. 18) a weak pull-down outside MSPI with 4.7-10 kΩ "
    "recommended. Against a 150 µA pull-down (DS-02012 table 3.7), 10 kΩ gives 1.8 V (< VIH 2.0 V), 4.7 kΩ 2.6 V")
c.R("R240", "4.7k", "FPGA_TCK", "GND", note="TCK has no pull-up: 4.7 kΩ pull-down against spurious TAP clocks at "
    "power-up (TN-02039 JTAG section, TN-02038 table 6.1)")
for r, net in (("R241", "FPGA_TDI"), ("R242", "FPGA_TMS"), ("R243", "FPGA_TDO")):
    c.R(r, "4.7k", "+3V3", net, note="TDI, TMS, TDO: 4.7 kΩ pull-up to VCCIO8, TN-02038 table 6.1" if r == "R241" else "")
c.R("R29", "4.7k", "+3V3", "SHIELD_OE_N", note="Shield drivers off until the bitstream drives OE_N low. Against the "
    "150 µA configuration pull-down (DS-02012 table 3.7): 3.3 - 0.71 = 2.6 V, above VIH (10 kΩ gave 1.8 V). On "
    "+3V3, not +3V3_OUT: a self-powered shield stays disabled with +3V3_OUT off (0.7 mA into an unpowered shield)")
# Pads to solder a wire to (first spin rescue, bottom side, no connector): FPGA JTAG with a ground beside it, the
# spare FPGA IO, and the probe points of the ULPI and FMC links (brief section 6).
TP = ("Connector:TestPoint", "TestPoint:TestPoint_Pad_D1.5mm")
PADS = [("TP1", "FPGA_TDI", "TDI", "FPGA JTAG pad (VCCIO8, 4.7 kΩ pulls): solder a wire, no connector"),
        ("TP2", "FPGA_TDO", "TDO", ""), ("TP3", "FPGA_TMS", "TMS", ""), ("TP4", "FPGA_TCK", "TCK", ""),
        ("TP5", "GND", "GND", "Ground pad beside the JTAG pads")]
SPARES = sorted(net for net, _ in fpga_io().values() if net.startswith("SPARE_"))
PADS += [(f"TP{6 + k}", net, net, "Spare FPGA IO pad, bottom side: solder a wire" if k == 0 else "")
         for k, net in enumerate(SPARES)]
RESCUE = ("ULPI_DIR", "ULPI_NXT", "ULPI_CK", "FMC_CLK", "FMC_NE1", "FMC_NWAIT", "FMC_AD0")
PADS += [(f"TP{6 + len(SPARES) + k}", net, net, "Probe pad, first spin: ULPI and FMC timing at the MCU" if k == 0 else "")
         for k, net in enumerate(RESCUE)]
# JTAG rescue, completed (TN-02038 v2.1 section 6 p. 15: route TCK, TMS, TDI, TDO "to a common test header along with
# VCCIO8 and ground"): VCCIO8 (+3V3) for the programmer reference, and PROGRAMN to hold or restart the configuration.
JTAG_EXTRA = ("+3V3", "FPGA_PROGRAMN")
PADS += [(f"TP{6 + len(SPARES) + len(RESCUE) + k}", net, "VCCIO8" if net == "+3V3" else "PROGRAMN",
          "JTAG rescue pad: VCCIO8 reference and PROGRAMN (TN-02038 section 6)" if k == 0 else "")
         for k, net in enumerate(JTAG_EXTRA)]
for ref, net, val, note in PADS:
    c.part(ref, TP[0], val, TP[1], "", {1: net}, note)
# MCU-FPGA link (Core FMC link sheet): series terminations of the two MCU-driven clocks, NWAIT idle level.
for r, net, pin in (("R261", "FMC_CLK", "PD3"), ("R262", "FPGA_REFCLK", "PC9")):
    c.R(r, "33", net, net + "_IN", note=f"Series termination of the MCU-driven clock. Layout: at the MCU pin ({pin}); "
        f"{net} stays on the MCU pin, {net}_IN runs to the FPGA")
c.R("R259", "4.7k", "+3V3", "FMC_NWAIT", note="NWAIT inactive (high) while the FPGA is unconfigured (150 µA "
    "pull-down: 2.6 V): an FMC access before DONE does not stall the bus (RM0468, synchronous WAITEN). Firmware "
    "rule: WAITPOL = 0 (NWAIT active low) in FMC_BCR1, which this pull-up assumes. LPF PULLMODE=NONE")

# --------------------------------------------------------------------------------------------
c.block("USB HS: USB3320C ULPI PHY, 24 MHz oscillator, 1.8 V LDO")
# Microchip DS00001792F. Device mode, ULPI output clock mode (figure 8-1), 3.3 V supply on VBAT and VDD33
# (figure 5-7), VDDIO 3.3 V. ~47 mA in HS: 11 mA (3.3 V) + 30 mA (1.8 V) + 6 mA (VDDIO).
c.part("U15", "Archet:USB3320C-EZK", "USB3320C-EZK-TR", "Package_DFN_QFN:QFN-32-1EP_5x5mm_P0.5mm_EP3.3x3.3mm",
       "C132156",
       {22: "PHY_VBUS", 18: "USB_DP", 19: "USB_DM", 23: "+3V3",
        26: "PHY_REFCLK", 24: "PHY_RBIAS", 8: "+3V3", 11: "+3V3", 14: "+3V3",
        1: "ULPI_CK", 31: "ULPI_DIR_PHY", 2: "ULPI_NXT_PHY", 29: "ULPI_STP",
        3: "ULPI_D0", 4: "ULPI_D1", 5: "ULPI_D2", 6: "ULPI_D3", 7: "ULPI_D4", 9: "ULPI_D5", 10: "ULPI_D6",
        13: "ULPI_D7", 27: "ULPI_RST",
        21: "+3V3", 20: "+3V3", 32: "+3V3", 28: "+1V8", 30: "+1V8", 33: "GND"},
       "RESETB low: suspended, all ULPI outputs high-Z (CLKOUT included). REFSEL = 111: 24 MHz. ID on VDD33: "
       "no ID detection. CPEN, SPK_L/R unused, pin 12 must stay unconnected. Exposed pad = only GND")
c.part("U16", "Regulator_Linear:ME6211C18M5", "ME6211C18M5G-N", "Package_TO_SOT_SMD:SOT-23-5", "C236671",
       {1: "+5V", 2: "GND", 3: "+5V", 5: "+1V8"},
       "From +5V, not +3V3: 1.8 V is up before VDDIO (3.3 V), as the absolute maximum ratings require "
       "(VDDIO 0.7 V max while VDD18 = 0). 30 mA: 0.1 W")
c.C("C61", "1µF 50V", "+5V", "GND", note="LDO input, datasheet 1 µF")
c.C("C62", "1µF 50V", "+1V8", "GND", note="LDO output, datasheet 1 µF ceramic")
c.C("C63", "100nF", "+1V8", "GND", note="VDD18 pin 28")
c.C("C64", "100nF", "+1V8", "GND", note="VDD18 pin 30")
c.C("C65", "10µF 25V", "+3V3", "GND", fp=C0805, note="COUT: VDD33 pin 20, datasheet 2.2 µF < 1 Ω ESR; 0805 25 V "
    "keeps well above 2.2 µF at 3.3 V DC bias")
c.C("C66", "100nF", "+3V3", "GND", note="CBYP: VBAT pin 21")
c.C("C67", "100nF", "+3V3", "GND", note="CBYP: VDDIO pin 32")
c.R("R30", "10k", "VBUS_HS_CONN", "PHY_VBUS", note="RVBUS, device mode 10 kΩ (table 5-7): J5 VBUS, ahead of "
    "Q11 (session valid as soon as the host turns VBUS on). Internal clamp up to 30 V covers a 20 V source by mistake")
c.R("R31", "8.2k", "PHY_RBIAS", "GND", note="RBIAS 8.06 kΩ 1 % (datasheet), as 8.2 kΩ // 470 kΩ (R274) = 8.060 kΩ "
    "from preferred 1 % lines, close to the pin")
c.R("R274", "470k", "PHY_RBIAS", "GND", note="In parallel with R31")
c.R("R33", "10k", "ULPI_RST", "GND", note="PHY held in reset (RESETB has no internal pull) until the firmware "
    "drives PA8 high: ULPI_CK quiet on PA5 = SPI1_SCK of the ROM bootloader")
c.R("R260", "47k", "ULPI_CK", "GND", note="Output clock mode strap: CLKOUT is read at start-up and must be below "
    "0.4 x VDDIO for the ULPI output clock (DS00001792F 5.4.1 p. 20, 4.5 p. 12); with RESETB low it is high-Z, the "
    "MCU pin (PA5) is not configured yet")
# First spin rescue (docs ulpi-pc2c-pc3c, brief section 6): DIR and NXT reach the MCU only through the PC2_C / PC3_C
# analog switches (1 mA absolute maximum). A series resistor at the PHY limits the current of a contention.
for r, net in (("R244", "ULPI_DIR"), ("R245", "ULPI_NXT")):
    c.R(r, "100", net + "_PHY", net, note="Series resistor at the PHY pin, provisional value: to be set with the "
        "answer of ST (PC2_C / PC3_C, 1 mA). 100 Ω x ~7 pF: ~0.7 ns of the 7.7 ns margin" if r == "R244" else "")
# Reference: a 24 MHz 3.3 V CMOS oscillator on REFCLK instead of a crystal (decision of Thomas, 12/12/2026), XO open.
# DS00001792F: pin 25 XO "When using an external clock on REFCLK, this pin should be floated"; 5.4.2: REFCLK "can be
# driven with a square wave from 0V to as high as 3.6V"; digital IO characteristics (section 4): REFCLK VIH
# 0.68 x VDD18 to VDD33; table 4-3
# duty 20-80 %, ±500 ppm; 5.4.4: REFCLK may run while RESETB is low. REFSEL[2:0] = 111 (24 MHz) unchanged.
# No 24 MHz oscillator in the JLCPCB basic or preferred libraries: YXC YSO110TR, the most stocked (extended).
c.part("X1", "Oscillator:ASE-xxxMHz", "24MHz", "Archet:Oscillator_SMD_YXC_YSO110TR-4Pin_3.2x2.5mm", "C5203548",
       {1: "+3V3", 2: "GND", 3: "PHY_REFCLK", 4: "+3V3"},
       "YXC OT2EL4C4JI-111OLP-24M (YSO110TR series, datasheet rev. YXC): 1.8-3.3 V, CMOS, VOH >= 90 % VDD, duty "
       "45-55 %, ±10 ppm (USB HS budget ±500 ppm), 5 mA max at 3.3 V, start-up 3 ms max; pin 1 tri-state, enabled "
       "high or open: tied to +3V3. Pinout 1 OE, 2 GND, 3 OUT, 4 VDD; footprint from the YXC recommended land "
       "pattern (footprints.py)")
c.C("C173", "100nF", "+3V3", "GND", note="X1 VDD: 0.01-0.1 µF required (YSO110TR note 1), against pin 4")

# --------------------------------------------------------------------------------------------
c.block("Ethernet: LAN8742A RMII PHY, 25 MHz crystal, line termination, RJ45 LEDs")
# Microchip DS00001989A. REF_CLK Out mode (§3.7.4.2): the PHY makes the 50 MHz REF_CLK from its own 25 MHz
# crystal and drives PA1; nINT is then not available, the link is polled over MDIO. Internal 1.2 V regulator
# (REGOFF low), single 3.3 V supply (figure 3-23). Straps by the internal pulls: MODE = 111 (all capable,
# auto-negotiation), PHYAD = 0.
c.part("U17", "Interface_Ethernet:LAN8742A", "LAN8742A-CZ-TR",
       "Archet:VQFN-24-1EP_4x4mm_P0.5mm_EP2.5x2.5mm", "C621424",
       {1: "+3V3", 2: "ETH_LED2", 3: "ETH_LED1", 4: "ETH_XTAL2", 5: "ETH_XTAL1", 6: "ETH_VDDCR",
        7: "RMII_RXD1", 8: "RMII_RXD0", 9: "+3V3", 11: "RMII_CRS_DV", 12: "RMII_MDIO", 13: "RMII_MDC",
        14: "RMII_REF_CLK", 15: "ETH_PHY_RST", 16: "RMII_TX_EN", 17: "RMII_TXD0", 18: "RMII_TXD1", 19: "+3V3",
        20: "ETH_TXN", 21: "ETH_TXP", 22: "ETH_RXN", 23: "ETH_RXP", 24: "ETH_RBIAS", 25: "GND"},
       "nINT/REFCLKO = 50 MHz REF_CLK to PA1 (nINTSEL low). RXER/PHYAD0 unused: internal pull-down, PHY "
       "address 0. Exposed pad = only GND, via array")
c.part("Y3", "Device:Crystal_GND24", "25MHz", "Crystal:Crystal_SMD_3225-4Pin_3.2x2.5mm", "C9006",
       {1: "ETH_XTAL1", 3: "ETH_XTAL2_Y", 2: "GND", 4: "GND"},
       "X322525MOB4SI, as Y1: ±10 ppm, CL 12 pF (PHY budget ±50 ppm). LCSC sheet (YXC YSX321SL series): C0 3 pF max, "
       "drive level 10-200 µW max (100 µW typ), ESR 50 Ω max at 16-31 MHz: inside the < 300 µW row of DS00001989A "
       "table 5-17 (C0 <= 5 pF, CL 8-12 pF)")
c.R("R254", "1k", "ETH_XTAL2", "ETH_XTAL2_Y", note="RS 500 Ω ± 1 % between XTAL2 and the crystal, for a crystal "
    "rated below 300 µW (DS00001989A 5.7, tables 5-16 / 5-17 p. 113-114): 1 kΩ // 1 kΩ (R276) = 500 Ω from basic 1 % "
    "lines (decision of Thomas, 12/12/2026)")
c.R("R276", "1k", "ETH_XTAL2", "ETH_XTAL2_Y", note="In parallel with R254")
c.C("C70", "15pF", "ETH_XTAL1", "GND", note="Load: 2 x (12 pF - 3 pF pin - ~2 pF stray) = 14 pF")
c.C("C71", "15pF", "ETH_XTAL2_Y", "GND", note="Load, second (crystal side of RS)")
c.C("C72", "1µF 50V", "ETH_VDDCR", "GND", note="VDDCR (internal regulator output), datasheet 1 µF // 470 pF")
c.C("C73", "470pF", "ETH_VDDCR", "GND", note="VDDCR, second")
c.C("C74", "100nF", "+3V3", "GND", note="VDDIO pin 9")
c.C("C75", "100nF", "+3V3", "GND", note="VDD1A pin 19")
c.C("C76", "100nF", "+3V3", "GND", note="VDD2A pin 1 (also feeds the 1.2 V regulator)")
c.C("C77", "10µF 25V", "+3V3", "GND", fp=C0805, note="PHY bulk")
c.R("R34", "12k", "ETH_RBIAS", "ETH_RBIAS_L", note="RBIAS 12.1 kΩ 1 % (datasheet), as 12 kΩ + 100 Ω (R275) from basic "
    "1 % lines, close to the pin")
c.R("R275", "100", "ETH_RBIAS_L", "GND", note="In series with R34")
c.part("FB2", "Device:FerriteBead_Small", "600Ω@100MHz", "Inductor_SMD:L_0603_1608Metric", "C1002",
       {1: "+3V3", 2: "ETH_CT"}, "GZ1608D601TF, as FB1: 3.3 V to the magnetics centre tap and terminations")
c.C("C78", "100nF", "ETH_CT", "GND", note="Centre tap bypass")
c.R("R35", "49.9", "ETH_TXP", "ETH_CT", note="Line termination 49.9 Ω 1 % to the centre-tap supply")
c.R("R36", "49.9", "ETH_CT", "ETH_TXN", note="Line termination")
c.R("R37", "49.9", "ETH_RXP", "ETH_CT", note="Line termination")
c.R("R38", "49.9", "ETH_CT", "ETH_RXN", note="Line termination")
c.R("R39", "120", "ETH_LED1", "ETH_LEDL_A", note="Green LED (left), cathode to GND: LED1 active high (O12, 12 mA): ~9 mA, 11.7 mA worst case; "
    "also pulls REGOFF low (regulator on)")
c.R("R40", "120", "ETH_LED2", "ETH_LEDR_A", note="Yellow LED (right): LED2 active high once nINTSEL is low")
c.R("R41", "10k", "ETH_LED2", "GND", note="nINTSEL low: REF_CLK Out mode (figure 3-15)")
c.R("R42", "10k", "ETH_PHY_RST", "GND", note="PHY held in reset until the firmware drives PG6 high. Internal "
    "pull-up 50 µA: 0.5 V, below the 1.41 V typical threshold at 3.3 V (DS00001989A table 5-7). Straps are latched "
    "at the release")
c.R("R43", "1k", "+3V3", "RMII_MDIO", note="MDIO pull-up (IEEE 802.3 clause 22: 1.5 kΩ ± 5 %; 1 kΩ "
    "palette value, 3.3 mA)")

# --------------------------------------------------------------------------------------------
c.block("Target: STDC14 and ESP-Prog connectors, SN74LVC translators, open-drain nRST and IO0, ESD")
# Pinout: hardware/connectors.csv. A side on +3V3 (FPGA bank 1), B side on TGT_VCC, the logic rail the
# target returns. TI SCES515/SCES516: with either VCC at 0 V both ports are high-Z (Ioff), so an unpowered
# target sees nothing. DIR is referenced to VCCA, high = A to B. Inputs on either side take 5.5 V whatever the
# supplies: target lines reach the FPGA (3.3 V inputs, not 5 V tolerant) only through a translator.
# FPGA unconfigured: every ECP5 IO is tristated with a weak pull-down, 30-150 µA (TN-02039 p. 23, DS-02012 table
# 3.7); the 1 kΩ pull-downs below hold the safe state against any leakage (translators B to A, MOSFETs off).
LVC1T45 = ("Logic_LevelTranslator:SN74LVC1T45DBV", "SN74LVC1T45DBVR", "Package_TO_SOT_SMD:SOT-23-6", "C7843")
LVC2T45 = ("Logic_LevelTranslator:SN74LVC2T45DCUR", "SN74LVC2T45DCUR", "Package_SO:VSSOP-8_2.3x2mm_P0.5mm", "C15741")
c.part("J7", "Connector_Generic:Conn_02x07_Odd_Even", "STDC14", "Archet:FTSH-107-01-L-DV-K", "C5307809",
       {1: "TGT_VSUP", 2: "TGT_DIR_OUT", 3: "TGT_VCC", 4: "TGT_SWDIO", 5: "GND", 6: "TGT_SWCLK", 7: "GND",
        8: "TGT_SWO", 9: "TGT_RTCK", 10: "TGT_TDI", 11: "TGT_DETECT", 12: "TGT_NRST", 13: "TGT_UART_TX",
        14: "TGT_UART_RX"},
       "Samtec FTSH-107-01-L-DV-K, 2 x 7 1.27 mm keyed shroud, as on the STLINK-V3. Pin 9 RTCK read by the FPGA "
       "(U54), pin 11 GNDDetect: grounded by a seated target")
c.part("J8", "Connector_Generic:Conn_02x03_Odd_Even", "ESP-Prog PROG", "Connector_PinHeader_2.54mm:"
       "PinHeader_2x03_P2.54mm_Vertical", "C492420",
       {1: "TGT_NRST", 2: "TGT_VCC", 3: "TGT_UART_RX", 4: "GND", 5: "TGT_UART_TX", 6: "TGT_IO0"},
       "PZ254V-12-6P. ESP-Prog PROG pinout: EN, VDD, ESP_TXD, GND, ESP_RXD, IO0")
c.part("U18", *LVC1T45, {1: "+3V3", 2: "GND", 3: "TGT_SWDIO_3V3", 4: "TGT_SWDIO_B", 5: "TGT_SWDIO_DIR",
                          6: "TGT_VCC"}, "SWDIO / TMS; direction from the FPGA")
c.part("U19", *LVC2T45, {1: "+3V3", 2: "TGT_SWCLK_3V3", 3: "TGT_TDI_3V3", 4: "GND", 5: "TGT_OUT_DIR",
                          6: "TGT_TDI_B", 7: "TGT_SWCLK_B", 8: "TGT_VCC"},
       "SWCLK / TCK and TDI: A to B while TGT_OUT_DIR is high; low releases the target port")
c.part("U20", *LVC2T45, {1: "+3V3", 2: "TGT_SWO_3V3", 3: "TGT_UART_RX_3V3", 4: "GND", 5: "GND",
                          6: "TGT_UART_RX", 7: "TGT_SWO", 8: "TGT_VCC"},
       "SWO / TDO and UART RX: B to A. TGT_SWO_3V3 goes to two FPGA pins (SWO and TDO)")
c.part("U21", *LVC1T45, {1: "+3V3", 2: "GND", 3: "TGT_UART_TX_3V3", 4: "TGT_UART_TX_B", 5: "TGT_UART_DIR",
                          6: "TGT_VCC"}, "UART TX: A to B while TGT_UART_DIR is high; low releases the line")
c.part("U54", *LVC2T45, {1: "+3V3", 2: "TGT_RTCK_3V3", 3: "TGT_NRST_IN", 4: "GND", 5: "GND",
                          6: "TGT_NRST", 7: "TGT_RTCK", 8: "TGT_VCC"},
       "RTCK and nRST read back by the FPGA: B to A. 5.5 V inputs whatever VCCB; a divider would miss VIH with "
       "a 1.65 V target")
for ca, cb, u in (("C79", "C80", "U18"), ("C81", "C82", "U19"), ("C83", "C84", "U20"),
                    ("C85", "C86", "U21"), ("C158", "C159", "U54")):
    c.C(ca, "100nF", "+3V3", "GND", note=f"{u} VCCA")
    c.C(cb, "100nF", "TGT_VCC", "GND", note=f"{u} VCCB")
c.R("R44", "1k", "TGT_SWDIO_DIR", "GND", note="SWDIO in input (B to A) while the FPGA is unconfigured "
    "(IOs tristated, weak pull-down)")
c.R("R188", "1k", "TGT_OUT_DIR", "GND", note="SWCLK / TDI not driven while the FPGA is unconfigured (B to A). "
    "DIR low makes U19 drive its A side: the gateware puts the FPGA pins in high-Z before dropping DIR")
c.R("R189", "1k", "TGT_UART_DIR", "GND", note="UART TX not driven while the FPGA is unconfigured; same rule "
    "as R188 for the A side")
c.R("R190", "100k", "TGT_RTCK", "GND", note="Defined level: RTCK is often not wired on the target")
c.R("R45", "33", "TGT_SWDIO_B", "TGT_SWDIO", note="Series termination of the ribbon, as R46-R48")
c.R("R46", "33", "TGT_SWCLK_B", "TGT_SWCLK")
c.R("R47", "33", "TGT_TDI_B", "TGT_TDI")
c.R("R48", "33", "TGT_UART_TX_B", "TGT_UART_TX")
c.R("R49", "100k", "TGT_VCC", "TGT_SWDIO", note="SWDIO idle high during turnaround (ADIv5)")
c.R("R50", "100k", "TGT_VCC", "TGT_SWO", note="Defined level with no target driver")
c.R("R51", "100k", "TGT_UART_RX", "TGT_VCC", note="UART idle high with no target connected")
# Port released (DIR low: U19 / U21 B to A) or nothing plugged: the B inputs must not float (SN74LVC1T45 SCES515 and
# SN74LVC2T45 SCES516, recommended operating conditions note 3 and Application: inputs held at VCC or GND).
c.R("R255", "100k", "TGT_SWCLK", "GND", note="SWCLK low at rest (SWD idle) while the port is released")
c.R("R256", "100k", "TGT_TDI", "TGT_VCC", note="TDI defined while the port is released")
c.R("R257", "100k", "TGT_VCC", "TGT_UART_TX", note="UART TX idle high while the port is released")
c.R("R258", "100k", "TGT_VCC", "TGT_NRST", note="nRST read back (U54 B input) defined when the target does not "
    "pull it up")
# STDC14 pin 2 copies the SWDIO direction, as on the STLINK-V3SET (3.3 V, high = probe drives)
c.part("U22", "74xGxx:SN74LVC1G125DBV", "SN74LVC1G125DBVR", "Package_TO_SOT_SMD:SOT-23-5", "C23654",
       {1: "GND", 2: "TGT_SWDIO_DIR", 3: "GND", 4: "TGT_DIR_BUF", 5: "+3V3"}, "Always enabled")
c.C("C87", "100nF", "+3V3", "GND", note="U22")
c.R("R52", "1k", "TGT_DIR_BUF", "TGT_DIR_OUT", note="Limits back-feed into an unpowered target to 3 mA")
# nRST (ESP32 EN) and IO0: open drain, as on the ESP-Prog, so the target keeps them free outside programming
for q, r, net in (("Q5", "R53", "TGT_NRST"), ("Q6", "R54", "TGT_IO0")):
    c.part(q, *LOGIC_NMOS, {1: net + "_3V3", 2: "GND", 3: net},
           "Gate high = line pulled low. AO3400A: VDS 30 V against a 5.5 V target rail, fully on from the 3.3 V FPGA "
           "pin (< 48 mΩ at 2.5 V); gate charge 6 nC at 4.5 V (less at 3.3 V): ~0.5 µs edges from an 8 mA FPGA pin, "
           "and Coss 75 pF on nRST / IO0, harmless on these slow lines")
    c.R(r, "1k", net + "_3V3", "GND", note="Line released while the FPGA is unconfigured (IOs tristated): gate "
        "held low")
# Target seated: STDC14 pin 11 (GNDDetect) is grounded by the target cable
c.R("R191", "10k", "+3V3", "TGT_DETECT", note="High with no target")
c.R("R192", "1k", "TGT_DETECT", "TGT_DETECT_N", note="Series resistor to the FPGA pin; low = target seated. The pin "
    "is bidirectional (decision of Thomas, 12/12/2026): driven low on firmware request, 3.3 x 1k / 11k = 0.3 V on "
    "STDC14 pin 11 against R191")
# Target VCC sense: PF11 (ADC1_INP2); 200 kΩ also discharges TGT_VCC when no target is connected
c.R("R55", "100k", "TGT_VCC", "VTREF_SENSE", note="5.5 V -> 2.75 V")
c.R("R56", "100k", "VTREF_SENSE", "GND")
c.C("C88", "100nF", "VTREF_SENSE", "GND", note="ADC sampling reservoir")
c.part("U23", *ESD, {1: "TGT_SWDIO", 2: "TGT_SWCLK", 4: "TGT_SWO", 5: "TGT_TDI", 3: "GND", 8: "GND"},
       "ESD at the connectors, flow-through")
c.part("U24", *ESD, {1: "TGT_NRST", 2: "TGT_IO0", 4: "TGT_UART_TX", 5: "TGT_UART_RX", 3: "GND", 8: "GND"})
c.part("U55", *ESD, {1: "TGT_RTCK", 2: "TGT_DETECT", 4: "TGT_VCC", 5: "TGT_DIR_OUT", 3: "GND", 8: "GND"},
       "TGT_VCC and TGT_DIR_OUT on channels 3 and 4: VRWM 5.5 V covers a 5.5 V target rail")
# Translators high-Z on both sides with the target unpowered: defined levels on the FPGA inputs. External,
# since the LPF pulls only exist once the FPGA is configured.
c.R("R193", "100k", "TGT_RTCK_3V3", "GND", note="RTCK low with no target supply")
c.R("R194", "100k", "TGT_NRST_IN", "GND", note="An unpowered target reads as held in reset")
c.R("R195", "100k", "+3V3", "TGT_SWO_3V3", note="Serial line idle high")
c.R("R196", "100k", "TGT_UART_RX_3V3", "+3V3", note="Serial line idle high")

# --------------------------------------------------------------------------------------------
c.block("Target supply: TPS63020 buck-boost 1.4-5.2 V set by DAC, INA226 monitor")
# TI SLVS916I. FB holds 0.5 V, so Vout = 0.5 + R57 (0.5/R58 + (0.5 - VSET)/R59): 5.29 V at DAC 0 V (5.44 V
# worst case, under the 5.5 V rating), 1.17 V at 3.3 V. hardware/sim/tgt_vsup.py. Preferred 0402 values;
# 120 kΩ loads the DAC, ~15 kΩ with its buffer off, so the firmware runs it buffered (0.2-3.1 V: 1.42-5.04 V)
# and drops the buffer at 0 V for the top (5.22 V); the INA226 bus voltage trims the setpoint.
c.part("U25", "Archet:TPS63020", "TPS63020DSJR", "Archet:Texas_DSJ0014A_VSON-14_3x4mm_P0.5mm", "C15483",
       {10: "+5V", 11: "+5V", 1: "+5V", 12: "TGT_VSUP_EN", 13: "GND", 8: "TGSUP_L1", 9: "TGSUP_L1",
        6: "TGSUP_L2", 7: "TGSUP_L2", 4: "TGT_VSUP_REG", 5: "TGT_VSUP_REG", 3: "TGSUP_FB", 2: "GND",
        15: "GND"},
       "Fed from +5V: true 5 V even with +5V in dropout on a USB port. PS/SYNC low: power save, the "
       "converter never sinks current from a target that holds the rail higher. Load disconnected in "
       "shutdown (§7.3.3). PG unused (no MCU pin left): the INA226 reads the output")
c.C("C89", "10µF 25V", "+5V", "GND", fp=C0805, note="Input, datasheet 2 x 10 µF")
c.C("C90", "10µF 25V", "+5V", "GND", fp=C0805)
c.C("C91", "100nF", "+5V", "GND", note="VINA bypass, datasheet 0.1 µF (0.22 µF max)")
c.part("L4", "Device:L", "2.2µH", "Inductor_SMD:L_Changjiang_FXL0420", "C167206",
       {1: "TGSUP_L1", 2: "TGSUP_L2"},
       "FXL0420-2R2-M, the line of L2 / L3 / L6 / L7 (decision of Thomas, 12/12/2026; was FXL0420-1R5-M): Isat 5 A, "
       "Irms 4.5 A, 58 mΩ. Datasheet table 1: 2.2 µH with 4 x 22 µF or >= 100 µF, 'possible' below 1.5 A (8.2.2.2: "
       "1 or 1.5 µH recommended for 1.5-2 A); the firmware limit is 1 A. Peak 1.8 A at 1 A out (5.3 V from 4.4 V, "
       "sim/tgt_vsup.py); switch limit 4.5 A max, under Isat")
for ref in ("C92", "C93", "C94", "C174"):
    c.C(ref, "22µF 25V", "TGT_VSUP_REG", "GND", fp=C1206,
        note="Output, 4 x 22 µF with the 2.2 µH inductor (datasheet table 1)" if ref == "C92" else "")
c.R("R57", "150k", "TGT_VSUP_REG", "TGSUP_FB", note="FB top (datasheet example 1 MΩ)")
c.R("R58", "18k", "TGSUP_FB", "GND", note="FB bottom: 4.67 V with the DAC pin in high-Z (reset)")
c.R("R178", "1k", "TGT_VSET", "TGT_VSET_F", note="Isolates the DAC buffer from C95 (50 pF maximum load "
    "buffered); 0.8 % gain error, trimmed through the INA226")
c.R("R59", "120k", "TGT_VSET_F", "TGSUP_FB", note="DAC injection: -1.25 V per DAC volt, 1 mV per 12-bit step")
c.C("C95", "100nF", "TGT_VSET_F", "GND", note="DAC noise filter; output ramps in ~3 ms with the buffer off")
c.R("R60", "100k", "TGT_VSUP_EN", "GND", note="Converter off until the firmware has set the DAC (EN VIH 1.2 V)")
# Monitor: shunt after the output capacitors, bus voltage read on the connector side.
c.R("R61", "50m", "TGT_VSUP_REG", "TGT_VSUP", note="Shunt: 81.9 mV full scale = 1.64 A; 50 mV at the 1 A limit")
c.part("U26", "Sensor_Energy:INA226", "INA226AIDGSR", "Package_SO:TSSOP-10_3x3mm_P0.5mm", "C49851",
       {10: "TGT_VSUP_REG", 9: "TGT_VSUP", 8: "TGT_VSUP", 6: "+3V3", 7: "GND", 4: "SYS_SDA", 5: "SYS_SCL",
        3: "INA_ALERT", 1: "+3V3", 2: "+3V3"},
       "I2C4 address 0x45 (A1 = A0 = VS). Alert: overcurrent or bus over/undervoltage, set by the firmware")
c.C("C96", "100nF", "+3V3", "GND", note="U26")
c.R("R62", "10k", "+3V3", "INA_ALERT", note="Single pull-up of the wired-OR INA226 alert line (PC14)")
# I2C4 (STUSB4500, INA226s): one pair of pull-ups for the bus. 2 kΩ: ~100 ns rise with ~60 pF, inside the
# 300 ns of 400 kHz Fm; 1.65 mA sink, under the 3 mA of the spec.
c.R("R63", "2k", "+3V3", "SYS_SDA", note="I2C4 SDA pull-up")
c.R("R64", "2k", "+3V3", "SYS_SCL", note="I2C4 SCL pull-up")
c.C("C97", "100nF", "TGT_VSUP", "GND", note="At STDC14 pin 1")

# --------------------------------------------------------------------------------------------
c.block("NAND flash: W25N01KV on OCTOSPI1, standalone images, traces, bitstream")
# Standalone images and SWD / SWO trace recording: 128 MB QSPI NAND on OCTOSPI1 (internal ECC, read through the
# page buffer, no memory mapping); about one minute of trace at 2 MB/s. NCS pulled up (flash deselected while the
# MCU is in reset or in the ROM, PB6 being I2C1_SCL there); IO2 / IO3 pulled up too, so /WP and /HOLD stay inactive
# outside quad mode. W25N01KV (decision of Thomas, 12/12/2026; was the 2 Gbit W25N02KV): same WSON-8 8 x 6 pinout
# and pad (datasheet rev. H, 3.1 / 3.2 and 11.2: exposed pad 3.40 x 4.30, not connected inside, tied to GND); its
# instructions are those of the W25N02KV minus the 4-byte-address reads, deep power-down and the sequential read
# mode (BUF fixed at 1: buffer read only), none of which the firmware uses. Symbol: W25Q128JVE, same pinout.
c.part("U27", "Memory_Flash:W25Q128JVE", "W25N01KVZEIR", "Archet:WSON-8-1EP_8x6mm_P1.27mm_EP3.4x4.3mm",
       "C22472329",
       {1: "FLASH_NCS", 2: "FLASH_IO1", 3: "FLASH_IO2", 4: "GND", 5: "FLASH_IO0", 6: "FLASH_CLK", 7: "FLASH_IO3",
        8: "+3V3", 9: "GND"}, "Winbond W25N01KV, 1 Gbit (128 MB) SPI NAND, WSON-8 8 x 6, 104 MHz")
c.C("C98", "100nF", "+3V3", "GND", note="U27")
c.R("R65", "10k", "+3V3", "FLASH_NCS", note="Flash deselected until OCTOSPI1 runs")
c.R("R66", "10k", "+3V3", "FLASH_IO2", note="/WP inactive outside quad mode")
c.R("R67", "10k", "+3V3", "FLASH_IO3", note="/HOLD inactive outside quad mode")

# --------------------------------------------------------------------------------------------
c.block("User interface, field bus: LEDs, buttons, buzzer, CAN FD / RS-485")
# Buttons with a pull resistor and a 100 nF RC: clean edges, defined level with the MCU in reset.
# GO is active high (to +3V3, pull-down) since it also raises BOOT0 through R24; STOP is active low.
BUTTON = ("Switch:SW_Push", "Archet:SW_Push_1P1T_XKB_TS-1187A", "C318884")
for sw, r, cf, net, rail, pull, what in (
        ("SW2", "R68", "C99", "GO_BTN", "+3V3", "10k", "GO (active high, FPGA pin 41, D4: no pull during "
         "configuration): programs the target with the stored image; held at reset, ROM bootloader (R24)"),
        ("SW3", "R69", "C100", "STOP_BTN", "GND", "10k", "Emergency stop (active low, MCU PG7): target supply and "
         "outputs off")):
    high = rail == "+3V3"
    c.part(sw, BUTTON[0], net.split("_")[0], BUTTON[1], BUTTON[2], {1: rail, 2: net} if high else {1: net, 2: rail},
           f"TS-1187A-B-A-B, 5.1 x 5.1 mm. {what}")
    c.R(r, pull, *((net, "GND") if high else ("+3V3", net)))
    c.C(cf, "100nF", net, "GND", note="Debounce, 1 ms")
# LEDs: all active low through 1 kΩ (~1.3 mA, indicator brightness). D12 on the MCU; D10, D11, D13, D14 on bank 8
# of the FPGA, dark until DONE: STATUS (50, CS1N) and PASS (52, WRITEN) are pulled up during configuration
# (TN-02039 table 4.5), LINK (44, D6) and SPARE (45, D3) have no pull (TN-02039 p. 23).
LED_Y = ("Device:LED", "KT-0805Y", "LED_SMD:LED_0805_2012Metric", "C2296")
LED_G = ("Device:LED", "KT-0805G", "LED_SMD:LED_0805_2012Metric", "C2297")
LED_R = ("Device:LED", "NCD0805R1", "LED_SMD:LED_0805_2012Metric", "C84256")
for d, r, led, net, what in (("D10", "R70", LED_Y, "LED_STATUS", "STATUS (FPGA pin 50), yellow"),
                             ("D11", "R71", LED_G, "LED_PASS", "PASS (FPGA pin 52), green"),
                             ("D12", "R72", LED_R, "LED_FAIL", "FAIL (PA10, TIM1_CH3), red; ROM pull-up keeps it off")):
    c.part(d, *led, {1: net, 2: net + "_A"}, what)
    c.R(r, "1k", "+3V3", net + "_A")
for d, r, led, net, what in (("D13", "R186", LED_G, "LED_LINK", "LINK (FPGA pin 44), green"),
                             ("D14", "R187", LED_Y, "LED_SPARE", "Spare (FPGA pin 45), yellow")):
    c.part(d, *led, {1: net, 2: net + "_A"}, what)
    c.R(r, "1k", "+3V3", net + "_A")
# Buzzer: MLT-8530 coil 16 Ω, 95 mA max at 5 Vo-p 2.7 kHz (datasheet), so ~53 Ω at resonance. 22 Ω in series
# brings it to ~3.6 Vo-p, its rating. Held on (gate stuck high), 5 V / 40 Ω = 125 mA: 0.34 W in the 1206, above
# its 0.25 W; the gateware never leaves the pin high (PWM; unconfigured FPGA: gate pull-down).
c.part("BZ1", "Device:Buzzer", "MLT-8530", "Archet:Buzzer_HNDZ_MLT-8530", "C94599", {1: "BUZ_P", 2: "BUZ_N"},
       "Passive magnetic transducer, 2.7 kHz resonance, 8.5 x 8.5 mm")
c.R("R73", "22", "+5V", "BUZ_P", fp=R1206, note="Coil to ~3.6 Vo-p from +5V")
c.part("D15", *SCHOTTKY[:3], SCHOTTKY[3], {1: "BUZ_P", 2: "BUZ_N"}, "Flyback across the coil")
c.part("Q7", *LOGIC_NMOS, {1: "BUZZER", 2: "GND", 3: "BUZ_N"},
       "Low-side switch, PWM from the FPGA (pin 40). AO3400A: 5 V, 125 mA at most (coil held on), < 48 mΩ at 2.5 V")
c.R("R74", "10k", "BUZZER", "GND", note="Silent while the FPGA is unconfigured: pin 40 (D7) has no pull during "
    "configuration (TN-02039 p. 23), the gate stays at 0 V")
# Field bus: TCAN3413 (CAN FD) and THVD2450 (RS-485) share J9, the termination and the ESD; FIELD_SEL_485 picks one.
c.part("U28", "Interface_CAN_LIN:TJA1051T-3", "TCAN3413DR", "Package_SO:SOIC-8_3.9x4.9mm_P1.27mm", "C22433320",
       {1: "FIELD_TX", 2: "GND", 3: "+3V3", 4: "CAN_RXD", 5: "+3V3", 6: "FIELD_L", 7: "FIELD_H",
        8: "FIELD_SEL_485"}, "CAN FD 5 Mbit/s, 3.3 V supply (ISO 11898-2, mixes with 5 V nodes): independent "
       "of +5V, which sags below 4.5 V on a 5 V USB source. ±58 V bus fault. TJA1051T/3 pinout (symbol); pin 8 "
       "is STB: high (RS-485 mode) = standby, driver off")
c.R("R253", "4.7k", "+3V3", "FIELD_TX", note="TXD recessive (high) while PB9 is high-Z (reset, bootloader) and "
    "against the FPGA pull-down before DONE (30-150 µA, DS-02012 table 3.7): 2.6 V. TCAN3413 SLLSFS8A 5.8: TXD IIL "
    "-200 to -20 µA (internal pull-up), VIH 0.7 VIO = 2.31 V; a low TXD would be cut by tTXD_DTO only after 1.2-4 ms "
    "of dominant. LPF PULLMODE=NONE")
c.C("C101", "100nF", "+3V3", "GND", note="U28 VCC")
c.C("C102", "100nF", "+3V3", "GND", note="U28 VIO")
c.part("U29", "Interface_UART:MAX3485", "THVD2450DR", "Package_SO:SOIC-8_3.9x4.9mm_P1.27mm", "C2672621",
       {1: "RS485_RO", 2: "GND", 3: "RS485_DE", 4: "FIELD_TX", 5: "GND", 6: "FIELD_H", 7: "FIELD_L", 8: "+3V3"},
       "RS-485 half duplex, 3.3 V, MAX3485 pinout, 50 Mbit/s. ±70 V bus fault (24 V wired to H or L by mistake), "
       "±25 V common mode, fail-safe receiver. Receiver always on (/RE low); A = H, B = L")
c.C("C103", "100nF", "+3V3", "GND", note="U29")
c.R("R75", "10k", "RS485_DE", "GND", note="RS-485 driver off until the firmware drives PG15")
c.part("U30", "Archet:74LVC1G157", "74LVC1G157GW", "Package_TO_SOT_SMD:SOT-363_SC-70-6", "C135822",
       {3: "CAN_RXD", 1: "RS485_RO", 6: "FIELD_SEL_485", 4: "FIELD_RX", 5: "+3V3", 2: "GND"},
       "RX mux to PB8: S low = CAN (I0), S high = RS-485 (I1)")
c.C("C104", "100nF", "+3V3", "GND", note="U30")
c.R("R76", "10k", "FIELD_SEL_485", "GND", note="CAN by default: ROM bootloader and unprogrammed board")
c.R("R77", "120", "FIELD_H", "FIELD_TERM", fp=R0603, note="Bus termination, CAN and RS-485. 0603 (100 mW): "
    "75 mW with a 3 V RS-485 differential held")
c.part("SW4", "Switch:SW_SPDT", "TERM", "Archet:SW_SPDT_Shouhan_MSK12C02", "C431540",
       {1: "FIELD_L", 2: "FIELD_TERM"}, "MSK-12C02 slide switch: termination on in position 1-2")
c.part("D16", *ESD24,
       {1: "FIELD_H", 2: "FIELD_L", 3: "GND"}, "Bus ESD, H24VNT2B (preferred; was NUP2105L, extended, same SOT-23 "
       "pinout and 24 V working voltage): covers CAN and RS-485 common mode; 36 pF max per line")
c.part("J9", "Connector:Screw_Terminal_01x03", "FIELD H/L/GND", "Archet:KF2EDGR-3.5-3P", "C441172",
       {1: "FIELD_H", 2: "FIELD_L", 3: "GND"}, "KF2EDGR-3.5-3P pluggable header (plug KF2EDGK-3.5-3P, C440848), the "
       "3.5 mm family of J1, J6, J15. Same pole count as J6 (CONSOLE GND/RX/TX): silkscreen 'FIELD' against "
       "'CONSOLE', ground on pin 3 here, pin 1 there")

# --------------------------------------------------------------------------------------------
c.block("Shield connectors: J_SHIELD_IO, J_SHIELD_SVC, 33 Ω series, ESD, pull-ups")
# Pinout: hardware/connectors.csv. J_SHIELD_SVC: same IDC 2 x 17 as the Bornier bus; J_SHIELD_IO: IDC 2 x 20,
# which no Bornier ribbon fits (keying against a mix-up). 33 Ω on every logic line between the FPGA and the ESD
# (IOs, sync, OE, SWD, UART at the header; I²C, reset and presence on the FPGA side of their pull-ups). ESD on all
# 37 signals, flow-through at the headers. Every signal comes from the FPGA (banks 1, 6, 7).
IDC34 = ("Connector_Generic:Conn_02x17_Odd_Even", "Connector_IDC:IDC-Header_2x17_P2.54mm_Vertical", "C20920")
# LAIL-SI-2.54-2X20P-ZC drawing (LCSC C55118378): shroud 58.50 x 8.90 mm, 9.05 mm high, Ø1.02 holes on 2.54 mm,
# central key 4.50 mm wide: the KiCad IDC 2 x 20 footprint (58.46 x 8.9 mm body, 1.0 mm drill) fits.
IDC40 = ("Connector_Generic:Conn_02x20_Odd_Even", "Connector_IDC:IDC-Header_2x20_P2.54mm_Vertical", "C55118378")
# Nets: fpga-io-ecp5.csv names on the probe side, suffix _J on the header side of the 33 Ω.
# 26 IOs on a HE10 2 x 20 (decision of Thomas, 11/12/2026).
SHIELD_IOS = [f"SHIELD_IO{i}" for i in range(26)]
SVC_SERIES = ["SYNC_IN", "SYNC_OUT", "SHIELD_OE_N", "SHIELD_SWCLK", "SHIELD_SWDIO", "SHIELD_UART_TX",
              "SHIELD_UART_RX"]
# Ribbon conductor n = pin n: ground, IO, IO, ground... (pins 1, 4, ..., 37 and 40 grounded): every IO has a
# ground on one side.
IO_PIN_NUMS = [p for p in range(1, 40) if p % 3 != 1]
io_pins = {p: n + "_J" for p, n in zip(IO_PIN_NUMS, SHIELD_IOS)}
io_pins.update({p: "GND" for p in list(range(1, 38, 3)) + [40]})
assert len(IO_PIN_NUMS) == 26 and len(io_pins) == 40
c.part("J10", IDC40[0], "SHIELD IO", IDC40[1], IDC40[2], io_pins,
       "LAIL-SI-2.54-2X20P-ZC, shrouded IDC 2 x 20, keyed. Ground, IO, IO, ground... (pins 1, 4, ..., 37, 40)")
SVC = {2: "SYNC_IN_J", 4: "SYNC_OUT_J", 6: "SHIELD_OE_N_J", 8: "SHIELD_SCL_J", 10: "SHIELD_SDA_J",
       12: "SHIELD_SWCLK_J", 14: "SHIELD_SWDIO_J", 16: "SHIELD_UART_TX_J", 18: "SHIELD_UART_RX_J", 20: "SHIELD_RESET_N_J",
       22: "SHIELD_PRESENT_N_J", 23: "+3V3_OUT", 24: "+3V3_OUT", 27: "+5V_OUT", 28: "+5V_OUT", 29: "+5V_OUT",
       30: "+5V_OUT", 33: "VIN_EXT_SH", 34: "VIN_EXT_SH"}
SVC.update({p: "GND" for p in list(range(1, 22, 2)) + [25, 26, 31, 32]})
c.part("J11", IDC34[0], "SHIELD SVC", IDC34[1], IDC34[2], SVC,
       "Shrouded IDC 2 x 17, keyed. Services, then +3V3_OUT, +5V_OUT and VIN_EXT, rail groups split by grounds. "
       "VIN_EXT pins behind F2, then F1 and D1, both ways: a shield feeding the probe meets F2 and the TVS, and a "
       "shield drawing from J1 meets F2 and F1")
c.part("F2", "Device:Fuse", "2A 63V", "Fuse:Fuse_1206_3216Metric", "C182310", {1: "VIN_EXT_P", 2: "VIN_EXT_SH"},
       "J11 VIN_EXT pins (decision of Thomas, 12/12/2026: fuse or PTC ~2 A). 12H1200C, the family of F1 (12H "
       "datasheet): 2 A, 63 V DC, 50 A breaking at 63 V; 100 % carried 4 h min, 250 % opens in 5 s max, 300 % in "
       "0.1-3 s. Holds the ~1.3 A of the shield budget (65 %), opens on a ribbon short whichever side feeds it. "
       "No 1206 PTC rated for 24 V at JLCPCB (1206 PPTCs stop at 16 V), hence a one-shot fuse")
for r, n in enumerate(SHIELD_IOS[:16] + SVC_SERIES, 78):      # R78-R100
    c.R(f"R{r}", "33", n, n + "_J", note="Series termination at the header" if r == 78 else "")
for r, n in enumerate(SHIELD_IOS[16:], 197):                   # R197-R206
    c.R(f"R{r}", "33", n, n + "_J")
# I2C, reset and presence: 33 Ω between the FPGA and the ESD too, as on the other shield lines, on the FPGA side of
# the pull-ups; FPGA pin = CSV name, header side = _J.
SVC_DIRECT = ["SHIELD_SCL", "SHIELD_SDA", "SHIELD_RESET_N", "SHIELD_PRESENT_N"]
for r, n in enumerate(SVC_DIRECT, 263):                        # R263-R266
    c.R(f"R{r}", "33", n, n + "_J", note="Series 33 Ω on the I2C, reset and presence lines, FPGA side of the "
        "pull-ups" if r == 263 else "")
c.R("R101", "2k", "+3V3_OUT", "SHIELD_SCL_J", note="I2C pull-ups, as I2C4. On +3V3_OUT, as R103: "
    "nothing back-powers a shield whose rail is off")
c.R("R102", "2k", "+3V3_OUT", "SHIELD_SDA_J")
c.R("R103", "4.7k", "+3V3_OUT", "SHIELD_RESET_N_J", note="Shield out of reset unless the FPGA (pin 121, open drain) "
    "pulls it low. 4.7 kΩ against the 150 µA configuration pull-down: 2.6 V (10 kΩ gave 1.8 V)")
c.R("R104", "10k", "+3V3", "SHIELD_PRESENT_N_J", note="High with no shield; the shield ties it to ground")
# Idle levels while the FPGA is unconfigured (weak pull-down, 150 µA max): UART idle high, SWDIO idle high (ADIv5).
# 4.7 kΩ to +3V3_OUT on the probe side of the 33 Ω: 2.6 V, and nothing back-powers a shield whose rail is off.
# SHIELD_SWCLK stays low with no pull; SYNC_OUT stays low with no pull (no edge, accepted 11/12/2026).
c.R("R250", "4.7k", "+3V3_OUT", "SHIELD_UART_TX", note="UART idle high during configuration (no break on the shield)")
c.R("R251", "4.7k", "+3V3_OUT", "SHIELD_SWDIO", note="SWDIO idle high during configuration (ADIv5)")
ESD_LINES = ([n + "_J" for n in SHIELD_IOS[:16] + SVC_SERIES] + [n + "_J" for n in SVC_DIRECT] + [None]
             + [n + "_J" for n in SHIELD_IOS[16:]])
SHIELD_ESD = [f"U{31 + k}" for k in range(7)] + ["U56", "U57", "U58"]   # IO 16-25 on U56-U58
for k, u in enumerate(SHIELD_ESD):
    lines = [n for n in ESD_LINES[4 * k:4 * k + 4] if n]                # U37: channel 4 free; U58: channels 3, 4
    pins = {p: n for p, n in zip((1, 2, 4, 5), lines)}
    pins.update({3: "GND", 8: "GND"})
    c.part(u, *ESD, pins, "ESD at the shield headers, flow-through" if k == 0 else
           ("Channel 4 free" if len(lines) == 3 else "Channels 3 and 4 free" if len(lines) == 2 else ""))

# --------------------------------------------------------------------------------------------
c.block("Isolated handler port J_HANDLER")
# Handler: Lite-On LTV-817S-TA1-C (C109227, JLCPCB basic): rank C, CTR 200-400 % at IF = 5 mA, VCE = 5 V (no
# guaranteed minimum below 5 mA; typical curve fig. 5, from 1 mA up: 75 % at 1 mA, 118 % at 5 mA). VCEO 35 V, IC 50 mA,
# 5 kVrms. Symbol: PC817 pinout (1 A, 2 K, 3 E, 4 C), same SMD-4 7.62 mm package as U7.
OPTO = ("Isolator:PC817", "LTV-817S-TA1-C", "Package_DIP:SMDIP-4_W7.62mm", "C109227")
for i, (u, rin, d, rpu) in enumerate((("U64", "R229", "D22", "R231"), ("U65", "R230", "D23", "R232"))):
    n = f"HANDLER_IN{i}"
    c.part(u, *OPTO, {1: n + "_LED", 2: "HANDLER_IN_COM", 4: n, 3: "GND"},
           f"Input {i}: 3.3-24 V between IN{i} and IN_COM on the machine side, low on the FPGA pin when active")
    c.R(rin, "4.7k", n + "_EXT", n + "_LED", fp=R1206,
        note="0.51 mA at 3.3 V, 0.86 mA at 5 V, 4.9 mA at 24 V: 111 mW, under half the 250 mW rating (163 mW at "
             "28.8 V)")
    c.part(d, *SCHOTTKY[:3], SCHOTTKY[3], {1: n + "_LED", 2: "HANDLER_IN_COM"},
           "Antiparallel on the LED: a reversed input meets the diode, not the 6 V LED reverse rating")
    c.R(rpu, "47k", "+3V3", n, note="70 µA to sink when the input is active")
    c.R(("R268", "R269")[i], "3.3k", n + "_LED", "HANDLER_IN_COM", note=(
        "LED shunt: raises the activation threshold while a 3.3 V output still activates the input (decision of "
        "Thomas, 12/12/2026). LTV-817S datasheet: VF ~1.0 V at 1 mA (fig. 4, 25 °C), ~0.9 V extrapolated at 0.1 mA; "
        "CTR 75 % at 1 mA on the typical curve (fig. 5), ~60 % taken below (rank C guarantees >= 200 % at 5 mA where "
        "the curve shows 118 %: the curve is the pessimistic side). Active = IC > 70 µA (47 kΩ), so IF ~0.12 mA: "
        "threshold VF + (IF + VF / 3.3k) x 4.7k = 0.9 + 0.39 x 4.7 = 2.75 V typical; below ~2.1 V the LED gets "
        "< 10 µA (inactive). 3.3 V input: 0.51 mA in R229, 0.28 mA in the shunt, 0.23 mA in the LED, IC ~0.14 mA "
        "(1.9 x the 70 µA). 5 V: 0.57 mA in the LED, IC ~0.37 mA (5.3 x). 24 V: 4.9 mA in R229, 4.6 mA in the LED. "
        "0.3 mW in the shunt") if i == 0 else "")
for i, (u, r) in enumerate(zip(("U66", "U67", "U68", "U69"), ("R233", "R234", "R235", "R236"))):
    n = f"HANDLER_OUT{i}"
    c.part(u, *OPTO, {1: n + "_LED", 2: "GND", 4: n + "_EXT", 3: "HANDLER_OUT_COM"},
           f"Output {i}: open collector to OUT_COM, open while the FPGA is unconfigured (pin tristated: weak "
           "pull-down, or no pull on bank 8)")
    c.R(r, "220", n, n + "_LED", note="IF ~9.5 mA from a 3.3 V FPGA output (VF 1.2 V)" if i == 0 else "")
c.part("J15", "Connector:Screw_Terminal_01x08", "HANDLER", "Archet:KF2EDGR-3.5-8P", "C441177",
       {1: "HANDLER_IN0_EXT", 2: "HANDLER_IN1_EXT", 3: "HANDLER_IN_COM", 4: "HANDLER_OUT0_EXT",
        5: "HANDLER_OUT1_EXT", 6: "HANDLER_OUT2_EXT", 7: "HANDLER_OUT3_EXT", 8: "HANDLER_OUT_COM"},
       "KF2EDGR-3.5-8P pluggable header, 3.5 mm, right angle (plug KF2EDGK-3.5-8P, C440853): inputs on pins 1-3, "
       "outputs on pins 4-8. Isolated: no link to the probe ground (HANDLER net class, 0.6 mm)")

# --------------------------------------------------------------------------------------------
c.block("Shield supply: TPS259531 eFuses (5V_OUT 2 A, 3V3_OUT 1 A), INA226 monitors")
# TPS2595 datasheet SLVSE57C. ILM (eq. 4): R = 2000 / (I - 0.04): 1 k -> 2.04 A, 2 k -> 1.04 A, ±7.5 %.
# dVdt (eq. 3): C = 42000 pF / SR: 100 nF -> 0.42 V/ms, 5 V in 12 ms; 470 µF on the shield draws ~200 mA
# while rising, so the probe's own +5V does not sag. TPS259531 (5.7 V clamp) on both rails: one part.
# Overcurrent only limits (no FLT): the INA226 reads it and the firmware drops EN. FLT = thermal shutdown.
EFUSE = ("Archet:TPS2595x1", "TPS259531DSGR", "Archet:Texas_DSG0008A_WSON-8-1EP_2x2mm_P0.5mm_EP0.9x1.6mm",
         "C2155674")
INA = ("Sensor_Energy:INA226", "INA226AIDGSR", "Package_SO:TSSOP-10_3x3mm_P0.5mm", "C49851")
for (u, ina, src, raw, out, tag, rilm, ilim, shunt, fs, rs, cdv, ren, rflt, cin, cout, cina, a1, a0, addr) in (
        ("U38", "U39", "+5V", "SH5V_RAW", "+5V_OUT", "5V", "R106", "1k", "15m", "5.46 A", "R105",
         "C105", "R107", "R108", "C106", "C107", "C108", "GND", "GND", "0x40"),
        ("U40", "U41", "+3V3_AUX", "SH3V3_RAW", "+3V3_OUT", "3V3", "R110", "2k", "50m", "1.64 A", "R109",
         "C109", "R111", "R112", "C110", "C111", "C112", "+3V3", "GND", "0x44")):
    c.part(u, *EFUSE, {3: src, 4: src, 2: f"EFUSE_{tag}_EN", 1: f"EFUSE_{tag}_DVDT", 5: raw,
                       6: f"EFUSE_{tag}_FLT", 7: f"EFUSE_{tag}_ILM", 8: "GND", 9: "GND"},
           f"{out} eFuse, {'2.04' if tag == '5V' else '1.04'} A ceiling. EN driven by the MCU (VIH 1.2 V)")
    c.C(cin, "1µF 50V", src, "GND", note="Input")
    c.R(rilm, ilim, f"EFUSE_{tag}_ILM", "GND", note="Current limit (eq. 4)")
    c.C(cdv, "100nF", f"EFUSE_{tag}_DVDT", "GND", note="Slew rate 0.42 V/ms (eq. 3)")
    c.R(ren, "100k", f"EFUSE_{tag}_EN", "GND", note="Off while the MCU pin is high-Z (reset, bootloader)")
    c.R(rflt, "10k", "+3V3", f"EFUSE_{tag}_FLT", note="Open-drain fault, active low")
    c.R(rs, shunt, raw, out, fp=R1206, note=f"Shunt: 81.9 mV full scale = {fs}")
    c.C(cout, "10µF 25V", out, "GND", fp=C0805, note="Output, connector side")
    c.part(ina, *INA, {10: raw, 9: out, 8: out, 6: "+3V3", 7: "GND", 4: "SYS_SDA", 5: "SYS_SCL",
                       3: "INA_ALERT", 1: a1, 2: a0},
           f"{out} monitor, I2C4 address {addr}. Alert on the wired-OR INA_ALERT line")
    c.C(cina, "100nF", "+3V3", "GND", note=ina)

# --------------------------------------------------------------------------------------------
c.block("Local bus: IDC 2 x 17 ribbon to the Bornier extension modules, +3V3_BUS and VIN_BUS switches")
# Taken from Bornier hardware/base/gen/circuit.py (same pinout, terminations, pulls and ESD). MCU-side nets carry
# the mcu-pins.csv names (BUS_*), ribbon-side nets the prefix RB_ behind the 49.9 Ω source terminations.
BUS_PINOUT = {k + 1: f"RB_CS{k}" for k in range(12)} | {
    13: "GND", 14: "+3V3_BUS", 15: "GND", 16: "BUS_SDA", 17: "GND", 18: "BUS_SCL", 19: "GND", 20: "RB_SCK",
    21: "GND", 22: "RB_MOSI", 23: "GND", 24: "BUS_MISO", 25: "GND", 26: "RB_LATCH", 27: "GND", 28: "RB_OE",
    29: "GND", 30: "BUS_IRQ", 31: "+3V3_BUS", 32: "GND", 33: "+VIN_BUS1", 34: "+VIN_BUS2"}
c.part("J12", IDC34[0], "LOCAL BUS", IDC34[1], IDC34[2], BUS_PINOUT,
       "Shrouded, keyed IDC 2 x 17, pinout identical to Bornier. VIN_BUS last, its only neighbour a ground")
# VIN_BUS switches. TPS27S100 datasheet SLVSE42B: R(ILIM) = 1.233 x 2000 / I (eq. 4), limit >= 0.5 A
# recommended: 4.7 k -> 525 mA (±28 %). IMON = I(OUT) / 500 (K(IMON)), linear to 4 V, pulled to 4.3-4.9 V on a
# fault. The two IMON join on one 2 k load: 0.96 A total -> 3.84 V; tap at half -> 1.92 V on PF7, a fault
# 2.15-2.45 V. DIAG_EN high: diagnostics and protections always on. EN: internal 500 k pull-down (off in reset).
SWITCH = ("Archet:TPS27S100B", "TPS27S100BRRKR",
          "Archet:Texas_RRK0016A_WQFN-16-1EP_3.5x4mm_P0.5mm_EP2.05x2.55mm", "C1849486")
for u, out, en, rl, cin, cout in (("U45", "+VIN_BUS1", "VIN_BUS1_EN", "R129", "C129", "C130"),
                                  ("U46", "+VIN_BUS2", "VIN_BUS2_EN", "R130", "C131", "C132")):
    pins = {p: "VIN_BUS" for p in (9, 10, 11, 12)} | {p: out for p in (5, 6, 7, 8)}
    pins.update({3: en, 14: "+3V3", 16: "VIN_BUS_IMON_RAW", 15: f"{u}_ILIM", 2: "GND", 17: "GND"})
    c.part(u, *SWITCH, pins, f"{out}: ribbon pin {33 if out.endswith('1') else 34}, 525 mA limit, MCU enable")
    c.R(rl, "4.7k", f"{u}_ILIM", "GND", note="Current limit 525 mA (eq. 4)")
    c.C(cin, "100nF", "VIN_BUS", "GND", note="Input, at the switch (datasheet table 3)")
    c.C(cout, "22nF", out, "GND", note="Output, ESD immunity (datasheet table 3)")
c.R("R131", "1k", "VIN_BUS_IMON_RAW", "VIN_BUS_IMON", note="IMON load, top half: 2 k in all keeps 0.96 A under 4 V")
c.R("R132", "1k", "VIN_BUS_IMON", "GND")
c.C("C133", "22nF", "VIN_BUS_IMON", "GND", note="ADC filter and sample reservoir: 500 Ω x 22 nF = 11 µs")
# +3V3_BUS. TPS2553 datasheet: I(OS) = 23950 / R(kΩ)^0.977: 47 k -> 556 mA (505-616 mA).
c.part("U44", "Archet:TPS2553", "TPS2553DBVR", "Package_TO_SOT_SMD:SOT-23-6", "C55266",
       {1: "+3V3", 3: "BUS_3V3_EN", 5: "U44_ILIM", 6: "+3V3_BUS", 4: "BUS_3V3_FLT", 2: "GND"},
       "+3V3_BUS: 3.3 V of the ribbon, 505-616 mA limit, MCU enable; a short leaves the probe +3V3 up")
c.R("R127", "47k", "U44_ILIM", "GND", note="I(OS) = 556 mA")
c.R("R128", "100k", "BUS_3V3_EN", "GND", note="Off while the MCU pin is high-Z (reset, bootloader)")
c.R("R133", "10k", "+3V3", "BUS_3V3_FLT", note="Open-drain fault, active low (PE5)")
c.R("R134", "1k", "+3V3", "U44_LED")
c.part("D19", *LED_R, {2: "U44_LED", 1: "BUS_3V3_FLT"}, "FAULT: on while +3V3_BUS is in current limit")
c.C("C127", "100nF", "+3V3", "GND", note="U44 input")
c.C("C128", "10µF 25V", "+3V3_BUS", "GND", fp=C0805, note="U44 output (datasheet: 120 µF max)")
# CS0-CS5 from the MCU; CS6-CS11 of the ribbon are not wired to the MCU (decision of Thomas, 11/12/2026: six CS, a
# decoder may come later): their pull-up sits on the ribbon side and keeps the modules deselected.
BUS_CS_MCU = 6
r = 135
for sig in [f"CS{i}" for i in range(12)] + ["LATCH", "OE"]:
    k = int(sig[2:]) if sig.startswith("CS") else 0
    side = "RB" if sig.startswith("CS") and k >= BUS_CS_MCU else "BUS"
    c.R(f"R{r}", "10k", f"{side}_{sig}", "+3V3_BUS", note="Inactive (high) while the MCU pin is not configured; "
        "on +3V3_BUS, as the IRQ and I2C2 pulls: nothing back-powers the modules with the ribbon rail off"
        if sig == "CS0" else "Not wired to the MCU: module deselected (decoder later)" if sig == "CS6" else "")
    r += 1
for sig in [f"CS{i}" for i in range(12)] + ["SCK", "MOSI", "LATCH", "OE"]:
    if not (sig.startswith("CS") and int(sig[2:]) >= BUS_CS_MCU):        # R155-R160 (CS6-CS11) removed
        c.R(f"R{r}", "49.9", f"BUS_{sig}", f"RB_{sig}", note="Series termination at the source" if sig == "CS0" else "")
    r += 1
for sig in ("SCK", "MOSI", "LATCH"):     # multipoint edges: 2 x 49.9 in parallel = 25 Ω
    c.R(f"R{r}", "49.9", f"BUS_{sig}", f"RB_{sig}", note="In parallel with the first: 25 Ω, first step above 2 V")
    r += 1
c.R(f"R{r}", "10k", "BUS_IRQ", "+3V3_BUS", note="IRQ: wired-OR of open-drain outputs (low with the rail off: "
    "the firmware ignores it then)")
c.R(f"R{r + 1}", "100k", "BUS_MISO", "GND", note="MISO is tri-stated when no module is selected")
c.R(f"R{r + 2}", "100k", "BUS_SCK", "GND", note="SCK low while the MCU pin is not configured: mode 0 idle")
c.R(f"R{r + 3}", "100k", "BUS_MOSI", "GND", note="MOSI defined while the MCU pin is not configured")
c.R(f"R{r + 4}", "2k", "BUS_SDA", "+3V3_BUS", note="I2C2 (PF0 / PF1) at 100 kHz, ribbon and 12 modules: rise < 1 µs")
c.R(f"R{r + 5}", "2k", "BUS_SCL", "+3V3_BUS")
assert r + 5 == 173, r
# ESD of every ribbon signal, at the header (order of the lines on the channels as on Bornier)
for k, group in enumerate((("RB_CS2", "RB_CS1", "RB_CS3", "RB_CS0"), ("RB_CS7", "RB_CS5", "RB_CS4", "RB_CS6"),
                           ("RB_CS9", "RB_CS8", "RB_CS11", "RB_CS10"), ("BUS_SDA", "BUS_SCL", "RB_SCK", "RB_MOSI"),
                           ("BUS_MISO", "RB_LATCH", "RB_OE", "BUS_IRQ"))):
    pins = {p: n for p, n in zip((1, 2, 4, 5), group)}
    pins.update({3: "GND", 8: "GND"})
    c.part(f"U{47 + k}", *ESD, pins, "ESD of the ribbon lines at the header, flow-through" if k == 0 else "")

# --------------------------------------------------------------------------------------------
# Decoupling: the pin each supply capacitor serves ("REF:pin", Decouple field), so the router places it there
# whatever the run. Signal capacitors (ADC reservoirs, debounce, crystal loads, compensation, soft start)
# are left out: their net has a single chip pin.
c.decouple({
    # Source OR-ing: charge pumps at VCAP, cable decoupling at the anode, C8 at the Q1 drain (sim/oring.py)
    "C1": "U1:1", "C3": "U2:1", "C5": "U3:1", "C135": "U52:1", "C139": "U53:1",
    "C2": "U1:6", "C4": "U2:6", "C6": "U3:6", "C140": "U53:6", "C8": "Q1:5", "C7": "Q2:5", "C126": "U43:6",
    # USB-C ports
    "C13": "U4:24", "C14": "U4:21", "C15": "U4:23", "C16": "U4:22", "C138": "J5:A4",
    # PoE module output
    "C17": "U6:1", "C18": "U6:1",
    # +5V buck: input at VIN, bootstrap, VCC, output at the inductor
    "C19": "U8:2", "C20": "U8:2", "C21": "U8:2", "C22": "U8:6", "C23": "U8:7",
    "C24": "L1:2", "C25": "L1:2", "C26": "L1:2",
    # VIN_BUS boost: input at L5, output at the diode, C121 at the Q10 drain
    "C117": "U42:2", "C118": "U42:1", "C119": "L5:1", "C120": "L5:1",
    "C121": "Q10:5", "C122": "D17:1", "C123": "D17:1", "C124": "D17:1",
    # +3V3 / +3V3_AUX bucks
    "C27": "U9:4", "C29": "U10:4", "C28": "L2:2", "C30": "L3:2",
    # MCU: one 100 nF per VDD pin, bulk, VCAP, VDDA / VREF+, VDD33USB
    "C31": "U11:17", "C32": "U11:30", "C33": "U11:39", "C34": "U11:52", "C35": "U11:62", "C36": "U11:72",
    "C37": "U11:84", "C38": "U11:108", "C39": "U11:121", "C40": "U11:131", "C41": "U11:144", "C42": "U11:6",
    "C43": "U11:71", "C44": "U11:106", "C45": "U11:33", "C46": "U11:32", "C47": "U11:95",
    # FPGA (FPGA_DECOUPLING: the pin each capacitor serves) and its 1.1 V / 2.5 V bucks
    **{ref: f"U13:{pin}" for ref, _, _, pin in FPGA_DECOUPLING},
    "C51": "U14:4", "C52": "U71:4", "C170": "L6:2", "C172": "L7:2",
    # USB3320C and its 1.8 V LDO
    "C61": "U16:1", "C62": "U16:5", "C63": "U15:28", "C64": "U15:30", "C65": "U15:20", "C66": "U15:21",
    "C67": "U15:32", "C173": "X1:4",
    # LAN8742A, magjack centre tap
    "C72": "U17:6", "C73": "U17:6", "C74": "U17:9", "C75": "U17:19", "C76": "U17:1", "C77": "U17:1",
    "C78": "J3:5",
    # Target translators, target supply
    "C79": "U18:1", "C80": "U18:6", "C81": "U19:1", "C82": "U19:8", "C83": "U20:1", "C84": "U20:8",
    "C85": "U21:1", "C86": "U21:6", "C87": "U22:5", "C158": "U54:1", "C159": "U54:8",
    "C89": "U25:10", "C90": "U25:11", "C91": "U25:1", "C92": "U25:4", "C93": "U25:5", "C94": "U25:4", "C174": "U25:5",
    "C96": "U26:6", "C97": "J7:1",
    # UI, flash, field bus
    "C98": "U27:8", "C101": "U28:3", "C102": "U28:5", "C103": "U29:8", "C104": "U30:5",
    # Shield supply: eFuse inputs, outputs at the connector, INA226s
    "C106": "U38:3", "C107": "J11:27", "C108": "U39:6", "C110": "U40:3", "C111": "J11:23", "C112": "U41:6",
    # Local bus switches
    "C127": "U44:1", "C128": "U44:6", "C129": "U45:9", "C130": "U45:5", "C131": "U46:9", "C132": "U46:5",
})

# --------------------------------------------------------------------------------------------
# Equivalent pins for the router (Cordeau, docs echange-broches-interface rev. 3 in the private work repository):
# Swap = net patterns, one group each; Swap_Pins = pin classes, one per FPGA bank (all banks at 3.3 V). Groups are
# those of the `group` column of fpga-io-ecp5.csv. A pattern can only use * and ?, so a CSV group that no single
# pattern isolates is split into sub-groups (a sub-group never mixes two CSV groups); nets left out stay put.
# Within one bank no pattern may catch two CSV groups; across banks the class keeps them apart (TGT_*: target in
# bank 0, target_slow in bank 1). Not listed: clock pins used as clocks (90 FMC_CLK, 69 FPGA_REFCLK, 37
# SHIELD_IO14), the configuration pins and the spare pad.
FPGA_SWAP = ("TGT_*", "SHIELD_IO*", "SHIELD_S*", "SHIELD_UART_*", "SHIELD_*ES*_N", "SYNC_*", "FMC_AD*", "FMC_N*",
             "FIELD_*", "HANDLER_IN*", "HANDLER_OUT*", "LED_*")


def fpga_clock_pins():
    """Pins of the CSV rows that need a clock input (`need` column: pclk, pll, gr), used as clocks."""
    return {int(row["pin"]) for row in _fpga_rows() if row["dir"] and row["need"] in ("pclk", "pll", "gr")}


FPGA_CLOCK_PINS = fpga_clock_pins()          # 90 FMC_CLK, 69 FPGA_REFCLK, 37 SHIELD_IO14 at the time of writing


def swap_fields():
    """Swap and Swap_Pins of U13, checked against the CSV groups; Swap and Swap_Pins of U11 (BUS_CS*)."""
    from fnmatch import fnmatchcase
    io, groups = fpga_io(), fpga_groups()
    classes = {}
    for pin, (group, bank) in groups.items():
        if int(pin) not in FPGA_CLOCK_PINS:
            classes.setdefault(f"B{bank}_33", []).append(int(pin))
    for pat in FPGA_SWAP:
        hits = [(groups[p][1], groups[p][0]) for p, (net, _) in io.items() if p in groups and fnmatchcase(net, pat)]
        assert hits, pat
        per_bank = {}
        for bank, group in hits:
            per_bank.setdefault(bank, set()).add(group)
        assert all(len(g) == 1 for g in per_bank.values()), (pat, per_bank)
    nets = [net for p, (net, _) in io.items() if p in groups]
    assert all(sum(fnmatchcase(n, pat) for pat in FPGA_SWAP) <= 1 for n in nets), "a net in two patterns"
    c.fields("U13", {"Swap": "; ".join(FPGA_SWAP),
                     "Swap_Pins": "; ".join(f"{k}: " + ", ".join(map(str, sorted(v))) for k, v in sorted(classes.items()))})
    mcu = {p: n for p, n in c.by_ref()["U11"]["pins"].items() if fnmatchcase(n, "BUS_CS*")}
    assert len(mcu) == BUS_CS_MCU, mcu
    c.fields("U11", {"Swap": "BUS_CS*", "Swap_Pins": "GPIO_BUS_CS: " + ", ".join(sorted(mcu, key=int))})


swap_fields()

# --------------------------------------------------------------------------------------------
# Frequency of the fast nets (label property read by cordeau-kicad, schematic.rs): the router lays the fastest
# first. Highest frequency the net carries: FMC at 100 MHz (PLL 2, 66.7 MHz without), ECP5 slave SPI 60 MHz at most
# (DS-02012 fCCLK), shield IOs 137.5 MHz (logic analyser sampling; 100 MHz for the oscilloscope), Ethernet MDI at
# the 125 Mbaud symbol rate of 100BASE-TX.
# Groups of fast nets, shared with netclasses.py (impedance classes): (name, nets, Frequency label).
FAST = {
    "USB_HS": (["USB_DP", "USB_DM"], "480MHz"),
    "USB_FS": (["USB_FS_DP", "USB_FS_DM"], "12MHz"),
    "ULPI": (["ULPI_CK", "ULPI_DIR", "ULPI_NXT", "ULPI_DIR_PHY", "ULPI_NXT_PHY", "ULPI_STP"]
             + [f"ULPI_D{i}" for i in range(8)], "60MHz"),
    "FLASH": (["FLASH_CLK", "FLASH_NCS"] + [f"FLASH_IO{i}" for i in range(4)], "100MHz"),
    "RMII": (["RMII_REF_CLK", "RMII_CRS_DV", "RMII_TX_EN", "RMII_TXD0", "RMII_TXD1", "RMII_RXD0", "RMII_RXD1"],
             "50MHz"),
    "ETH_MDI": (["ETH_TXP", "ETH_TXN", "ETH_RXP", "ETH_RXN"], "125MHz"),
    "PHY_REFCLK": (["PHY_REFCLK"], "24MHz"),
    "FPGA_REFCLK": (["FPGA_REFCLK", "FPGA_REFCLK_IN"], "50MHz"),
    "FPGA_CFG": (["FPGA_CCLK", "FPGA_CCLK_IN", "FPGA_MOSI", "FPGA_MISO"], "60MHz"),
    "FMC": (["FMC_CLK", "FMC_CLK_IN", "FMC_NE1", "FMC_NL", "FMC_NOE", "FMC_NWE", "FMC_NWAIT"]
            + [f"FMC_AD{i}" for i in range(16)], "100MHz"),
    "TARGET": (["TGT_SWCLK_3V3", "TGT_SWCLK_B", "TGT_SWCLK", "TGT_SWDIO_3V3", "TGT_SWDIO_B", "TGT_SWDIO",
                "TGT_TDI_3V3", "TGT_TDI_B", "TGT_TDI", "TGT_SWO_3V3", "TGT_SWO"], "50MHz"),
    "SHIELD_IO": ([n + s for n in SHIELD_IOS for s in ("", "_J")], "137.5MHz"),
    "XTAL_25": (["HSE_IN", "HSE_OUT", "ETH_XTAL1", "ETH_XTAL2", "ETH_XTAL2_Y"], "25MHz"),
}
FREQ = {n: f for nets, f in FAST.values() for n in nets}
c.frequency(FREQ)


# --------------------------------------------------------------------------------------------
# FPGA pins pulled on the board: their LPF PULLMODE is NONE, so the ECP5 default pull-down (30-150 µA, DS-02012 table
# 3.7) does not fight the board after configuration. Derived from the parts, not listed by hand. Data flow, no cycle:
# fpga_pins.py writes the pin list, this file reads it and writes the pull table, gen_lpf.py reads both files.
def _is_rail(net):
    return net == "GND" or net.startswith("+") or net == "TGT_VCC"


def fpga_pulls():
    """{signal: (net, rail, resistors)} of the FPGA pin list whose pin net is tied to a rail through a resistor,
    directly or behind one series resistor (TGT_DETECT_N through R192 to R191; the shield I²C, reset and presence
    through their 33 Ω)."""
    res = [(r, tuple(p["pins"].values())) for r, p in sorted(c.by_ref().items())
           if r.startswith("R") and len(p["pins"]) == 2]
    link = {}
    for r, (a, b) in res:
        link.setdefault(a, []).append((r, b))
        link.setdefault(b, []).append((r, a))
    direct = {n: [(r, e) for r, e in ends if _is_rail(e)] for n, ends in link.items() if not _is_rail(n)}
    direct = {n: v for n, v in direct.items() if v}
    out = {}
    for row in _fpga_rows():
        if not row["port"]:
            continue
        net = net_at_pin(row["signal"])
        via = [(r, e) for r, e in direct.get(net, [])]
        if not via:                                           # behind one series resistor
            via = [(f"{s}+{r}", e) for s, m in link.get(net, []) if m in direct for r, e in direct[m]]
        if via:
            out[row["signal"]] = (net, sorted({e for _, e in via})[0], " ".join(sorted(r for r, _ in via)))
    return out


def fpga_pulled():
    """Signals pulled on the board (see fpga_pulls)."""
    return set(fpga_pulls())


# The pull table is committed so that gen_lpf.py needs no KiCad library (CI): `python circuit.py` writes it,
# schematic.py fails when it is out of date. A file of its own, so that each file keeps one writer (fpga_pins.py
# writes the pin list).
PULLS_CSV = os.path.join(HW, "fpga-pulls.csv")


def fpga_pulls_text():
    lines = ["signal,net,rail,resistors"]
    lines += [f"{s},{net},{rail},{rs}" for s, (net, rail, rs) in sorted(fpga_pulls().items())]
    return "\n".join(lines) + "\n"


def fpga_pulls_up_to_date():
    try:
        with open(PULLS_CSV, encoding="utf-8", newline="") as f:
            return f.read() == fpga_pulls_text()
    except FileNotFoundError:
        return False


if __name__ == "__main__":
    with open(PULLS_CSV, "w", encoding="utf-8", newline="\n") as f:
        f.write(fpga_pulls_text())
    print(f"{len(fpga_pulls())} FPGA pins pulled on the board -> {PULLS_CSV}")
