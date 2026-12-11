"""Run every test bench of the gateware and its parameter sets (OSS CAD Suite in PATH).

Usage: python regress.py [-j N]
Prints one line per run and exits with 1 if any run fails (FAIL printed, or no PASS).
"""
import argparse, os, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
RUNS = [
    ("tb_link", ["-PT=20.0"]),
    ("tb_link", ["-PT=25.0"]),
    ("tb_link", ["-PT=40.0"]),
    ("tb_rawio", []),
    ("tb_dsp", []),                          # DSP48A1 counters of the Spartan-6 build
    ("tb_swo", ["+mode=1", "+rate=50", "+eps=0.03"]),
    ("tb_swo", ["+mode=1", "+rate=50", "+eps=-0.03"]),
    ("tb_swo", ["+mode=1", "+rate=10", "+eps=0.02"]),
    ("tb_swo", ["+mode=2", "+rate=10", "+eps=0.02"]),
    ("tb_swo", ["+mode=2", "+rate=20", "+eps=0.03"]),
    ("tb_swo", ["+mode=2", "+rate=2", "+eps=0.01"]),
    ("tb_swo", ["+mode=3", "+rate=50", "+eps=0.013"]),
    ("tb_swo", ["+mode=3", "+rate=62.5", "+eps=0"]),
    ("tb_swo", ["+mode=3", "+rate=2", "+eps=0.03"]),
    ("tb_uart", []),
    ("tb_top", []),
    # Spartan-6 depth of the stream FIFOs (4 k words per block instead of 16 k)
    ("tb_top", ["-DSPRAM_AW=12", "-DSWO_AW=13"]),
    ("tb_link", ["-DSPRAM_AW=12"]),
    # small FIFOs: pointer wraps, then the MCU stops reading (back-pressure, event loss)
    ("tb_link", ["-DSPRAM_AW=9"]),
    ("tb_top", ["-DSPRAM_AW=9", "-DSWO_AW=10", "+stall"]),
    # QSPI dummy cycles: 10 is the smallest count that works at 50 MHz (13 specified)
    ("tb_link", ["-PT=20.0", "-PDUMMY=10"]),
    ("tb_swd", ["-PDIV=1", "-PSDLY=2"]),
    ("tb_swd", ["-PDIV=2", "-PSDLY=2"]),
    ("tb_swd", ["-PDIV=7", "-PSDLY=3"]),
    ("tb_swd", ["-PDIV=4", "-PSDLY=3"]),
    # SWD turnaround (TRN: cycles - 1), idle cycles after each transfer, data phase after
    # WAIT / FAULT (target with ORUNDETECT)
    ("tb_swd", ["-PDIV=1", "-PSDLY=2", "-PTRN=1"]),
    ("tb_swd", ["-PDIV=1", "-PSDLY=2", "-PTRN=2"]),
    ("tb_swd", ["-PDIV=1", "-PSDLY=2", "-PIDLE=1"]),
    ("tb_swd", ["-PDIV=1", "-PSDLY=2", "-PIDLE=5"]),
    ("tb_swd", ["-PDIV=1", "-PSDLY=2", "-PDATAPH=1"]),
    ("tb_swd", ["-PDIV=2", "-PSDLY=2", "-PTRN=2", "-PIDLE=5", "-PDATAPH=1"]),
    ("tb_swd", ["-PDIV=4", "-PSDLY=3", "-PTRN=3", "-PIDLE=1", "-PDATAPH=1"]),
    # block read with the result FIFO full: stopped then drained, or read slowly
    ("tb_swd", ["-PDIV=1", "-PSDLY=2", "-PSTALL=1"]),
    ("tb_swd", ["-PDIV=1", "-PSDLY=2", "-PSTALL=2"]),
    ("tb_swd", ["-PDIV=1", "-PSDLY=2", "-PSTALL=2", "-PTRN=1", "-PIDLE=1"]),
    ("tb_swd", ["-PDIV=4", "-PSDLY=3", "-PSTALL=1"]),
    # JTAG, TDO on its own pin (DDR register on the engine clock): 50 MHz at both points
    # of the window for 5 ns each way, and at its edges for 2 and 10 ns (sweep_swd.py)
    ("tb_swd", ["-DTGT_JTAG", "-PDIV=1", "-PSDLY=2"]),
    ("tb_swd", ["-DTGT_JTAG", "-PDIV=1", "-PSDLY=3"]),
    ("tb_swd", ["-DTGT_JTAG", "-PDIV=1", "-PSDLY=1", "-PTPD=2.0"]),
    ("tb_swd", ["-DTGT_JTAG", "-PDIV=1", "-PSDLY=4", "-PTPD=10.0"]),
    # (delay 6 at DIV=2 suited the former TDO path, resynchronised from the SWO pin)
    ("tb_swd", ["-DTGT_JTAG", "-PDIV=2", "-PSDLY=4"]),
    ("tb_swd", ["-DTGT_JTAG", "-PDIV=5", "-PSDLY=9"]),
    ("tb_swd", ["-DTGT_CJTAG", "-PDIV=1", "-PSDLY=2"]),
    ("tb_swd", ["-DTGT_CJTAG", "-PDIV=3", "-PSDLY=4"]),
    # LZSS compressor against its model (sim/lzss_model.py): random gaps and stalls, then
    # back to back (throughput)
    ("tb_lzss", []),
    ("tb_lzss", ["+fast"]),
]
# The same benches through the ECP5 IO cells (port/ecp5/cells.v, models of the ECP5
# primitives): DDR inputs and outputs, sample delay of the SWD engine shifted by the
# latency of the cells (tb_swd).
RUNS += [(b, a + ["--ecp5"]) for b, a in RUNS if b in ("tb_swd", "tb_swo", "tb_rawio")]
# FMC link through the ECP5 cells, clock-to-out of the LFE5U-6 (6.8 ns without PLL, 4.1 with):
# 50 and 66.7 MHz, 100 MHz with the PLL, 100 MHz without it must violate the timing
RUNS += [
    ("tb_fmc", ["--ecp5", "-PT=20.0"]),
    ("tb_fmc", ["--ecp5", "-PT=15.0"]),
    ("tb_fmc", ["--ecp5", "-PT=10.0", "-PTCO=4.1"]),
    ("tb_fmc", ["--ecp5", "-PT=10.0", "+expect_viol"]),
    # captures of the shield (ECP5 configurations)
    ("tb_scope", []),
    ("tb_la", []),
    # the integrated bench on the ECP5 top: FMC at 66.7 MHz, ring, FIFO depths of the ECP5
    ("tb_top_ecp5", ["--ecp5"]),
    ("tb_top_ecp5", ["--ecp5", "-DSPRAM_AW=12", "-DSWO_AW=13"]),
    # uplink to the ring, compressed and raw, the ring filled up by a slow reader
    ("tb_upstream", ["-DSPRAM_AW=12"]),
    ("tb_upstream", ["-DSPRAM_AW=12", "+raw"]),
]


def run(bench_args):
    bench, args = bench_args
    r = subprocess.run([sys.executable, os.path.join(HERE, "run.py"), bench] + args,
                       capture_output=True, text=True)
    out = r.stdout + r.stderr
    ok = r.returncode == 0 and "PASS" in out and "FAIL" not in out
    return bench, args, ok, out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-j", type=int, default=os.cpu_count() or 2)
    a = ap.parse_args()
    failed = 0
    with ThreadPoolExecutor(a.j) as ex:
        for bench, args, ok, out in ex.map(run, RUNS):
            print(f"{'PASS' if ok else 'FAIL'}  {bench} {' '.join(args)}")
            if not ok:
                failed += 1
                print("\n".join(out.splitlines()[-20:]))
    print(f"{len(RUNS) - failed}/{len(RUNS)} passed")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
