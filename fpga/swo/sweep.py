"""Baud rate and margin sweeps of the SWO receiver, with the tb_swo_rx test bench.

Usage (OSS CAD Suite in the PATH, from this directory):
  python sweep.py baud --stim F.hex --rate 275 --from 40 --to 68.75 --step 0.25 [impairments]
      highest baud rate with no error over all corners
  python sweep.py asym --stim F.hex --rate 275 --baud 50 [impairments]
      largest line asymmetry (ns) with no error at that baud rate, all corners
  python sweep.py run --stim F.hex --rate 275 --baud 50 [impairments]
      one pass over all corners, prints every result

Impairments: --eps 0.03 (transmitter offset, both signs), --dcd 0.2 (falling-edge
samples shifted by the PLL duty cycle, both signs), --sjit 0.45 (ns p-p sampling
jitter), --jit (ns p-p line jitter), --asym (ns), --seeds N, --n (bytes).
Every corner is a combination of the signs of eps and dcd, and of the seeds.
"""
import argparse, concurrent.futures as cf, itertools, os, re, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
VVP = os.path.join(HERE, "build", "tb.vvp")


def build():
    os.makedirs(os.path.join(HERE, "build"), exist_ok=True)
    srcs = [os.path.join(HERE, f) for f in ("tb_swo_rx.v", "swo_rx.v", "tb_line.vh")]
    if os.path.exists(VVP) and os.path.getmtime(VVP) > max(map(os.path.getmtime, srcs)):
        return   # up to date: several sweeps may run at once
    subprocess.run(["iverilog", "-g2012", "-o", VVP, "tb_swo_rx.v", "swo_rx.v"], cwd=HERE, check=True)


def sim(stim, n, rate, baud, eps, dcd, sjit, jit, asym, seed):
    args = ["vvp", "-n", VVP, f"+stim={stim}", f"+rate={rate}", f"+baud={baud}", f"+eps={eps}",
            f"+dcd={dcd}", f"+sjit={sjit}", f"+jit={jit}", f"+asym={asym}", f"+seed={seed}"]
    if n:
        args.append(f"+n={n}")
    out = subprocess.run(args, cwd=HERE, capture_output=True, text=True).stdout
    m = re.search(r"RESULT (\d+) (\d+) (\d+) (-?\d+)", out)
    sent, received, errors, first = map(int, m.groups())
    return dict(baud=baud, eps=eps, dcd=dcd, sjit=sjit, jit=jit, asym=asym, seed=seed,
                sent=sent, received=received, errors=errors, first=first)


def corners(a, baud, asym=None):
    signs = lambda v: sorted({v, -v})
    for eps, dcd, seed in itertools.product(signs(a.eps), signs(a.dcd), range(1, a.seeds + 1)):
        yield (a.stim, a.n, a.rate, baud, eps, dcd, a.sjit, a.jit, a.asym if asym is None else asym, seed)


def all_pass(pool, a, baud, asym=None):
    res = list(pool.map(lambda c: sim(*c), corners(a, baud, asym)))
    bad = [r for r in res if r["errors"] or r["sent"] == 0]
    return not bad, res, bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("mode", choices=["baud", "asym", "run"])
    ap.add_argument("--stim", required=True)
    ap.add_argument("--n", type=int, default=0)
    ap.add_argument("--rate", type=float, default=275.0)
    ap.add_argument("--baud", type=float, default=50.0)
    ap.add_argument("--from", dest="lo", type=float, default=40.0)
    ap.add_argument("--to", dest="hi", type=float, default=68.75)
    ap.add_argument("--step", type=float, default=0.25)
    ap.add_argument("--eps", type=float, default=0.03)
    ap.add_argument("--dcd", type=float, default=0.2)
    ap.add_argument("--sjit", type=float, default=0.45)
    ap.add_argument("--jit", type=float, default=0.0)
    ap.add_argument("--asym", type=float, default=0.0)
    ap.add_argument("--seeds", type=int, default=2)
    ap.add_argument("--asym-sign", type=float, default=1.0, help="asym mode: -1 searches rising edges early")
    ap.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 2) - 2))
    a = ap.parse_args()
    build()
    with cf.ThreadPoolExecutor(a.jobs) as pool:
        if a.mode == "run":
            ok, res, _ = all_pass(pool, a, a.baud)
            for r in res:
                print(r)
            print("PASS" if ok else "FAIL")
        elif a.mode == "baud":
            # Every point of the grid: the result is not monotonic (whether the worst
            # sampling phase occurs depends on the ratio of the rates), so the answer is
            # the highest rate below which every rate passes.
            grid = [round(a.lo + i * a.step, 6) for i in range(int((a.hi - a.lo) / a.step + 1e-9) + 1)]
            jobs = [(b, c) for b in grid for c in corners(a, b)]
            res = list(pool.map(lambda bc: sim(*bc[1]), jobs))
            failed = {}
            for (b, _), r in zip(jobs, res):
                if r["errors"] or r["sent"] == 0:
                    failed.setdefault(b, []).append(r)
            for b in grid:
                f = failed.get(b)
                print(f"{b:7.3f} MBd  N = {a.rate / b:5.2f}  " + (f"FAIL {len(f)} corners, worst {max(x['errors'] for x in f)} errors" if f else "pass"))
            first_fail = min(failed) if failed else None
            ok = [b for b in grid if first_fail is None or b < first_fail]
            print(f"guaranteed: {ok[-1] if ok else 'none'} MBd (every rate up to it passes); "
                  f"first failure: {first_fail}; passing above it: {[b for b in grid if first_fail and b > first_fail and b not in failed]}")
        else:
            lo, hi = 0.0, 1000.0 / a.baud / 2      # asymmetry in ns, up to half a bit
            sg = a.asym_sign
            if not all_pass(pool, a, a.baud, lo)[0]:
                print("fails with no asymmetry")
                return
            while hi - lo > 0.05:
                mid = (lo + hi) / 2
                ok = all_pass(pool, a, a.baud, sg * mid)[0]
                print(f"asym {mid:6.3f} ns  {'pass' if ok else 'FAIL'}", flush=True)
                lo, hi = (mid, hi) if ok else (lo, mid)
            print(f"largest passing asymmetry: {sg * lo:+.2f} ns ({lo * a.baud / 1000:.3f} bit)")


if __name__ == "__main__":
    main()
