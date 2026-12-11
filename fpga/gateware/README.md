# Archet gateware (Spartan-6 XC6SLX9-2TQG144)

Every function of the FPGA of [`docs/architecture.md`](../../docs/architecture.md), written
and tested in simulation, integrated into one top, placed and routed. The MCU ↔ FPGA
protocol is in [`docs/protocol.md`](../../docs/protocol.md).

**Status (2026-12-10): functionally complete in simulation at the level of the Spartan-6
schematic (32 shield IOs, Pmod and handler ports, separate TDO, releasable target port);
the whole gateware fits the XC6SLX9 (90 % of the LUTs, 99 % of the slices) and meets
timing; the QSPI link runs at 25 MHz by default, at 50 MHz with the MCU delay block
tuned (see "Results").** Pins come from the board's IO list
([`hardware/fpga-io-xc6s.csv`](../../hardware/fpga-io-xc6s.csv)). The design started on
the iCE40UP5K, too small (the probe core alone, link + SWD + SWO, takes 94 % of it), see
"Results". The RTL is still written against the iCE40 primitives;
[`port/xc6s`](port/xc6s/README.md) maps them to the Spartan-6 and holds its build flow.

## Structure

| File | Block |
|---|---|
| `rtl/archet_top.v` | Top: ports (pins in [`hardware/fpga-io-xc6s.csv`](../../hardware/fpga-io-xc6s.csv)), PLL, clocks, wiring, output gating by the arming, target port pins. `NM`, `NR` and `NO_<block>` defines size or remove blocks (capacity measurements) |
| `rtl/qspi_slave.v` | Quad DTR slave on OCTOSPI2: opcodes, register CDC handshake, downlink stream bytes, block reads; READ_ID_SDR for the first contact |
| `rtl/uplink.v` | Block former: stream choice, 16-byte header, two block buffers (EBR, written 16-bit by the system clock, read 8-bit by the QSPI clock), IRQ |
| `rtl/spram_fifo.v` | 16-bit FIFO in one or two SPRAM blocks, reserved header slots for the SWO packer |
| `rtl/swd_engine.v` | SWD / JTAG / cJTAG OScan1 engine: command queue, WAIT retries, parity, blocks, sequences, scans, escapes, pins, delays, markers; SWCLK by DDR output, SWDIO and TDO (its own pin) sampled by DDR inputs with an adjustable delay |
| `rtl/swo_path.v` | SWO: DDR sampling at 275 MS/s, deserialiser, UART receiver (`../swo/swo_rx.v`), Manchester, run lengths for baud rate detection, CDC FIFO; packer of timestamped records |
| `rtl/uart.v` | Target UART bridge, fractional baud rate |
| `rtl/rawio.v` | 64 sources in 4 banks of 16 (32 shield IOs, 16 Pmod IOs, services and listened lines): event timestamps to half a system cycle (20 ns), one record per changed bank; rules (trigger, delay, action); shield, Pmod and handler outputs, Pmod supply, safe state; measurement units (count, period, high time) only with `NM` > 0. `evt_stage`: staging FIFO of the event entries, expanded into 32-bit records |
| `rtl/regs.v` | Register file, time base, PPS and SYNC_IN capture, watchdog, arming (cleared asynchronously by a lost PLL lock), release of the target port |
| `rtl/lib.v` | Synchronisers, Gray code, asynchronous and synchronous FIFOs |
| `sim/` | Test benches, target models, OCTOSPI model, `run.py`, `regress.py`, `sweep_swd.py` (sample delay windows) |
| `port/xc6s/` | Spartan-6 target: primitive mapping, UCF generated from the IO list (`gen_ucf.py`, timing in `timing.ucf`), yosys + ISE build, ISE image |
| `port/ecp5/` | ECP5 study (LFE5U-25F, `ECP5` define): IO cells with their measured latencies and simulation models, open build flow, provisional pinout; [README](port/ecp5/README.md) |
| `rtl/fmc_slave.v` | ECP5: FMC slave (synchronous multiplexed PSRAM mode, 16 bits, NWAIT): ring, downlink streams, registers, link registers |
| `rtl/upstream.v` | ECP5: uplink blocks into chunks (compressed or raw), segments, ring in block RAM, IRQ |
| `rtl/lzss_enc.v` | ECP5: LZSS compressor, heatshrink format, one byte per cycle (model: `sim/lzss_model.py`) |
| `rtl/svc.v`, `rtl/i2c_master.v` | ECP5: shield services (UART, I2C, second SWD port, reset, presence), LED_STATUS and buzzer PWM, LED_PASS, GO |
| `rtl/scope_cap.v`, `rtl/la_cap.v` | ECP5: captures on the shield IOs, oscilloscope (dual 8-bit ADC, 100 MS/s) or logic analyser (16 channels, 137.5 MS/s) |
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
| `tb_link` | OCTOSPI model (quad DTR, 4 ns of clock routing, DLYB sampling) → IO cells → slave: 200 register write/read pairs, 20 downlink bursts (8 kB), 114 uplink blocks from four streams under random traffic (content, order, sequence numbers), empty read, block timeout and flush. Register reads pass from 10 dummy cycles at 50 MHz: 13 are specified. READ_ID_SDR at 25 and 10 MHz, every nibble stable from 3 ns before to 1.5 ns after the MCU's sampling edge (DS13313 table 76), before the DTR traffic |
| `tb_swd` | Engine against a DP + MEM-AP target (posted AP reads) behind translators and cable (5 ns each way, target 5 ns): line reset, IDCODE, 64-word block write and read, WAIT retried and exhausted, skipped commands, FAULT, parity error, no answer, recovery, pins, delay, marker. JTAG TAP (IDCODE, 32-bit and 41-bit DMI-shaped scans, per-bit TMS) with TDO on its own pin, at 50 MHz; the same TAP behind a cJTAG adapter (escape, activation packet, OScan1) |
| `tb_swo` | 275 MS/s pin model; UART at 10 and 50 MBd with ±3 % offset (3,000 bytes, timestamps within 63 ns of the line); Manchester at 2, 10, 13.75 and 20 Mbit/s in packets of 1–8 bytes; run lengths: the firmware estimate is within 0.05 % at 2 to 62.5 MBd |
| `tb_uart` | 115.2 kbaud to 10 Mbaud, TX and RX, RX with ±2 % offset |
| `tb_rawio` | 404 edges one at a time on the 60 sources: bank, levels and timestamp of every record (within one 10 ns step); three banks changing at the same instant (three records, same time, dt 0 after the first); two banks in the two halves of one cycle; gaps of 400 µs and 2.5 ms (timers, here every 1 ms instead of 10.7 s); input registers and status bits; units: 20 pulses of 301.3 ns every 1 µs counted and measured; rule with a 1 µs delay: 1,110.1–1,129.5 ns pin to pin over 40 trials (19 ns jitter); chained and software rules; rules triggered by the target nRST read back and by a handler input; safe state (shield, Pmod and handler outputs off, Pmod supply kept); overflow, then a sync record and the following edges timed right |
| `tb_top` | Integrated gateware: READ_ID_SDR with FPGA_REFCLK stopped; safe state at power-up (every output off, Pmod supply off, target port released); outputs written while disarmed stay off, then arming drives the 32 shield IOs, the Pmod IOs and the handler outputs; target port taken; an SWD queue (line reset, IDCODE, 200-word block write then read back, marker), SWO at 50 MBd back to back, 60 edges on four IOs with a rule, target UART echo, all at once (15 blocks, 211 SWD words, 2,747 SWO bytes, 60 events, 100 UART bytes); LEDs, SYNC_OUT, PPS and SYNC_IN capture; watchdog expiry: every output released, Pmod supply kept, enables cleared; JTAG at 50 MHz through the top (IDCODE, TDO pin); port released and taken back to back, with a check that the FPGA and a translator never drive a line together; PLL lock lost with the reference clock stopped: outputs released without a clock, then disarmed, flagged, enables cleared; arming refused without the lock. With `+stall` and small FIFOs (`-DSPRAM_AW=9`): the MCU stops reading for 1.5 ms while 613 SWD results and 1,200 edges arrive; the engine waits and every result comes out right, events are dropped with the loss flag and a new sync record |

Sample delay windows (half cycles of 10 ns from the start of the bit; 5 ns each way
through translators and cable, target clock-to-out 5 ns): SWD 1–2 at 50 MHz, 0–3 at
25 MHz, 0–5 at 12.5 MHz; cJTAG 2 at 50 MHz, 2–4 at 25 MHz; JTAG (TDO on its own pin) 2–3
at 50 MHz, 2–5 at 25 MHz. JTAG at 50 MHz keeps a two-step window from 2 to 10 ns each way
and 2 to 10 ns of target clock-to-out (`python sim/sweep_swd.py --mode jtag --div 1
--tco 10`). SWD block reads at 50 MHz: 62.5 cycles per word, 3.2 MB/s.

## Results

### Spartan-6 XC6SLX9-2TQG144 (yosys 0.71, ISE 14.7, 4 rules, no measurement unit)

| Resource | Used | Available | |
|---|---|---|---|
| Slice LUTs | 5,148 (worst seed) | 5,720 | 90 % |
| Slice registers | 3,876 | 11,440 | 33 % |
| Occupied slices | 1,425 | 1,430 | 99 % |
| Block RAM | 26 RAMB16 + 7 RAMB8 (half blocks) | 32 blocks | |
| IOs | 89 | 102 | |

Before the 32 IOs, Pmod, handler and separate TDO (2026-12-09, 39 IOs): 4,191–4,223 LUTs
(73 %), 96–97 % of the slices. The slices are now 99 % occupied: little logic can be added.
With `map -lc auto` (not used by the build): 4,858–4,875 LUTs (84–85 %), 97–98 % of the
slices, same timing results.

Timing over three seeds (map cost tables), setup and hold, internal clocks all met:

| Clock | Target | Achieved (worst seed) |
|---|---|---|
| `qspi_clk` | 50 MHz | 62.9 MHz (64.0 and 77.7 on the two other seeds) |
| `clk` | 25 MHz | 58.8 MHz |
| `clk_e` | 50 MHz | 80.8 MHz |
| `clk_r` | 68.75 MHz | 119.0 MHz |
| `clk_s` | 137.5 MHz | 163.7 MHz |

QSPI link I/O at 50 MHz (`timing.ucf`, DS13313 table 77). The DDR registers of the data
pins are clocked by two BUFIO2 (C0 rising, C1 inverted), each edge constrained on its own
(see the comments of `timing.ucf`):

- input: met on both edges; the pins need 0.34 ns of setup and 1.36 ns of hold, the MCU
  gives 3 and 4.5 ns;
- output: clock to pad 3.0 ns (fast corner) to 8.0 ns (slow corner) after each edge,
  constrained to 8.4 ns. The MCU reads at 50 MHz with its delay block, which places the
  sampling point: the requirement is the data window, 10 + 3.0 − 8.0 = 4.95 ns for the
  4.5 ns of setup and hold, checked by `build_xc6s.py` from both corners (UCF bounds only
  the maximum). At 25 MHz, the firmware default, the window is 14.95 ns.

The SPRAM blocks of the stream FIFOs are made of block RAM: 4 k words each for the SWD
results and the events (16 k on the iCE40), 2 x 8 k words for SWO (`SWO_AW` = 13; depths in
[`docs/protocol.md`](../../docs/protocol.md)). The event staging FIFO takes 3 RAMB8 (99-bit
entries). About 2.5 block RAMs are left.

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

- SWD and JTAG sample delay granularity is 10 ns (half an engine cycle).
- RTCK is a declared input with no logic (adaptive clocking possible later).
- An event record dates a bank that changed only in the second half of a cycle to the
  first half when another bank changed in the first half (20 ns early).
- Raw IO timestamps, PPS and SYNC_IN captures have a 20 ns step; the target UART tops
  out at 6.25 Mbaud.
- Manchester half bit ≥ 6 samples (≤ 22.9 Mbit/s); tested up to 20 Mbit/s.
- The OScan1 handover from target (TDO slot) to probe (nTDI slot) has no margin: both
  switch on the same TCKC falling edge.
- The Manchester format (idle low, start bit 1, a 1 is high then low) and the cJTAG
  activation packet follow a reading of the specifications and are checked only against
  the models of these benches: to verify on real targets.
- No bench runs the Spartan-6 netlist or its primitive mapping (`port/xc6s/cells.v`):
  simulation covers the RTL with the iCE40 cell models, ISE covers timing. The mapping,
  the DDR IO cells in particular, is to verify on hardware.
