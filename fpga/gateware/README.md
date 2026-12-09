# Archet gateware (Spartan-6 XC6SLX9-2TQG144)

Every function of the FPGA of [`docs/architecture.md`](../../docs/architecture.md), written
and tested in simulation, integrated into one top, placed and routed. The MCU ↔ FPGA
protocol is in [`docs/protocol.md`](../../docs/protocol.md).

**Status (2026-12-09): functionally complete in simulation; the whole gateware fits the
XC6SLX9 (73 % of the LUTs) and meets timing on every clock, with a bitstream, in CI.**
The pinout is provisional: the schematic still carries the iCE40UP5K the design started
on. That device is too small (the probe core alone, link + SWD + SWO, takes 94 % of it),
see "Results". The RTL is still written against the iCE40 primitives;
[`port/xc6s`](port/xc6s/README.md) maps them to the Spartan-6 and holds its build flow.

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
| `rtl/rawio.v` | 16 raw IOs: event timestamps to half a system cycle (20 ns), rules (trigger, delay, action), outputs and safe state; measurement units (count, period, high time) only with `NM` > 0 |
| `rtl/regs.v` | Register file, time base, PPS and SYNC_IN capture, watchdog, arming |
| `rtl/lib.v` | Synchronisers, Gray code, asynchronous and synchronous FIFOs |
| `sim/` | Test benches, target models, OCTOSPI model, `run.py` |
| `port/xc6s/` | Spartan-6 target: primitive mapping, constraints, yosys + ISE build, ISE image |
| `build.py` | iCE40 flow (yosys, nextpnr), kept for the capacity measurements |

## Clocks

| Clock | Frequency | Logic |
|---|---|---|
| `clk_e` | 50 MHz | SWD / JTAG engine: SWCLK up to 50 MHz by the DDR output register of its pin |
| `clk` | 25 MHz | System: registers, time base, uplink, FIFOs, raw IOs, UART, SWO packer |
| `clk_s` | 137.5 MHz | SWO sampling on both edges: 275 MS/s |
| `clk_r` | 68.75 MHz | SWO decoders |
| `qspi_clk` | ≤ 50 MHz | QSPI front end; from the MCU, runs only during transactions |

On the Spartan-6 the PLL makes the four internal clocks from FPGA_REFCLK (50 MHz, MCO2 of
the MCU; VCO 550 MHz), phase aligned. Fabric dividers, as on the iCE40, skew the divided
clock by about 4.5 ns there and fail hold on the crossings. Engine ↔ system is a timed
2:1 crossing; the SWO domains and the QSPI clock meet the others through Gray-pointer
FIFOs, toggles and synchronisers only, and are declared asynchronous in the constraints.

## Simulation

Requires the [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build) in the PATH.
The benches simulate the RTL with the iCE40 cell models; `tb_top` runs the top with its
real clocks (system at 25 MHz). `tb_rawio`, `tb_uart` and `tb_swo` clock their block
alone with a 50 MHz system clock: their figures below are those of that clock. In the
gateware the time steps are twice as long: 20 ns event timestamps, 40 ns SWO timestamps
(about 71 ns of the line at 50 MBd), rule delay steps of 40 ns with a fixed path of about
180 ns and up to 40 ns of jitter, UART up to 6.25 Mbaud (5 Mbaud simulated).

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
| `tb_link` | OCTOSPI model (quad DTR, 4 ns of clock routing, DLYB sampling) → IO cells → slave: 200 register write/read pairs, 20 downlink bursts (8 kB), 114 uplink blocks from four streams under random traffic (content, order, sequence numbers), empty read, block timeout and flush. Register reads pass from 10 dummy cycles at 50 MHz: 13 are specified |
| `tb_swd` | Engine against a DP + MEM-AP target (posted AP reads) behind translators and cable (5 ns each way, target 5 ns): line reset, IDCODE, 64-word block write and read, WAIT retried and exhausted, skipped commands, FAULT, parity error, no answer, recovery, pins, delay, marker. JTAG TAP (IDCODE, 32-bit and 41-bit DMI-shaped scans, per-bit TMS) with TDO through the SWO pin; the same TAP behind a cJTAG adapter (escape, activation packet, OScan1) |
| `tb_swo` | 275 MS/s pin model; UART at 10 and 50 MBd with ±3 % offset (3,000 bytes, timestamps within 63 ns of the line); Manchester at 2, 10, 13.75 and 20 Mbit/s in packets of 1–8 bytes; run lengths: the firmware estimate is within 0.05 % at 2 to 62.5 MBd |
| `tb_uart` | 115.2 kbaud to 10 Mbaud, TX and RX, RX with ±2 % offset |
| `tb_rawio` | 302 random edges on 16 IOs: every timestamp within one 10 ns step; units: 20 pulses of 301.3 ns every 1 µs counted and measured; rule with a 1 µs delay: 1,112.5–1,129.8 ns pin to pin over 40 trials (delay + one step + ~90 ns of fixed path; 17 ns jitter); chained and software rules; safe state; overflow and resynchronisation |
| `tb_top` | Integrated gateware: configuration, arming, an SWD queue (line reset, IDCODE, 200-word block write then read back, marker), SWO at 50 MBd back to back, 60 edges on four IOs with a rule, target UART echo, all at once; 14 blocks, 211 SWD words, 2,771 SWO bytes, 60 events, 100 UART bytes, no error. Also checked: safe state at power-up, LEDs, SYNC_OUT, PPS and SYNC_IN capture (count, 5 µs period, 3 ns offset); then the watchdog expires and the shield drivers are released. With `+stall` and small FIFOs (`-DSPRAM_AW=9`): the MCU stops reading for 1.5 ms while 613 SWD results and 1,200 edges arrive; the engine waits and every result comes out right, events are dropped with the loss flag and a new sync record |

SWD sample delay window (half cycles from the start of the bit, round trip 15 ns):
SWD 1–2 at 50 MHz, 0–3 at 25 MHz, 0–5 at 12.5 MHz; cJTAG 2 at 50 MHz, 2–4 at 25 MHz;
JTAG (TDO through the SWO pin, resynchronised) 6–7 at 25 MHz, none at 50 MHz. SWD block
reads at 50 MHz: 62.5 cycles per word, 3.2 MB/s.

## Results

### Spartan-6 XC6SLX9-2TQG144 (yosys 0.71, ISE 14.7, 4 rules, no measurement unit)

| Resource | Used | Available | |
|---|---|---|---|
| Slice LUTs | 4,176 | 5,720 | 73 % |
| Slice registers | 3,314 | 11,440 | 28 % |
| Occupied slices | 1,367 | 1,430 | 95 % |
| Block RAM | 18 RAMB16 + 5 RAMB8 (half blocks) | 32 blocks | |
| IOs | 39 | 102 | |

1,544 LUTs are unused, but 93 to 96 % of the slices are occupied depending on the seed:
how much more logic packs into them is not measured.

Timing over three seeds (map cost tables), all constraints met, setup and hold:

| Clock | Target | Achieved (worst seed) |
|---|---|---|
| `qspi_clk` | 50 MHz | 75.2 MHz |
| `clk` | 25 MHz | 56.8 MHz |
| `clk_e` | 50 MHz | 75.7 MHz |
| `clk_r` | 68.75 MHz | 108.8 MHz |
| `clk_s` | 137.5 MHz | 164.1 MHz |

The stream FIFOs are four times shallower than on the iCE40 (4 k words per SPRAM block,
`SPRAM_AW` = 12; depths in [`docs/protocol.md`](../../docs/protocol.md)): about 11 of the
32 block RAMs are left to deepen them.

### iCE40UP5K, first implementation (nextpnr-ice40 0.11.1): why the device changed

A later area pass (engine at 50 MHz, system at 25 MHz, measurement units removed) brought
the whole gateware with one rule to 6,130 logic cells, still above the 5,280 available;
the probe core alone (link, SWD, SWO) takes 4,976 (94 %) and placement fails from about
93 %. The figures below are those of the first implementation, system clock at 50 MHz.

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

Timing of the subsets that fit, 3 seeds each, achieved / target:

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
  137.5 MHz, and is resynchronised to the engine clock (7.3 ns of uncertainty). The
  Spartan-6 has spare pins for a separate TDO.
- SWD sample delay granularity is 10 ns (half an engine cycle).
- Raw IO timestamps, PPS and SYNC_IN captures have a 20 ns step; the target UART tops
  out at 6.25 Mbaud.
- Manchester half bit ≥ 6 samples (≤ 22.9 Mbit/s); tested up to 20 Mbit/s.
- The OScan1 handover from target (TDO slot) to probe (nTDI slot) has no margin: both
  switch on the same TCKC falling edge.
- The Manchester format (idle low, start bit 1, a 1 is high then low) and the cJTAG
  activation packet follow a reading of the specifications and are checked only against
  the models of these benches: to verify on real targets.
- A rule acts on its target (target nRST, target IO0, SYNC_OUT included) without the
  shield being armed: to decide whether arming should gate the rules.
- No bench runs the Spartan-6 netlist or its primitive mapping (`port/xc6s/cells.v`):
  simulation covers the RTL with the iCE40 cell models, ISE covers timing. The mapping,
  the DDR IO cells in particular, is to verify on hardware.
