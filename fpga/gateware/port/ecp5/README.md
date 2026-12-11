# ECP5 port (LFE5U-25F-6TG144): the gateware with the FMC link, compression and captures

Status: **capacity study** (area and timing on the open toolchain, test benches green; no
board yet). The top is `rtl/archet_top.v` built with `ECP5` (variant F-cs6 of the board
study): FMC link instead of the QSPI, no Pmod, 24 shield IOs, shield services and user
interface on the FPGA, and one capture per build. Protocol:
[docs/protocol.md](../../../../docs/protocol.md), "ECP5 board".

## Files

| File | Role |
|---|---|
| `cells.v` | iCE40 cells of the RTL (SB_IO, SPRAM, ...) on ECP5 primitives; PLLs (`pll_clocks`, `pll_100`, `pll_fmc`) |
| `sim_prims.v` | simulation models of the ECP5 primitives used by `cells.v` (yosys has black boxes only) |
| `build_ecp5.py` | yosys + nextpnr-ecp5 over several seeds: utilisation, maximum frequency per clock |
| `gen_lpf.py` | provisional pinout (`archet.lpf`, `archet_100.lpf`) from the prjtrellis database |
| `hier_stat.py` | cells per module of a synthesis without flattening |
| `wrap/` | blocks alone (inputs from a shift register, outputs folded into one pin) |

## IO cells and their latencies

`SB_IO` is emulated with the ECP5 IO registers. Latencies measured on an LFE5U-25F by the
Amaranth and Glasgow projects (amaranth `vendor/_lattice.py`, "fix OE phase for ECP5 DDR
buffer", tested on hardware; glasgow `gateware/iostream.py`: DDR t1 = 3, t2 = 1):

- `ODDRX1F` drives D0/D1 two cycles later than an output register;
- `IDDRX1F` presents the samples of a rising edge and of the next falling edge on the
  following rising edge, one cycle later than the iCE40 cell.

Every registered output with a registered (or no) enable, and every DDR output, goes
through an `ODDRX1F` and leaves exactly three cycles later than on the iCE40, its enable
delayed alike: the pins of one port keep their relative timing. A registered output with
an unregistered enable (shield IOs, released by `armed` without a clock; FMC AD, NWAIT;
target port directions) keeps the iCE40 latency (`OFS1P3DX`). Consequences:

- the sample delay of the SWD engine grows by **8 half-cycles** (SWD_CFG [5:0]): 6 out,
  2 in. The SWD and JTAG windows are those of the iCE40 shifted by 8 (`sim/sweep_swd.py`
  through these cells);
- a block read costs **8 more cycles per word** at 50 and 25 MHz (1,170 ns instead of
  1,010 ns per word at 50 MHz: 3.42 MB/s instead of 3.96), nothing at 12.5 MHz.

## Build

```
. D:\oss-cad-suite\environment.ps1
python gen_lpf.py                      # archet.lpf (FMC_CLK 66.7 MHz); --fmc 100 --out archet_100.lpf
python build_ecp5.py gateware          # gateware_scope, gateware_la, gateware_fmc100, lzss, uart
```

Designs: `gateware` (FMC 66.7 MHz, compression, services), `gateware_scope` and
`gateware_la` (the same with a capture), `gateware_fmc100` and `gateware_la_fmc100`
(FMC_CLK at 100 MHz through the second PLL), `lzss` and `uart` (blocks alone).

## Simulation

`python sim/run.py BENCH --ecp5` replaces the iCE40 cell models by `cells.v` and
`sim_prims.v`. `sim/regress.py` runs the SWD, SWO and raw IO benches both ways, and the
ECP5 benches (`tb_fmc`, `tb_upstream`, `tb_lzss`, `tb_scope`, `tb_la`, `tb_top_ecp5`).

## Clocks

| Clock | Frequency | Source | Logic |
|---|---|---|---|
| `clk_s` | 137.5 MHz | PLL 1 | SWO sampling (DDR), logic analyser |
| `clk_r` | 68.75 MHz | PLL 1 | SWO decoders, compressor and uplink ring |
| `clk_e` | 50 MHz | PLL 1 | SWD engines |
| `clk` | 25 MHz | PLL 1 | system |
| `fclk` | 50 / 66.7 MHz (100 with `FMC_PLL`) | FMC_CLK pin (PLL 2 with `FMC_PLL`) | FMC slave |
| `aclk` | 100 MHz | PLL 2 (`CAP_SCOPE`) | oscilloscope |

PLL 2 serves either the oscilloscope or the FMC at 100 MHz, not both.

## Results

See the capacity report of the work repository (`docs/cr-ecp5-capacite.md`); the figures
come from `build_ecp5.py` (3 seeds) and `hier_stat.py`.
