"""Build the gateware for the Spartan-6 XC6SLX9-2TQG144: yosys synthesis (native, OSS CAD
Suite), then ISE 14.7 implementation (ngdbuild, map, par, trce) in a Docker container.

Usage: python build_xc6s.py --ise <dir holding Xilinx/14.7> --lic <dir holding Xilinx.lic>
       [--define NAME ...] [--seeds N]
       [--image ubuntu:20.04]
Results in ../../build/xc6s: archet.edf, the ISE reports (.mrp utilisation, .twr timing)
and a one-line summary per seed (ISE "cost table" as the seed).
"""
import argparse, glob, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
GW = os.path.normpath(os.path.join(HERE, "..", ".."))
RTL = ["lib.v", "qspi_slave.v", "spram_fifo.v", "uplink.v", "swd_engine.v", "swo_path.v",
       "uart.v", "dsp_cnt.v", "rawio.v", "regs.v", "archet_top.v"]
PART = "xc6slx9-2-tqg144"


def sh(cmd, **kw):
    r = subprocess.run(cmd, capture_output=True, text=True, **kw)
    if r.returncode:
        sys.exit(" ".join(cmd[:3]) + " failed:\n" + (r.stdout + r.stderr)[-3000:])
    return r.stdout + r.stderr


# QSPI read data window at 50 MHz (docs/protocol.md, Transport): the MCU samples with its
# delay block, so the data must stay valid long enough for its setup and hold (DS13313
# table 77: 3.0 + 1.5 ns). UCF bounds only the maximum clock-to-pad; the minimum comes from
# the fast corner of the "Clock qspi_clk to Pad" table of the timing report.
QSPI_HALF = 10.0          # ns, half period at 50 MHz: one nibble per edge
QSPI_WINDOW = 4.5         # ns, MCU setup + hold


def qspi_window(twr):
    """Print the read data window of the QSPI pins and return whether it is wide enough."""
    i = twr.find("Clock qspi_clk to Pad")
    if i < 0:
        print("  QSPI read window: table not found")
        return False
    rows = []                 # (pin, slowest - phase, fastest - phase)
    pin = None
    for line in twr[i:].splitlines()[5:]:
        if line.startswith("---"):
            break
        m = re.match(r"(\S*)\s*\|\s*([\d.]+)\([RF]\)\|\s*\w+\s*\|\s*([\d.]+)\([RF]\)\|\s*\w+\s*\|[^|]*\|\s*([\d.]+)\|", line)
        if not m:
            continue
        pin = m.group(1) or pin
        ph = float(m.group(4))
        rows.append((pin, float(m.group(2)) - ph, float(m.group(3)) - ph))
    if not rows:
        print("  QSPI read window: no rows")
        return False
    slow = max(r[1] for r in rows)
    fast = min(r[2] for r in rows)
    win = QSPI_HALF + fast - slow
    print(f"  QSPI read window at 50 MHz: clock to pad {fast:.3f} to {slow:.3f} ns after each edge, "
          f"window {win:.3f} ns for {QSPI_WINDOW} ns ({'met' if win >= QSPI_WINDOW else 'NOT MET'})")
    return win >= QSPI_WINDOW


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ise", help="host directory containing Xilinx/14.7, mounted in the image "
                    "(omit with an image that already holds ISE, see Dockerfile)")
    ap.add_argument("--define", action="append", default=[])
    ap.add_argument("--seeds", type=int, default=1)
    ap.add_argument("--image", default="ubuntu:20.04")
    ap.add_argument("--lic", help="host directory holding the WebPACK Xilinx.lic")
    ap.add_argument("--synth-only", action="store_true",
                    help="yosys only (no ISE): checks that the design synthesises for Spartan-6")
    a = ap.parse_args()
    if not a.synth_only and not a.lic:
        ap.error("--lic is required unless --synth-only")
    out = os.path.join(GW, "build", "xc6s")
    os.makedirs(out, exist_ok=True)
    defs = " ".join("-D" + d for d in ["XC6S", "SPRAM_AW=12"] + a.define)
    srcs = [os.path.join(HERE, "cells.v"), os.path.join(GW, "..", "swo", "swo_rx.v")]
    srcs += [os.path.join(GW, "rtl", f) for f in RTL]
    srcs = " ".join(s.replace("\\", "/") for s in srcs)
    edf = os.path.join(out, "archet.edf").replace("\\", "/")
    sh(["yosys", "-q", "-l", os.path.join(out, "yosys.log"), "-p",
        f"read_verilog -lib +/xilinx/cells_xtra.v; read_verilog {defs} {srcs}; "
        f"synth_xilinx -family xc6s -top archet_top -flatten -iopad -ise; "
        f"delete t:$scopeinfo; setundef -zero; rename -hide w:*.PACKAGE_PIN w:*.GLOBAL_BUFFER_OUTPUT w:rgb.* w:gb_*.*; "
        f"attrmvcp -attr IOB -attr ASYNC_REG; "
        f"attrmap -remove src -remove hdlname -remove force_downto -remove single_bit_vector -remove module_not_derived; "
        f"attrmap -modattr -remove src -remove hdlname -remove module_not_derived; "
        f"write_edif -attrprop -pvector bra {edf}"])
    if a.synth_only:
        log = open(os.path.join(out, "yosys.log")).read()
        stat = log[log.rfind("=== archet_top ==="):].splitlines()
        cells = [i for i, l in enumerate(stat) if re.match(r"\s+\d+ cells", l)]
        stat = stat[cells[0]:cells[1]] if len(cells) > 1 else stat[:60]
        print("\n".join(l for l in stat
                        if re.match(r"\s+\d+\s+(cells|LUT|FD|RAMB|SRL|MUXCY|XORCY|CARRY|MUXF|DSP)", l)))
        return
    # UCF from the IO list of the board (hardware/fpga-io-xc6s.csv) and timing.ucf
    sh([sys.executable, os.path.join(HERE, "gen_ucf.py")])
    with open(os.path.join(HERE, "archet.ucf")) as f, open(os.path.join(out, "archet.ucf"), "w") as g:
        g.write(f.read())
    ise = os.path.abspath(a.ise).replace("\\", "/") if a.ise else None
    met = 0
    for seed in range(1, a.seeds + 1):
        script = (
            "set -e; source /opt/Xilinx/14.7/ISE_DS/settings64.sh >/dev/null; cd /w; "
            f"ngdbuild -quiet -p {PART} -uc archet.ucf archet.edf archet.ngd > ngdbuild.log 2>&1; "
            f"map -w -p {PART} -lc auto -ol high -t {seed} -o archet_map_s{seed}.ncd archet.ngd archet.pcf > map_s{seed}.log 2>&1; "
            f"par -w -ol high archet_map_s{seed}.ncd archet_s{seed}.ncd archet.pcf > par_s{seed}.log 2>&1; "
            f"trce -v 20 -u 20 archet_s{seed}.ncd archet.pcf -o archet_s{seed}.twr > trce.log 2>&1; "
            f"bitgen -w archet_s{seed}.ncd archet_s{seed}.bit archet.pcf > bitgen_s{seed}.log 2>&1")
        lic = os.path.abspath(a.lic).replace("\\", "/")
        vols = ["-v", f"{lic}:/root/.Xilinx:ro", "-v", f"{out.replace(chr(92), '/')}:/w"]
        if a.ise:
            vols += ["-v", f"{ise}:/opt/Xilinx"]
        r = subprocess.run(["docker", "run", "--rm"] + vols + [a.image, "bash", "-c", script],
                           capture_output=True, text=True)
        if r.returncode:
            print(f"seed {seed}: ISE failed, see the logs in {out}")
            for log in sorted(glob.glob(os.path.join(out, "*.log")), key=os.path.getmtime)[-1:]:
                print(open(log).read()[-2000:])
            continue
        mrp = open(os.path.join(out, f"archet_map_s{seed}.mrp")).read()
        twr = open(os.path.join(out, f"archet_s{seed}.twr")).read()
        use = []
        for k in ("Number of Slice Registers", "Number of Slice LUTs", "Number of occupied Slices",
                  "Number of RAMB16BWERs", "Number of RAMB8BWERs", "Number of BUFG/BUFGMUXs",
                  "Number of PLL_ADVs", "Number of bonded IOBs"):
            m = re.search(re.escape(k) + r":\s+([\d,]+) out of\s+([\d,]+)\s+(\d+)%", mrp)
            if m:
                use.append(f"{k.replace('Number of ', '')} {m.group(1)}/{m.group(2)} ({m.group(3)}%)")
        print(f"seed {seed}: " + "; ".join(use))
        for m in re.finditer(r"Timing constraint: (TS_\w+).*?Minimum period is\s+([\d.]+)ns", twr, re.S):
            print(f"  {m.group(1)}: minimum period {m.group(2)} ns ({1000 / float(m.group(2)):.1f} MHz)")
        # I/O constraints of the QSPI link: errors and the offset the design needs
        for blk in re.split(r"\n(?=Timing constraint: )", twr):
            # pad group form (TIMEGRP pads OFFSET = ...) or register group form
            # (OFFSET = ... COMP clk TIMEGRP regs edge)
            m = re.match(r'Timing constraint: (?:TIMEGRP "(\w+)" )?OFFSET = (IN|OUT) (-?[\d.]+ ns)'
                         r'(?: VALID ([\d.]+ ns))?\s+(BEFORE|AFTER)\s+COMP\s+"(\w+)"'
                         r'(?:\s+TIMEGRP\s+"?(\w+)"?)?\s+"(\w+)"', blk)
            if not m:
                continue
            err = re.search(r"(\d+) timing errors? detected\.", blk)
            setup = [float(s) for s in re.findall(r"Slack:\s+([-\d.]+)ns", blk)]
            hold = [float(s) for s in re.findall(r"Slack \(hold path\):\s+([-\d.]+)ns", blk)]
            paths = re.search(r"(\d+) paths analyzed", blk)
            print(f"  OFFSET {m.group(2)} {m.group(3)} {m.group(8).lower()} ({m.group(1) or m.group(7)}): "
                  f"{paths.group(1) if paths else '?'} paths, {err.group(1) if err else '?'} errors, "
                  f"worst slack {min(setup) if setup else '-'} ns"
                  + (f", hold {min(hold)} ns" if hold else ""))
        window_ok = qspi_window(twr)
        tail = re.search(r"^Timing errors: (\d+)", twr, re.M)
        print("  " + (f"{tail.group(1)} timing errors" if tail else "summary not found"))
        met += (bool(tail) and tail.group(1) == "0" and window_ok
                and os.path.exists(os.path.join(out, f"archet_s{seed}.bit")))
    print(f"{met}/{a.seeds} seeds meet timing with a bitstream")
    sys.exit(0 if met else 1)


if __name__ == "__main__":
    main()
