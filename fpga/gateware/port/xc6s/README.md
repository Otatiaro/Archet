# Spartan-6 target (XC6SLX9-2TQG144)

The gateware is written against the iCE40 primitives (`SB_IO`, `SB_GB`, `SB_PLL40_CORE`,
`SB_SPRAM256KA`, `SB_RGBA_DRV`). `cells.v` maps them to Spartan-6 primitives; with the
`XC6S` define, `archet_top.v` also takes every clock from the PLL (`xc6s_clocks`), phase
aligned, instead of fabric dividers.

| File | Role |
|---|---|
| `cells.v` | iCE40 primitives on Spartan-6 (IDDR2/ODDR2/IOBUF, BUFG, PLL_BASE, block RAM) |
| `gen_ucf.py` | writes `archet.ucf` from the IO list of the board, [`hardware/fpga-io-xc6s.csv`](../../../../hardware/fpga-io-xc6s.csv), and `timing.ucf`; fails if a port has no pin or a signal no port. Run by the build |
| `timing.ucf` | clock periods, asynchronous crossings, OFFSET IN/OUT of the QSPI link (STM32H723 datasheet DS13313, table 77) |
| `archet.ucf` | generated, committed for reading: one LOC per port, LVCMOS33, VCCAUX 3.3 V |
| `build_xc6s.py` | UCF, yosys synthesis, then ISE implementation in a Docker container |
| `ise/` | reduction of an ISE install to this flow, and its Docker image |

## Flow

Synthesis is yosys (`synth_xilinx -family xc6s`, OSS CAD Suite). Implementation is ISE 14.7
(ngdbuild, map, par, trce, bitgen), the last free tool that supports Spartan-6. ISE runs in a
Linux container, so the same flow works on Windows, Linux and CI agents.

```
python build_xc6s.py --synth-only --define NR=4                     # yosys only, no ISE
python build_xc6s.py --image archet-ise:14.7 --lic <dir> --define NR=4 --seeds 3
python build_xc6s.py --ise <dir holding 14.7/ISE_DS> --lic <dir> ... # full install mounted
```

Outputs go to `../../build/xc6s`: `archet_s<seed>.bit`, the map report (`archet_map_s<seed>.mrp`)
and the timing report per seed (`archet_s<seed>.twr`). The script prints utilisation, the
minimum period of each clock, the result of each OFFSET constraint of the QSPI link and
the timing error count.

## ISE image

Xilinx's licence does not allow redistributing ISE: build the image from your own copy and
keep it private.

1. Get ISE 14.7 for Linux 64-bit (or extract `/opt/Xilinx` from the Xilinx ISE 14.7 VM).
2. Reduce it (~550 MB instead of 12 GB):
   `docker run --rm -v <ISE>/opt/Xilinx:/opt/Xilinx:ro -v <out>:/out -v <this dir>/ise:/s:ro ubuntu:20.04 bash /s/reduce.sh /s/files.txt /out`
3. Build: `docker build -t archet-ise:14.7 -f ise/Dockerfile <out>` (~260 MB compressed).

`ise/files.txt` lists what the flow opens, recorded with `ise/trace.sh` (strace); `reduce.sh`
keeps those files plus the whole of `ISE/bin/lin64`, `ISE/spartan6`, `ISE/msg` and `ISE/data`
(without iMPACT). If a new primitive or tool step fails in the reduced image, rerun
`trace.sh` against the full install and rebuild.

**Licence**: map and par need a WebPACK licence (free, from the AMD licensing site). Pass the
directory holding `Xilinx.lic` with `--lic`; it is mounted read-only on `/root/.Xilinx`.
Never commit it.

## CI

`.github/workflows/gateware.yml` has two jobs:

- `sim-synth`, free tools only: the test benches (`sim/regress.py`) and the yosys synthesis,
  for every push and pull request that touches `fpga/` or the workflow;
- `bitstream`: place and route, timing and bitstreams on three seeds, with the ISE image from
  a private package (`ghcr.io/otatiaro/archet-ise`) and the licence in the `XILINX_LIC`
  secret. It runs for pushes and for pull requests from branches of this repository (forks
  get no secrets). Bitstreams and reports are uploaded as the `xc6s-bitstreams` artifact. The
  job fails when no seed meets timing.
