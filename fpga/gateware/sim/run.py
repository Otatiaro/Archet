"""Compile and run one test bench of the gateware with iverilog (OSS CAD Suite in PATH).

Usage: python run.py BENCH [--ecp5] [-P NAME=VALUE ...] [-D MACRO ...] [+plusarg ...]
BENCH is the test bench name (tb_link, tb_swd, ...); its sources are listed below.
--ecp5 replaces the iCE40 cell models by the ECP5 port (port/ecp5/cells.v and the
models of its primitives, port/ecp5/sim_prims.v) and defines ECP5.
The output of vvp is printed and the exit code is 1 when the bench prints FAIL.
"""
import os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
RTL = os.path.join(HERE, "..", "rtl")
SWO = os.path.join(HERE, "..", "..", "swo")
YOSYS = os.path.dirname(os.path.dirname(shutil.which("yosys")))
CELLS = os.path.join(YOSYS, "share", "yosys", "ice40", "cells_sim.v")
XCELLS = os.path.join(YOSYS, "share", "yosys", "xilinx", "cells_sim.v")
XILINX = {"tb_dsp"}            # benches of Spartan-6 primitives (-DXC6S, Xilinx models)

RTL_ALL = ["lib.v", "qspi_slave.v", "spram_fifo.v", "uplink.v", "swd_engine.v", "swo_path.v",
           "uart.v", "dsp_cnt.v", "rawio.v", "regs.v", "archet_top.v"]
RTL_ECP5 = ["lib.v", "fmc_slave.v", "spram_fifo.v", "uplink.v", "upstream.v", "lzss_enc.v",
            "swd_engine.v", "swo_path.v", "uart.v", "dsp_cnt.v", "rawio.v", "regs.v", "i2c_master.v",
            "svc.v", "scope_cap.v", "la_cap.v", "archet_top.v"]
BENCHES = {
    "tb_link": (["tb_link.v", "octospi_model.v"], ["lib.v", "qspi_slave.v", "spram_fifo.v", "uplink.v"]),
    "tb_swd": (["tb_swd.v", "swd_target.v", "jtag_target.v"], ["lib.v", "spram_fifo.v", "swd_engine.v"]),
    "tb_swo": (["tb_swo.v"], ["lib.v", "spram_fifo.v", "swo_path.v"]),
    "tb_uart": (["tb_uart.v"], ["lib.v", "uart.v"]),
    "tb_rawio": (["tb_rawio.v"], ["lib.v", "spram_fifo.v", "dsp_cnt.v", "rawio.v"]),
    # dsp_cnt as built for the Spartan-6, against the Xilinx cell models
    "tb_dsp": (["tb_dsp.v"], ["dsp_cnt.v"]),
    "tb_top": (["tb_top.v", "octospi_model.v", "swd_target.v", "jtag_target.v"], RTL_ALL),
    # the same bench on the ECP5 top (--ecp5): FMC link, ring, services
    "tb_top_ecp5": (["tb_top.v", "fmc_model.v", "swd_target.v", "jtag_target.v"], RTL_ECP5),
    # vectors written by lzss_model.py before the run (+vec=<dir>)
    "tb_lzss": (["tb_lzss.v"], ["lzss_enc.v"]),
    # ECP5 only (--ecp5): FMC link
    "tb_fmc": (["tb_fmc.v", "fmc_model.v"], ["lib.v", "fmc_slave.v"]),
    # captures of the shield (ECP5 configurations)
    "tb_scope": (["tb_scope.v"], ["lib.v", "scope_cap.v"]),
    "tb_la": (["tb_la.v"], ["lib.v", "la_cap.v"]),
    # uplink to the FMC ring, checked afterwards by lzss_model.py --check-ring
    "tb_upstream": (["tb_upstream.v"], ["lib.v", "spram_fifo.v", "uplink.v", "lzss_enc.v", "upstream.v"]),
}


def main():
    bench, args = sys.argv[1], sys.argv[2:]
    ecp5 = "--ecp5" in args
    args = [a for a in args if a != "--ecp5"]
    tb, rtl = BENCHES[bench]
    opts = [a for a in args if a.startswith(("-P", "-D"))]
    opts = [o if not o.startswith("-P") else "-P" + bench + "." + o[2:] for o in opts]
    plus = [a for a in args if a.startswith("+")]
    os.makedirs(os.path.join(HERE, "build"), exist_ok=True)
    out = os.path.join(HERE, "build", f"{bench}_{os.getpid()}.vvp")   # parallel runs (regress.py)
    srcs = [os.path.join(HERE, f) for f in tb] + [os.path.join(RTL, f) for f in rtl]
    srcs += [os.path.join(SWO, "swo_rx.v")] if any(f in rtl for f in ("swo_path.v",)) else []
    if ecp5:
        port = os.path.join(HERE, "..", "port", "ecp5")
        cmd = (["iverilog", "-g2012", "-DSIM", "-DECP5", "-o", out] + opts + srcs
               + [os.path.join(port, "cells.v"), os.path.join(port, "sim_prims.v")])
    elif bench in XILINX:
        cmd = ["iverilog", "-g2012", "-DSIM", "-DXC6S", "-o", out] + opts + srcs + [XCELLS]
    else:
        cmd = ["iverilog", "-g2012", "-DSIM", "-o", out] + opts + srcs + [CELLS]
    r = subprocess.run(cmd, capture_output=True, text=True)
    sys.stdout.write(r.stdout + r.stderr)
    if r.returncode:
        sys.exit(2)
    vec = None
    if bench in ("tb_lzss", "tb_upstream"):
        vec = os.path.join(HERE, "build", f"vectors_{os.getpid()}")
        os.makedirs(vec, exist_ok=True)
        plus.append("+vec=" + vec.replace("\\", "/"))
    if bench == "tb_lzss":
        r = subprocess.run([sys.executable, os.path.join(HERE, "lzss_model.py"), "--vectors", vec],
                           capture_output=True, text=True)
        sys.stdout.write(r.stdout + r.stderr)
        if r.returncode:
            sys.exit(2)
    r = subprocess.run(["vvp", "-n", out] + plus, capture_output=True, text=True, cwd=HERE)
    os.remove(out)
    if bench == "tb_upstream":
        c = subprocess.run([sys.executable, os.path.join(HERE, "lzss_model.py"), "--check-ring", vec],
                           capture_output=True, text=True)
        r.stdout += c.stdout + c.stderr
        if c.returncode or "PASS" not in c.stdout:
            r.stdout += "FAIL (ring check)\n"
    if vec:
        shutil.rmtree(vec, ignore_errors=True)
    sys.stdout.write(r.stdout + r.stderr)
    sys.exit(1 if "FAIL" in r.stdout or r.returncode else 0)


if __name__ == "__main__":
    main()
