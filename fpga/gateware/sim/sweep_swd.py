"""Sample delay window of the SWD / JTAG engine: runs tb_swd over a grid of sample delays
(SDLY, 10 ns steps) and one-way chain delays (TPD: translator and cable, ns), with the
target's clock-to-out TCO, and prints PASS (.) or FAIL (x) per point.

Usage: python sweep_swd.py [--mode swd|jtag|cjtag] [--div N] [--tco ns]
       [--tpd 2,5,8,...] [--sdly 0-12] [-j N]
The full scenario of the bench runs at each point (SWEEP=0).
"""
import argparse, os, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))


def run(pt):
    mode, div, sdly, tpd, tco = pt
    args = [f"-PDIV={div}", f"-PSDLY={sdly}", f"-PTPD={tpd}", f"-PTCO={tco}"]
    if mode == "jtag":
        args.append("-DTGT_JTAG")
    elif mode == "cjtag":
        args.append("-DTGT_CJTAG")
    r = subprocess.run([sys.executable, os.path.join(HERE, "run.py"), "tb_swd"] + args,
                       capture_output=True, text=True)
    out = r.stdout + r.stderr
    return pt, r.returncode == 0 and "PASS" in out and "FAIL" not in out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", default="jtag", choices=["swd", "jtag", "cjtag"])
    ap.add_argument("--div", type=int, default=1)
    ap.add_argument("--tco", type=float, default=5.0)
    ap.add_argument("--tpd", default="2,3.5,5,6.5,8,10")
    ap.add_argument("--sdly", default="0-10")
    ap.add_argument("-j", type=int, default=os.cpu_count() or 2)
    a = ap.parse_args()
    lo, hi = (int(x) for x in a.sdly.split("-"))
    tpds = [float(x) for x in a.tpd.split(",")]
    pts = [(a.mode, a.div, s, t, a.tco) for t in tpds for s in range(lo, hi + 1)]
    with ThreadPoolExecutor(a.j) as ex:
        res = dict(ex.map(run, pts))
    print(f"{a.mode} DIV={a.div} ({50 / a.div:g} MHz) TCO={a.tco:g} ns: PASS '.' FAIL 'x'")
    print("TPD \\ SDLY " + " ".join(f"{s:>2}" for s in range(lo, hi + 1)))
    for t in tpds:
        print(f"{t:>9g}  " + " ".join(" ." if res[(a.mode, a.div, s, t, a.tco)] else " x"
                                     for s in range(lo, hi + 1)))


if __name__ == "__main__":
    main()
