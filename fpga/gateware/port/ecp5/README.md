# ECP5 port (LFE5U-25F-6TG144): the gateware with the FMC link, compression and captures

Status: **capacity study** (area and timing on the open toolchain, test benches green; no
board yet). The top is `rtl/archet_top.v` built with `ECP5` (variant F-cs6 of the board
study): FMC link instead of the QSPI, no Pmod, 26 shield IOs, shield services and user
interface on the FPGA, and one capture per build. Protocol:
[docs/protocol.md](../../../../docs/protocol.md), "ECP5 board".

## Files

| File | Role |
|---|---|
| `cells.v` | iCE40 cells of the RTL (SB_IO, SPRAM, ...) on ECP5 primitives; PLLs (`pll_clocks`, `pll_100`, `pll_fmc`) |
| `sim_prims.v` | simulation models of the ECP5 primitives used by `cells.v` (yosys has black boxes only) |
| `build_ecp5.py` | yosys + nextpnr-ecp5 over several seeds: utilisation, maximum frequency per clock |
| `gen_lpf.py` | pinout of the board (`archet.lpf`, `archet_100.lpf`) from `hardware/fpga-io-ecp5.csv` (written by `hardware/gen/fpga_pins.py`): sites, pull wish, DRIVE; PULLMODE=NONE from `hardware/fpga-pulls.csv`, the pins pulled on the board (written by `hardware/gen/circuit.py`, checked by `schematic.py`; no KiCad needed here) |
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

## Results with the board pinout (2026-12-11)

Pinout of the board schematic (`hardware/fpga-io-ecp5.csv`, 26 shield IOs, 92 IOs), commit `c027968`, same tools
and 3 seeds. Worst-best of the 3 seeds, constraint in brackets:

| Design | Logic cells | Block RAM | Clocks |
|---|---|---|---|
| `gateware` | 12,189 (50 %) | 50/56 | all met; `clk_r` 69.9-73.2 (68.75), FMC 105.3-111.5 (66.7), `clk_e` 72.2-78.9 (50) |
| `gateware_scope` | 12,941 (53 %) | 54/56 | all met; `clk_r` 69.4-73.4, ADC clock 116.1-124.0 (100), FMC 110.8-117.0 |
| `gateware_la` | 12,528 (52 %) | 54/56 | **`clk_r` 66.8 and 67.0 on two seeds (68.75), 2.6-2.8 % short**; `clk_s` 144.8-162.5 (137.5), FMC 113.1-115.0 |
| `gateware_fmc100` | 12,026 (49 %) | 50/56 | all met; FMC through PLL 2 110.5-113.3 (100) |

`gateware_la` met every constraint with the provisional pinout below and misses `clk_r` on two seeds with the
board pinout: not addressed yet. `gateware_la_fmc100` was not run.

## Results (yosys 0.71, nextpnr-ecp5, OSS CAD Suite 2026-12-04, 3 seeds, provisional pinout)

| Design | Logic cells | Flip-flops | Block RAM | PLL | IOs | Clocks (worst-best of 3 seeds, constraint) |
|---|---|---|---|---|---|---|
| `gateware` | 11,849 (48 %) | 6,496 | 50/56 | 1/2 | 90/98 | all met; `clk_r` 69.6-72.9 (68.75), FMC 107.7-109.9 (66.7) |
| `gateware_scope` | 12,570 (52 %) | 6,808 | 54/56 | 2/2 | 90/98 | all met; ADC clock 106.8-116.2 (100) |
| `gateware_la` | 12,310 (51 %) | 6,747 | 54/56 | 1/2 | 90/98 | all met; `clk_s` 139.2-155.4 (137.5) |
| `gateware_fmc100` | 11,745 (48 %) | 6,496 | 50/56 | 2/2 | 90/98 | all met; FMC 111.4-116.2 (100) |
| `gateware_la_fmc100` | 12,174 (50 %) | 6,747 | 54/56 | 2/2 | 90/98 | `clk_r` 68.5 on one seed (68.75), others met |

Blocks alone: compressor 69.2-73.7 MHz (68.75), 2,104 cells, 752 flip-flops, 7 block RAMs;
UART 145.8-154.1 MHz (137.5), 210 cells; oscilloscope 163.7-164.6 MHz (100), 834 cells
with its wrapper, 4 block RAMs; logic analyser 151.1-153.3 MHz (137.5), 465 cells, 4 block
RAMs. No DSP block is used. The logic is half used; the block RAM and the
PLLs are the limits of the 25F.

FMC timing at the pins (DS13313 tables 68-69: data and NWAIT setup 3 ns, NWAIT hold 2.5
ns; ECP5 -6 clock-to-out 6.8 ns without PLL, 4.1 with; 0.5 ns of board each way), checked
by `sim/tb_fmc.v`: met at 50 and 66.7 MHz without PLL and at 100 MHz with it, violated at
100 MHz without. NWAIT leaves on the rising edge; its hold relies on the minimum
clock-to-out of the FPGA, which Lattice does not specify.
