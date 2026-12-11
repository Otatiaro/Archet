# SWO receiver (UART / NRZ) for the iCE40UP5K

Receive path of the SWO trace on Archet: oversampling in the DDR input register of the
SWO pin, deserialiser, UART receiver with a fractional bit period, clock-domain-crossing
FIFO to the system clock. Written to find out how fast SWO can go on the
iCE40UP5K-SG48 with the Archet pinout, and to check the decoding in simulation. Manchester
is not covered.

| File | Content |
|---|---|
| `swo_rx.v` | Receiver core (`swo_rx`) and its configuration tables (`swo_rx_cfg`) |
| `swo_top.v` | PLL, SB_IO DDR sampling on pin 31, 2 to 4 deserialiser, receiver, EBR FIFO |
| `swo_top.pcf` | Pins, from [`hardware/fpga-pins.csv`](../../hardware/fpga-pins.csv) |
| `fmax.py` | Synthesis (yosys), place and route (nextpnr-ice40) for given sampling clocks |
| `paths.py` | Critical paths of a nextpnr log, one line per hop |
| `tb_swo_rx.v`, `tb_line.vh` | Test bench of the core: line model, sampling model, byte check |
| `tb_swo_top.v` | Test bench of the whole path with the yosys cell models (`-DSWO_SIM`) |
| `sweep.py` | Parallel sweeps: baud rate, asymmetry margin, single runs |

Requires the [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build) in the PATH.

```
python fmax.py --seeds 5 137.5                        # timing at F = 137.5 MHz
python sweep.py baud --stim bytes.hex --rate 275      # highest baud rate, all corners
python sweep.py asym --stim bytes.hex --rate 275 --baud 50
iverilog -g2012 -DSWO_SIM -o build/tbtop.vvp tb_swo_top.v swo_top.v swo_rx.v \
    $YOSYS_SHARE/ice40/cells_sim.v
vvp -n build/tbtop.vvp +stim=bytes.hex +n=5000 +baud=50 +eps=0.03 +duty=0.6
```

Stimulus: one byte per line in hex. Any SWO byte stream works; the results below use
ITM streams recorded from an STM32H523 at 250 MHz.

## Design

- **Sampling.** The PLL (from the 50 MHz MCU reference clock on pin 20) gives F and
  F / 2. The IO cell of pin 31 samples on both edges of F: 2 F samples/s. Two samples per
  F cycle are gathered into windows of 4 for the receiver, which runs at F / 2.
- **Receiver.** The bit period is in samples, with 6 fractional bits, so any baud rate
  is reachable from a fixed sampling clock. The start edge is located to the sample;
  bit i is sampled at the sample nearest to edge + (i + 1.5) period. The edge search
  restarts right after bit 7, so the whole stop bit is margin for a fast transmitter.
  At least 4 samples per bit (one sampling point per window).
- **Short loop.** The iCE40UP fabric costs about 2.5 ns per LUT level with routing. The
  next sampling point is held as whole windows to wait (a down counter with registered
  zero and one flags) plus a position in the window, whose sum with the period is
  computed one sample ahead; a frame start loads a precomputed table entry read by the
  index of the edge position. One pair of adders fills the table entries in turn from the period,
  in the receiver clock domain, into a small RAM (LUT RAM on the Spartan-6); the receiver
  is held in reset until every entry matches the current period.

## Timing (nextpnr-ice40, OSS CAD Suite 2026-12-04)

| Path | Delay | Limit |
|---|---|---|
| D_IN_1 (falling edge) to the first fabric register, half a period | 3.59 ns: 1.00 IO clock to out, 1.76 routing, 0.82 setup on LUT input I3 | **F ≤ 139.3 MHz** |
| Same, plain register (input I0), placement free, 3 seeds | 4.00 ns | F ≤ 125 MHz |
| Input I3 without `BEL`, 3 seeds | 3.59 ns twice, 4.98 ns once | F ≤ 139.3 or 100.4 MHz |
| Receiver at F / 2 | 67.7 to 74.2 MHz depending on the seed (4 of 5 seeds at 68.75) | F ≤ ~135 to 148 MHz |
| Cross-domain F to F / 2 (1 period of F by construction) | 4.39 ns | F ≤ 228 MHz |

The falling-edge sample of the DDR input register reaches the fabric half a period of F
after it is taken, through at least one routing hop: this is the limit of the sampling
rate. The receiver register is placed under the IO tile (`BEL` attribute) and fed through
I3. Datasheet limits (FPGA-DS-02008 2.4): 185 MHz on the global clock network, PLL duty
cycle 40 to 60 %, PLL period jitter 450 ps p-p, LVCMOS33 inputs 250 MHz.

Retained: **F = 137.5 MHz, 275 Msamples/s**, receiver at 68.75 MHz; 862 logic cells
of 5280 for the whole path, one EBR.

## Robustness (simulation, `tb_swo_rx`)

Impairments: transmitter rate offset (±3 %), falling-edge samples shifted by the PLL
duty cycle (±0.2 sample interval, 40 to 60 %), sampling jitter 0.45 ns p-p, line jitter
(p-p) and asymmetry (rising edges late by half of it, falling edges early by half of it).
Frames back to back. Every corner (signs of offset and duty cycle) × 2 seeds, 20 000 bytes
of a recorded ITM stream, every baud rate from 30 to 68.75 MBd in 0.25 MBd steps.

| Case | Highest rate with every rate below it passing |
|---|---|
| 275 MS/s, ±3 %, PLL duty cycle and jitter | **55.25 MBd** |
| same, plus line asymmetry ±1 ns and jitter 1 ns p-p | 40.0 MBd (+1 ns: 44.75; −1 ns: 40.0); 50 MBd passes too |
| same, plus line asymmetry ±2 ns and jitter 1 ns p-p | 36.25 MBd (+2 ns: 37.5; −2 ns: 36.25) |
| 250 MS/s, ±3 %, asymmetry +2 ns, jitter 1 ns | 33.0 MBd |
| 275 MS/s, no rate offset, asymmetry +2 / −2 ns, jitter 1 ns | 68.75 / 68.25 MBd (the core limit is 68.75: 4 samples per bit) |

Asymmetry margin (±3 %, PLL impairments, 4 seeds), positive (rising edges late) and
negative: 50 MBd (250 MHz / 5) +1.95 / −2.19 ns, or +1.29 / −1.48 ns with 1 ns p-p line
jitter; 41.67 MBd (250 MHz / 6) +3.84 / −1.27 ns, or +3.05 / −0.56 ns with jitter. At
50 MBd, offsets of 0.5 to 3 % in 0.5 % steps (both signs, ±1 ns asymmetry, 1 ns jitter)
all pass. With no rate offset and ±2 ns asymmetry, every rate up to 68.25 MBd passes.

Replay of whole recorded streams (STM32H523 at 250 MHz and 8 MHz, four captures), every
corner (±3 % × duty cycle 40 / 60 %, PLL jitter): **50 MBd, 15.46 million bytes, no
error**; again at 50 MBd on a 5.24 million byte capture with 1 ns of line asymmetry and
1 ns of jitter, no error; 25 MBd, the first 200 000 bytes of each capture, no error. The
whole path (`tb_swo_top`: DDR IO cell model, deserialiser, FIFO), 50 000 bytes at 25 and
50 MBd, ±3 %, duty cycles of 40 and 60 %, 1 ns asymmetry and jitter: no error. 75 MBd fails
(3.67 samples per bit at 275 MS/s, below the 4 of the core), even with no offset.

The pass/fail limit is not monotonic: whether the worst sampling phase occurs depends on
the ratio of the rates. Failures above the guaranteed rate are on bit 7 (read in the stop
bit or in bit 6), where the drift is largest. The timing budget of bit 7, in bits:

    0.5  >=  8.5 × offset  +  (1 + dcd) / N  +  jitter and asymmetry

with N samples per bit: the start edge is known to ±0.5 sample and the sampling point is
rounded to ±0.5 sample. With a 3 % offset, this requires N ≈ 5.2 or more before any line
impairment; without offset (baud rate known or measured), N = 4 holds.
