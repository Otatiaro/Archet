"""Synthesise, place and route swo_top for several sampling clocks and report timing.

Usage (OSS CAD Suite in the PATH): python fmax.py [--direct] [--seeds N] F_MHz...
For each F, icepll gives the PLL settings from the 50 MHz reference clock, yosys
synthesises, nextpnr places and routes with the clocks constrained, and the achieved
frequency of every clock domain is read from the nextpnr report. Output in build/.
"""
import argparse, json, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REF_MHZ = 50.0


def pll(f):
    out = subprocess.run(["icepll", "-i", str(REF_MHZ), "-o", str(f)], capture_output=True, text=True).stdout
    get = lambda k: int(re.search(rf"{k}:\s+(\d+)", out).group(1))
    achieved = float(re.search(r"F_PLLOUT:\s+([\d.]+) MHz \(achieved\)", out).group(1))
    return achieved, get("DIVR"), get("DIVF"), get("DIVQ"), get("FILTER_RANGE")


def run(f, direct, seed, build):
    fa, divr, divf, divq, filt = pll(f)
    tag = f"{'direct' if direct else 'gear'}_{f:g}_s{seed}"
    json_net = os.path.join(build, f"{'direct' if direct else 'gear'}_{f:g}.json")
    if not os.path.exists(json_net):
        defs = "-DSWO_DIRECT " if direct else ""
        chp = f"chparam -set DIVR {divr} -set DIVF {divf} -set DIVQ {divq} -set FILTER {filt} swo_top"
        subprocess.run(["yosys", "-q", "-p",
                        f"read_verilog {defs}swo_rx.v swo_top.v; {chp}; "
                        f"synth_ice40 -top swo_top -json {json_net}"], cwd=HERE, check=True)
    clocks = os.path.join(build, "clocks.py")
    with open(clocks, "w") as fh:
        fh.write(f'ctx.addClock("refclk", {REF_MHZ})\nctx.addClock("qspi_clk", 50)\n')
    report = os.path.join(build, f"{tag}.report.json")
    log = os.path.join(build, f"{tag}.log")
    r = subprocess.run(["nextpnr-ice40", "--up5k", "--package", "sg48", "--json", json_net,
                        "--pcf", "swo_top.pcf", "--pre-pack", clocks, "--seed", str(seed),
                        "--report", report, "--log", log, "--asc", os.path.join(build, f"{tag}.asc"), "--timing-allow-fail"],
                       cwd=HERE, capture_output=True, text=True)
    if r.returncode:
        sys.exit(f"nextpnr failed, see {log}")
    rep = json.load(open(report))
    return fa, rep


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("freqs", nargs="+", type=float)
    ap.add_argument("--direct", action="store_true")
    ap.add_argument("--seeds", type=int, default=1)
    a = ap.parse_args()
    build = os.path.join(HERE, "build")
    os.makedirs(build, exist_ok=True)
    for f in a.freqs:
        for seed in range(1, a.seeds + 1):
            fa, rep = run(f, a.direct, seed, build)
            fmax = rep["fmax"]
            cells = rep["utilization"]
            lut = cells["ICESTORM_LC"]["used"]
            line = "  ".join(f"{k}: {v['achieved']:.1f}/{v['constraint']:.1f}" for k, v in sorted(fmax.items()))
            print(f"F={fa:.1f} MHz seed {seed}  LC {lut}  {line}", flush=True)


if __name__ == "__main__":
    main()
