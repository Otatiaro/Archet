# Archet gateware (ECP5 LFE5U-25F-6TG144)

Every function of the FPGA of [`docs/architecture.md`](../../docs/architecture.md), written
and tested in simulation and integrated into one top. The MCU ↔ FPGA protocol is in
[`docs/protocol.md`](../../docs/protocol.md).

**Status (2026-12-11): the target FPGA is the ECP5 LFE5U-25F in TQFP-144, with a 16-bit FMC
link to the MCU.** Capacity and timing on the open toolchain, and the provisional pinout,
are in [`port/ecp5`](port/ecp5/README.md); the board schematic still has to move to the
ECP5. The RTL is written against the iCE40 primitives (SB_IO, SPRAM), simulated with the
yosys iCE40 models; `port/ecp5/cells.v` maps them to the ECP5.

History: the design started on the iCE40UP5K (too small: the probe core alone, link + SWD
+ SWO, took 94 % of it), then went to the Spartan-6 XC6SLX9 (full at 99 % of the slices).
Without the `ECP5` define the top is still the QSPI link variant of those two boards. The
Spartan-6 port, its ISE flow and results, and the iCE40 build are at the git tag
`xc6s-port`.

## Structure

| File | Block |
|---|---|
| `rtl/archet_top.v` | Top: ports (ECP5 pins in `port/ecp5/archet.lpf`), PLL, clocks, wiring, output gating by the arming, target port pins. `NM`, `NR` and `NO_<block>` defines size or remove blocks (capacity measurements) |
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
| `port/ecp5/` | ECP5 target (LFE5U-25F, `ECP5` define): IO cells with their measured latencies and simulation models, open build flow, provisional pinout; [README](port/ecp5/README.md) |
| `rtl/fmc_slave.v` | ECP5: FMC slave (synchronous multiplexed PSRAM mode, 16 bits, NWAIT): ring, downlink streams, registers, link registers |
| `rtl/upstream.v` | ECP5: uplink blocks into chunks (compressed or raw), segments, ring in block RAM, IRQ |
| `rtl/lzss_enc.v` | ECP5: LZSS compressor, heatshrink format, one byte per cycle (model: `sim/lzss_model.py`) |
| `rtl/svc.v`, `rtl/i2c_master.v` | ECP5: shield services (UART, I2C, second SWD port, reset, presence), LED_STATUS and buzzer PWM, LED_PASS, GO |
| `rtl/scope_cap.v`, `rtl/la_cap.v` | ECP5: captures on the shield IOs, oscilloscope (dual 8-bit ADC, 100 MS/s) or logic analyser (16 channels, 137.5 MS/s) |

## Clocks

| Clock | Frequency | Logic |
|---|---|---|
| `clk_e` | 50 MHz | SWD / JTAG engine: SWCLK up to 50 MHz by the DDR output register of its pin |
| `clk` | 25 MHz | System: registers, time base, uplink, FIFOs, raw IOs, UART, SWO packer |
| `clk_s` | 137.5 MHz | SWO sampling on both edges: 275 MS/s |
| `clk_r` | 68.75 MHz | SWO decoders |
| `qspi_clk` | ≤ 50 MHz | QSPI front end; from the MCU, runs only during transactions |

On the ECP5 the PLL makes the four internal clocks from FPGA_REFCLK (50 MHz, MCO2 of the
MCU; VCO 550 MHz), phase aligned (fabric dividers, as on the iCE40, skewed the divided
clock and failed hold on the crossings). Engine ↔ system is a timed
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

Area and timing of the ECP5 builds (five designs, three seeds each, FMC timing at the
pins): [`port/ecp5/README.md`](port/ecp5/README.md). The Spartan-6 (ISE) and iCE40
(nextpnr) results that led to the ECP5 are in this README at the git tag `xc6s-port`.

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
- No bench runs the ECP5 netlist: the benches run the RTL with the iCE40 cell models, and
  some of them through the ECP5 IO cells (`--ecp5`, models in `port/ecp5/sim_prims.v` with
  the measured latencies). The IO cells are to verify on hardware.
