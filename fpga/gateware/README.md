# Archet gateware (iCE40UP5K-SG48)

Every function of the FPGA of [`docs/architecture.md`](../../docs/architecture.md), written
and tested in simulation, integrated into one top, synthesised and placed. The MCU ↔ FPGA
protocol is in [`docs/protocol.md`](../../docs/protocol.md).

**Status (2026-12-07): functionally complete in simulation. This first implementation,
written for function with a single area pass, does not fit the iCE40UP5K (8,851 logic
cells for 5,280; DSP blocks and 16 EBR unused) and the subsets that fit miss their clock
targets (system clock 26–30 MHz for 50).** An area and timing pass with a budget per
block comes next. Details in "Results" below.

## Structure

| File | Block |
|---|---|
| `rtl/archet_top.v` | Top: pins ([`hardware/fpga-pins.csv`](../../hardware/fpga-pins.csv)), PLL, clocks, wiring. `NM`, `NR` and `NO_<block>` defines size or remove blocks (capacity measurements) |
| `rtl/qspi_slave.v` | Quad DTR slave on OCTOSPI2: opcodes, register CDC handshake, downlink stream bytes, block reads |
| `rtl/uplink.v` | Block former: stream choice, 16-byte header, two block buffers (EBR, written 16-bit by the system clock, read 8-bit by the QSPI clock), IRQ |
| `rtl/spram_fifo.v` | 16-bit FIFO in one or two SPRAM blocks, reserved header slots for the SWO packer |
| `rtl/swd_engine.v` | SWD / JTAG / cJTAG OScan1 engine: command queue, WAIT retries, parity, blocks, sequences, scans, escapes, pins, delays, markers; SWCLK by DDR output, SWDIO sampled by DDR input with an adjustable delay |
| `rtl/swo_path.v` | SWO: DDR sampling at 275 MS/s, deserialiser, UART receiver (`../swo/swo_rx.v`), Manchester, run lengths for baud rate detection, CDC FIFO; packer of timestamped records |
| `rtl/uart.v` | Target UART bridge, fractional baud rate |
| `rtl/rawio.v` | 16 raw IOs: 10 ns event timestamps, measurement units (count, period, high time), rules (trigger, delay, action), outputs and safe state |
| `rtl/regs.v` | Register file, time base, PPS and SYNC_IN capture, watchdog, arming |
| `rtl/lib.v` | Synchronisers, Gray code, asynchronous and synchronous FIFOs |
| `sim/` | Test benches, target models, OCTOSPI model, `run.py` |
| `build.py` | Synthesis and place and route, several seeds in parallel |

## Clocks

| Clock | Frequency | Source | Logic |
|---|---|---|---|
| `refclk` | 50 MHz | FPGA_REFCLK (MCO2 of the MCU), pin 20 | System: registers, SWD engine (SWCLK up to 50 MHz by the DDR output register), uplink, SPRAM FIFOs, raw IOs, UART |
| `clk_s` | 137.5 MHz | PLL (single output) | SWO sampling on both edges: 275 MS/s |
| `clk_r` | 68.75 MHz | `clk_s` / 2 in the fabric, global buffer | SWO decoders |
| `qspi_clk` | ≤ 50 MHz | MCU, pin 15 (not a GBIN) | QSPI front end, runs only during transactions |

The two-output PLL (`SB_PLL40_2F_CORE`, as in [`../swo`](../swo/README.md)) cannot be
used: its port B goes through the input path of the IO cell of pin 37 (SHIELD_IO7),
which would then be output only. With the one-output PLL, `clk_r` is divided in the
fabric; the deserialiser finds its phase against `clk_s` by itself (tested in simulation
with 3.5 ns of skew), but nextpnr does not time this crossing.

SYNC_OUT (pin 21) shares an IO tile with a QSPI pin: its IO cell cannot be clocked by
`refclk`, so it is driven by a fabric register.

## Simulation

Requires the [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build) in the PATH.

```
cd sim
python regress.py                            # every bench and parameter set (what CI runs)
python run.py tb_top                         # whole gateware, every stream at once
python run.py tb_swd -PDIV=1 -PSDLY=2        # SWD at 50 MHz (-DTGT_JTAG, -DTGT_CJTAG)
python run.py tb_swo +mode=1 +rate=50 +eps=0.03
python run.py tb_link -PT=20.0               # QSPI link, registers, streams, blocks
python run.py tb_rawio; python run.py tb_uart
```

| Bench | What it proves |
|---|---|
| `tb_link` | OCTOSPI model (quad DTR, 4 ns of clock routing, DLYB sampling) → IO cells → slave: 200 register write/read pairs, 20 downlink bursts (8 kB), 127 uplink blocks from four streams under random traffic (content, order, sequence numbers), empty read, block timeout and flush. Register reads pass from 5 dummy cycles at 50 MHz, fail at 4: 8 are specified |
| `tb_swd` | Engine against a DP + MEM-AP target (posted AP reads) behind translators and cable (5 ns each way, target 5 ns): line reset, IDCODE, 64-word block write and read, WAIT retried and exhausted, skipped commands, FAULT, parity error, no answer, recovery, pins, delay, marker. JTAG TAP (IDCODE, 32-bit and 41-bit DMI-shaped scans, per-bit TMS) with TDO through the SWO pin; the same TAP behind a cJTAG adapter (escape, activation packet, OScan1) |
| `tb_swo` | 275 MS/s pin model; UART at 10 and 50 MBd with ±3 % offset (3,000 bytes, timestamps within 63 ns of the line); Manchester at 2, 10, 13.75 and 20 Mbit/s in packets of 1–8 bytes; run lengths: the firmware estimate is within 0.05 % at 2 to 62.5 MBd |
| `tb_uart` | 115.2 kbaud to 10 Mbaud, TX and RX, RX with ±2 % offset |
| `tb_rawio` | 302 random edges on 16 IOs: every timestamp within one 10 ns step; units: 20 pulses of 301.3 ns every 1 µs counted and measured; rule with a 1 µs delay: 1,112.5–1,129.8 ns pin to pin over 40 trials (delay + one step + ~90 ns of fixed path; 17 ns jitter); chained and software rules; safe state; overflow and resynchronisation |
| `tb_top` | Integrated gateware: configuration, arming, an SWD queue (line reset, IDCODE, 200-word block write then read back, marker), SWO at 50 MBd back to back, 60 edges on four IOs with a rule, target UART echo, all at once; 24 blocks, 211 SWD words, 2,573 SWO bytes, 60 events, 100 UART bytes, no error. Also checked: safe state at power-up, LEDs, SYNC_OUT, PPS and SYNC_IN capture (count, 5 µs period, 3 ns offset); then the watchdog expires and the shield drivers are released |

SWD sample delay window (half cycles from the start of the bit, round trip 15 ns):
SWD 1–2 at 50 MHz, 0–3 at 25 MHz, 0–5 at 12.5 MHz; cJTAG 2 at 50 MHz, 2–4 at 25 MHz;
JTAG (TDO through the SWO pin, resynchronised) 6–7 at 25 MHz, none at 50 MHz. SWD block
reads at 50 MHz: 62.5 cycles per word, 3.2 MB/s.

## Results (yosys 0.71, nextpnr-ice40 0.11.1, OSS CAD Suite 2026-12-04)

### Capacity

Logic cells after packing (`nextpnr --pack-only`), 5,280 available:

| Configuration | LC | |
|---|---|---|
| Everything (4 measurement units, 4 rules) | 8,851 | 167 % |
| Without raw IO block | 5,653 | 107 % |
| Raw IOs with event capture only (no unit, no rule) | 6,193 | 117 % |
| 1 unit, 1 rule | 6,834 | 129 % |
| Link, registers, uplink and FIFOs only | 1,734 | 33 % |

Per block: link and infrastructure ~1,730; SWD engine ~1,620; SWO ~1,920; UART ~330;
raw IOs without units or rules ~540; one measurement unit ~300; one rule ~360. The SWD
engine, SWO and the infrastructure alone take 100 % of the device. Placement fails from
about 93 % (1 seed in 3).

### Timing

Subsets that fit, 3 seeds each, achieved / target:

| Subset | LC | refclk | qspi_clk | clk_s | clk_r |
|---|---|---|---|---|---|
| Link + SWD + UART + event capture | 4,291 | 28.2–29.1 / 50 | 46.7–47.5 / 50 | | |
| Link + SWO + UART | 4,019 | 29.1–29.2 / 50 | 51.6–54.2 / 50 | 139.3 / 137.5 | 32.0–33.7 / 68.75 |

`clk_s` meets its target (sampling registers placed as in `../swo`). The other domains
fail on long combinational chains (8 to 11 LUT levels, two thirds routing): the event
capture, the SWD sequencer, the register handshake, the Manchester decoder. At about
2.6 ns per LUT level with routing, 50 MHz allows about 6 levels; each block needs a
pipelining pass, as the SWO receiver had (37 → 70 MHz), which adds registers to a design
that is already too large.

## Known limits

- JTAG TCK is limited to 25 MHz: TDO shares the SWO pin, whose IO cell is clocked at
  137.5 MHz, and is resynchronised to the system clock (7.3 ns of uncertainty).
- SWD sample delay granularity is 10 ns (half a system cycle).
- Manchester half bit ≥ 6 samples (≤ 22.9 Mbit/s); tested up to 20 Mbit/s.
- The OScan1 handover from target (TDO slot) to probe (nTDI slot) has no margin: both
  switch on the same TCKC falling edge.
- The Manchester format (idle low, start bit 1, a 1 is high then low) and the cJTAG
  activation packet follow a reading of the specifications and are checked only against
  the models of these benches: to verify on real targets.
- The `clk_s` → `clk_r` crossing (fabric divider) is not timed by nextpnr.
