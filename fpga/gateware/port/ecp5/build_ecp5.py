"""Build a design for the LFE5U-25F-6TG144 with the open toolchain (OSS CAD Suite in PATH):
yosys synth_ecp5, then nextpnr-ecp5 over several seeds. Prints the device utilisation and, per
seed, the maximum frequency of each clock against its constraint; with --hier, the cells of each
module (synthesis without flattening).

Usage: python build_ecp5.py DESIGN [--seeds N] [--define NAME ...] [--hier] [--freq MHZ]
DESIGN is one of the entries of DESIGNS below: the full gateware, or a block in its wrapper
(port/ecp5/wrap/), which feeds its inputs from a shift register and folds its outputs into one
pin, so that the block is placed and timed on its own.
Results in ../../build/ecp5/<DESIGN>: yosys and nextpnr logs, one summary per seed.
"""
import argparse, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
GW = os.path.normpath(os.path.join(HERE, "..", ".."))
RTL = os.path.join(GW, "rtl")
WRAP = os.path.join(HERE, "wrap")

GATEWARE = ["lib.v", "fmc_slave.v", "spram_fifo.v", "uplink.v", "upstream.v", "lzss_enc.v",
            "swd_engine.v", "swo_path.v", "uart.v", "dsp_cnt.v", "rawio.v", "regs.v",
            "i2c_master.v", "svc.v", "scope_cap.v", "la_cap.v", "archet_top.v"]
GW_SRC = [os.path.join(GW, "..", "swo", "swo_rx.v")] + GATEWARE
GW_DEF = ["ECP5", "SPRAM_AW=12", "SWO_AW=13"]
DESIGNS = {
    # name: (top, sources (rtl/ unless a path), defines, LPF)
    "gateware": ("archet_top", GW_SRC, GW_DEF, "archet.lpf"),
    "gateware_scope": ("archet_top", GW_SRC, GW_DEF + ["CAP_SCOPE"], "archet.lpf"),
    "gateware_la": ("archet_top", GW_SRC, GW_DEF + ["CAP_LA"], "archet.lpf"),
    # FMC at 100 MHz through the second PLL (pinout with FMC_CLK at 100 MHz: archet_100.lpf)
    "gateware_fmc100": ("archet_top", GW_SRC, GW_DEF + ["FMC_PLL"], "archet_100.lpf"),
    "gateware_la_fmc100": ("archet_top", GW_SRC, GW_DEF + ["CAP_LA", "FMC_PLL"], "archet_100.lpf"),
    "lzss": ("wrap_lzss", ["lzss_enc.v", os.path.join(WRAP, "wrap_lzss.v")], [], "wrap.lpf"),
    "uart": ("wrap_uart", ["uart.v", os.path.join(WRAP, "wrap_uart.v")], [], "wrap_fast.lpf"),
    "scope": ("wrap_scope", ["lib.v", "scope_cap.v", os.path.join(WRAP, "wrap_cap.v")], [], "wrap_cap100.lpf"),
    "la": ("wrap_la", ["lib.v", "la_cap.v", os.path.join(WRAP, "wrap_cap.v")], [], "wrap_cap137.lpf"),
    # wrap/wrap_fmc.v and wrap_fmc.lpf were never committed (entry added in 4a3e656): this design fails until they
    # exist; the full gateware builds fmc_slave.v anyway
    "fmc": ("wrap_fmc", ["lib.v", "fmc_slave.v", os.path.join(WRAP, "wrap_fmc.v")], ["ECP5"], "wrap_fmc.lpf"),
}


def sh(cmd, log):
    r = subprocess.run(cmd, capture_output=True, text=True)
    open(log, "w").write(r.stdout + r.stderr)
    return r.returncode, r.stdout + r.stderr


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("design", choices=sorted(DESIGNS))
    ap.add_argument("--seeds", type=int, default=3)
    ap.add_argument("--define", action="append", default=[])
    ap.add_argument("--hier", action="store_true", help="cells per module (no flattening)")
    ap.add_argument("--freq", type=float, help="default clock constraint, MHz")
    a = ap.parse_args()
    top, srcs, defs, lpf = DESIGNS[a.design]
    out = os.path.join(GW, "build", "ecp5", a.design)
    os.makedirs(out, exist_ok=True)
    files = [s if os.path.isabs(s) else os.path.join(RTL, s) for s in srcs]
    files = [os.path.join(HERE, "cells.v")] + files
    files = " ".join(f.replace("\\", "/") for f in files)
    dl = " ".join("-D" + d for d in defs + a.define)
    js = os.path.join(out, "design.json").replace("\\", "/")
    rc, log = sh(["yosys", "-p", f"read_verilog {dl} {files}; synth_ecp5 -top {top} -json {js}"],
                 os.path.join(out, "yosys.log"))
    if rc:
        sys.exit("yosys failed:\n" + log[-3000:])
    if a.hier:
        rc, log = sh(["yosys", "-p", f"read_verilog {dl} {files}; synth_ecp5 -noflatten -top {top}; "
                      "stat"], os.path.join(out, "yosys_hier.log"))
        cur = None
        for line in log.splitlines():
            m = re.match(r"=== (\S+) ===", line)
            if m:
                cur = m.group(1)
            m = re.match(r"\s+(\d+)\s+(TRELLIS_COMB|TRELLIS_FF|LUT4|TRELLIS_DPR16X4|DP16KD|MULT18X18D|ALU54B|CCU2C|\$_\w+)\s*$", line) or \
                re.match(r"\s+(TRELLIS_COMB|TRELLIS_FF|LUT4|TRELLIS_DPR16X4|DP16KD|MULT18X18D|ALU54B|CCU2C|\$_\w+)\s+(\d+)\s*$", line)
            if m and cur:
                n, c = (m.group(1), m.group(2)) if m.group(1).isdigit() else (m.group(2), m.group(1))
                print(f"  {cur}: {c} {n}")
    for seed in range(1, a.seeds + 1):
        cmd = ["nextpnr-ecp5", "--25k", "--package", "TQFP144", "--speed", "6", "--json", js,
               "--lpf", os.path.join(HERE, lpf), "--seed", str(seed), "--timing-allow-fail",
               "--report", os.path.join(out, f"report_s{seed}.json")]
        if not a.design.startswith("gateware"):     # the full top has every port in the board LPF: no unplaced IO
            cmd.append("--lpf-allow-unconstrained")
        if a.freq:
            cmd += ["--freq", str(a.freq)]
        rc, log = sh(cmd, os.path.join(out, f"nextpnr_s{seed}.log"))
        if rc:
            print(f"seed {seed}: nextpnr failed, see {out}")
            print(log[-2500:])
            continue
        if seed == 1:
            util = re.search(r"Device utilisation:(.*?)\n\n", log, re.S)
            for line in (util.group(1) if util else "").splitlines():
                m = re.search(r"(\w+):\s+(\d+)/\s*(\d+)\s+(\d+)%", line)
                if m and m.group(2) != "0":
                    print(f"  {m.group(1)} {m.group(2)}/{m.group(3)} ({m.group(4)}%)")
        # the last report of each clock is the final (routed) one
        fmax = {}
        for m in re.finditer(r"Max frequency for clock\s+'([^']+)': ([\d.]+) MHz \((PASS|FAIL) at ([\d.]+) MHz\)", log):
            fmax[m.group(1)] = (float(m.group(2)), m.group(3), float(m.group(4)))
        print(f"seed {seed}: " + "; ".join(f"{k} {v[0]:.1f} MHz ({v[1]} at {v[2]:g})" for k, v in sorted(fmax.items())))


if __name__ == "__main__":
    main()
