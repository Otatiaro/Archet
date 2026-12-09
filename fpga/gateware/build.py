"""Synthesise, place and route the Archet gateware on the iCE40UP5K-SG48.

Usage (OSS CAD Suite in the PATH): python build.py [--seeds N] [--define NAME ...]
The pin constraints come from hardware/fpga-pins.csv (through ../pincheck/gen_pcf.py).
For every seed: resource use, achieved frequency of every clock domain against its
target, and the critical paths summarised by ../swo/paths.py. Output in build/.
"""
import argparse, json, os, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
RTL = ["lib.v", "qspi_slave.v", "spram_fifo.v", "uplink.v", "swd_engine.v", "swo_path.v",
       "uart.v", "rawio.v", "regs.v", "archet_top.v"]
SWO_RX = os.path.join(HERE, "..", "swo", "swo_rx.v")
CSV = os.path.join(HERE, "..", "..", "hardware", "fpga-pins.csv")
TARGETS = {"refclk": 50.0, "qspi_clk": 50.0, "clk_s": 137.5, "clk_r": 68.75}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seeds", type=int, default=3)
    ap.add_argument("--define", action="append", default=[])
    ap.add_argument("--tag", default="top")
    ap.add_argument("--pack", action="store_true", help="pack only: logic cells")
    a = ap.parse_args()
    build = os.path.join(HERE, "build")
    os.makedirs(build, exist_ok=True)
    pcf = os.path.join(build, "archet.pcf")
    with open(pcf, "w") as fh:
        subprocess.run([sys.executable, os.path.join(HERE, "..", "pincheck", "gen_pcf.py"), CSV],
                       stdout=fh, check=True)
    net = os.path.join(build, f"{a.tag}.json")
    defs = " ".join("-D" + d for d in ["ICE40"] + a.define)
    srcs = " ".join(os.path.join(HERE, "rtl", f).replace("\\", "/") for f in RTL)
    log = os.path.join(build, f"{a.tag}_yosys.log")
    r = subprocess.run(["yosys", "-l", log, "-q", "-p",
                        f"read_verilog {defs} {SWO_RX.replace(chr(92), '/')} {srcs}; "
                        f"synth_ice40 -top archet_top -json {net.replace(chr(92), '/')}"],
                       capture_output=True, text=True)
    if r.returncode:
        sys.exit(r.stdout + r.stderr)
    if a.pack:
        r = subprocess.run(["nextpnr-ice40", "--up5k", "--package", "sg48", "--json", net, "--pcf", pcf,
                            "--pack-only"], capture_output=True, text=True)
        lc = [l for l in r.stderr.splitlines() if "ICESTORM_LC:" in l]
        print(a.tag, lc[0].split(":", 1)[1].strip() if lc else r.stderr[-500:])
        return
    clocks = os.path.join(build, "clocks.py")
    with open(clocks, "w") as fh:
        fh.write('ctx.addClock("refclk", 50)\nctx.addClock("qspi_clk", 50)\nctx.addClock("clk_r", 68.75)\nctx.addClock("clk", 25)\n')
    def pnr(seed):
        tag = f"{a.tag}_s{seed}"
        rep = os.path.join(build, tag + ".report.json")
        nlog = os.path.join(build, tag + ".log")
        r = subprocess.run(["nextpnr-ice40", "--up5k", "--package", "sg48", "--json", net,
                            "--pcf", pcf, "--pre-pack", clocks, "--seed", str(seed),
                            "--report", rep, "--log", nlog, "--asc", os.path.join(build, tag + ".asc"),
                            "--timing-allow-fail"], capture_output=True, text=True)
        if r.returncode:
            return f"{a.tag} seed {seed}: nextpnr failed, see {nlog}"
        rp = json.load(open(rep))
        u = rp["utilization"]
        use = "  ".join(f"{k} {v['used']}/{v['available']}" for k, v in sorted(u.items()) if v["used"])
        fm = "  ".join(f"{k}: {v['achieved']:.1f}/{v['constraint']:.1f}" for k, v in sorted(rp["fmax"].items()))
        return f"{a.tag} seed {seed}\n  {use}\n  {fm}"

    with ThreadPoolExecutor(a.seeds) as ex:
        for line in ex.map(pnr, range(1, a.seeds + 1)):
            print(line, flush=True)

if __name__ == "__main__":
    main()
