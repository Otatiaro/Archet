# Archet — MCU ↔ FPGA protocol

Status: **draft**, as implemented by the gateware that passes its test benches and is
placed and routed for the Spartan-6 ([`fpga/gateware`](../fpga/gateware/README.md)). This
is the link between the STM32H723 firmware and the FPGA gateware over OCTOSPI2 in quad DTR.
The ECP5 board (FMC link, uplink ring with compression, shield services, captures) is
described in [ECP5 board](#ecp5-board-fmc-link-services-captures) at the end: the
registers and streams above stay the same there.

Time base: the system clock of the gateware is 25 MHz. A **cycle** is 40 ns and a **half
cycle** 20 ns everywhere below, except in the SWD engine, which runs at 50 MHz (`SWD_CLK`,
sample delay in 10 ns steps). The host protocol (Maestro)
sits above the firmware; it carries the same streams (SWD results, SWO, events, UART)
but its framing is not defined here.

## Transport

Quad DTR on OCTOSPI2: clock mode 0, every phase on 4 lines, one byte per clock cycle,
high nibble on the rising edge. No DQS (erratum ES0491 §2.8.8): the MCU samples read
data with its DLYB delay block. **Clock: 25 MHz by default; 50 MHz only once the DLYB is
tuned.**

Timing, placed and routed (ISE, 3 seeds; MCU figures from DS13313 table 77):

- MCU → FPGA: met at 50 MHz on both edges (the data pins need 0.34 ns of setup and 1.23 ns
  of hold; the MCU gives 3.0 and 4.5 ns).
- FPGA → MCU: the DDR output registers are clocked by two BUFIO2 (rising and falling edge
  of the QSPI clock); a nibble reaches the pins 3.0 ns (fast corner) to 8.0 ns (slow
  corner) after its clock edge. The data window is half a period + 3.0 − 8.0 ns: 14.95 ns
  at 25 MHz, **4.95 ns at 50 MHz** for the 4.5 ns of setup and hold the MCU needs
  (3.0 + 1.5 ns, given with the delay block bypassed; DLYB step 28–41 ps, table 79). At
  50 MHz only 0.45 ns are left between the corners: the sampling point must be placed
  in the window by the DLYB, not computed.

**Tuning the DLYB for 50 MHz**, at start-up (and after a temperature or supply change if
reads fail):

1. At 25 MHz, read the ID with `READ_ID_SDR` (below): the link answers.
2. At 50 MHz, quad DTR, sweep the DLYB output phase over all its steps; at each step read
   register `ID` (`READ_REG 0x00`, the DTR read path of every other read) a few times and
   note whether it returns `0x48435241` every time.
3. Keep the middle of the longest run of passing steps. No passing step, or a run too
   short to hold its middle within a few steps: stay at 25 MHz.

`READ_ID_SDR` answers in simple data rate, one nibble per period: its window is not the one
of the DTR reads, so it proves the link but does not tune the sampling point.

A transaction is an opcode byte, an address byte, then data:

| Opcode | Name | Address | Then |
|---|---|---|---|
| `0x57` 'W' | WRITE_REG | register | 4 data bytes, little endian, then **1 pad byte** |
| `0x52` 'R' | READ_REG | register | **13 dummy cycles**, then 4 data bytes from the FPGA |
| `0x53` 'S' | WRITE_STREAM | downlink stream | n data bytes, then **1 pad byte** |
| `0x42` 'B' | READ_BLOCK | 0 | **13 dummy cycles**, then up to 528 bytes: the oldest ready block |

Opcode and address are the two cycles the erratum requires before data (§2.8.5).

**First contact in SDR.** One more transaction reads the ID without DTR and without the
delay block, to bring the link up before the DLYB is tuned:

| Opcode | Name | Then |
|---|---|---|
| `0x9F` | READ_ID_SDR | quad SDR, clock mode 0: opcode in 2 cycles (nibble 9 then F, one per cycle), **2 dummy cycles**, then the ID `0x48435241` in 8 cycles, bytes little endian, high nibble first (`4`, `1`, `5`, `2`, ...) |

No address phase. The FPGA takes the opcode nibbles on the rising edges and drives each
ID nibble from a falling edge to the next one, so that the MCU samples it on the rising
edge in between (OCTOSPI default sampling, `SSHT` = 0; `SSHT` = 1 works too). The
transaction runs on the QSPI clock alone: it answers before FPGA_REFCLK runs and before
the PLL locks. Simulated at 10 and 25 MHz with the setup and hold of DS13313 table 76
(3.0 and 1.5 ns). The quad DTR decoder sees `0x99` or `0x9F` as its opcode byte and ignores
it.

Firmware rules:

- **Pad byte after every write.** The clock stops after the last byte; the FPGA
  registers a byte on the next rising edge, so the last data byte needs one more cycle.
  The pad byte itself is ignored. Exactly one.
- **13 dummy cycles before read data.** A register read crosses to the 25 MHz system
  clock and back, about 200 ns after the address byte; simulation passes from 10 cycles
  at 50 MHz (3 cycles, 60 ns of margin; the regression runs 10).
- **Blocks are released by the read.** A READ_BLOCK that found a block frees it as soon
  as its first data byte is clocked out, whatever the number of bytes read then (reading
  the 16-byte header only discards the block). A read cut during the dummy cycles frees
  nothing.
- **IRQ** (FPGA_IRQ) is a level: high while at least one block is ready. It reflects a
  release within about 160 ns of NCS rising. A READ_BLOCK with no block ready returns zeros
  (sync byte `0x00`): harmless, the firmware skips it. Keep NCS high at least 300 ns
  between transactions (CSHT) or tolerate empty reads.
- One register per WRITE_REG or READ_REG transaction.

## Uplink blocks

The FPGA builds blocks of one stream each, in two block buffers. A stream is sent when
it holds a full payload (512 bytes), when its data waited between one and two block
timeouts (register `BLOCK_TIMEOUT`, µs; one period shared by the streams), or when the
SWD `MARK` command sends the SWD results at once. Priority among ready streams: SWO,
events, SWD results, UART; full payloads first.

Stream FIFOs behind the block buffers, on the Spartan-6: SWD results 4,096 words of 16
bits (2,048 results) plus 256 results in the clock crossing, SWO 16,384 words (32 KB), events
4,096 words (2,048 records) plus 256 entries of staging (an entry gives 1 to 5 records),
UART RX 256 words. When the
firmware does not read fast enough: the SWD engine waits (no result is lost); SWO data
is dropped and a record of type 3 marks the gap (flag [0]); event records are dropped,
then a sync record gives the time again (flag [1]); UART bytes are dropped (flag [2]).

Header, 16 bytes, little endian 16-bit words:

| Bytes | Content |
|---|---|
| 0 | `0xA5` sync (`0x00`: no block was ready) |
| 1 | stream: 0 SWD results, 1 SWO, 2 events, 3 UART RX |
| 2–3 | payload length in bytes (even, 2 to 512) |
| 4 | sequence number of this stream (wraps at 256): a gap means a lost block |
| 5 | flags: [0] SWO data lost, [1] events lost, [2] UART RX lost, [3] SWD engine in error, [4] SWD engine idle, [5] shield disarmed, [6] watchdog expired, [7] SWD command FIFO overflow |
| 6–7 | free bytes in the SWD command FIFO (2048) |
| 8–9 | words waiting in the SWD results stream |
| 10–11 | words waiting in the SWO stream |
| 12–13 | words waiting in the events stream |
| 14–15 | free bytes in the UART TX FIFO (512) |

The payload follows at byte 16. Loss flags are sticky until `CONTROL` bit 0.

## Downlink streams

WRITE_STREAM address 0: SWD commands (FIFO of 2048 bytes); address 1: target UART TX
(512 bytes). The firmware writes no more than the free space announced in the last block
header: no register gives it. Bytes beyond the free space are dropped (flag [7] for SWD
commands, no flag for the UART). Stream addresses 2 and 3 are ignored.

## Registers

32-bit, little endian. Writes to read-only registers are ignored; configuration
registers are write only (the firmware keeps their values).

| Addr | Name | Access | Content |
|---|---|---|---|
| 0x00 | ID | R | `0x48435241` ("ARCH") |
| 0x01 | VERSION | R | `0x00020000` |
| 0x02 | STATUS | R | [7:0] header flags, [8] PLL locked, [9] IRQ, [10] PLL lock lost since the last arming (set at power-up) |
| 0x03 | CONTROL | W | pulses: [0] clear loss flags, [1] SWD clear error, [2] SWD abort (engine reset, command FIFO emptied), [3] discard the SWD results waiting, [4] discard SWO, [5] discard events, [6] discard UART RX |
| 0x04 | TIME_LO | R | system time, 40 ns cycles, bits 31:0; latches TIME_HI |
| 0x05 | TIME_HI | R | bits 47:32 at the last TIME_LO read |
| 0x06 | PPS_TIME | R | half-cycle time (20 ns) of the last PPS rising edge, low 32 bits |
| 0x07 | PPS_COUNT | R | PPS edges, 8 bits |
| 0x08 | SYNC_TIME | R | same for SYNC_IN |
| 0x09 | SYNC_COUNT | R | |
| 0x0A | WDOG_TIMEOUT | W | µs, 1–65535; 0 forbids arming |
| 0x0B | ARM | W / R | write `0x21314D41` ("AM1!") to arm the outputs, anything else disarms; ignored while the PLL is not locked; read: [0] armed, [1] watchdog expired, [2] PLL lock lost (both cleared by arming) |
| 0x0C | WDOG_KICK | W | any value |
| 0x0D | BLOCK_TIMEOUT | W | µs (1–1023; 0 is 1024). Reset: 200 |
| 0x0E | SYNC_OUT | W | [0] level (XOR with the rule output) |
| 0x0F | LEDS | W | [0] LED_LINK, [1] LED_SPARE |
| 0x10 | SWD_CLK | W | SWCLK = 50 MHz / value (≥ 1). Reset: 10 |
| 0x11 | SWD_CFG | W | [4:0] sample delay in 10 ns steps (0–31), [7:6] turnaround − 1, [9:8] mode (0 SWD, 1 JTAG, 2 cJTAG OScan1), [10] data phase after WAIT/FAULT, [23:16] WAIT retries, [29:24] idle cycles after a transfer (0–32). Reset: delay 2, 8 retries, the rest 0 |
| 0x12 | TGT_PINS | W | [0] nRST asserted, [1] IO0 asserted (2N7002, active high) |
| 0x13 | TGT_PORT | W / R | W: [0] 1 drive the target port, 0 release it. R: [0] request, [1] driven (sequence done), [2] released (sequence done). Reset: released |
| 0x18 | SWO_CFG | W | [1:0] mode (0 off, 1 UART, 2 Manchester, 3 run lengths), [2] Manchester polarity, [15:8] record gap (40 ns cycles), [23:16] run lengths to capture |
| 0x19 | SWO_PERIOD | W | UART bit period in samples (275 MS/s), 6 fractional bits |
| 0x1A | SWO_MANCH | W | [11:0] 1.5 half bits, [27:16] 2.5 half bits, in samples |
| 0x1C | UART_DIV | W | bit period in 40 ns cycles, 4 fractional bits (≥ 4.0: 6.25 Mbaud at most; simulated up to 5 Mbaud). Reset: 434 (921.6 kbaud) |
| 0x40–0x7F | raw IO block | | see below |

Arming: the shield drivers (SHIELD_OE_N, open drain, released), the 32 shield IO outputs,
the 16 Pmod IO outputs and the 4 handler outputs are off at power-up, after a disarm,
when the watchdog expires and when the PLL loses its lock. Each of these also clears the
output enables of `SHIELD_OE` and `PMOD_OUT` and the `HANDLER_OUT` bits, disarms the rules
and stops the event capture: the firmware writes them, `EVT_CFG` and the rules again
after arming. Outputs written while disarmed take effect at arming. Arming needs a
non-zero watchdog timeout and a locked PLL.

**PLL lock lost.** The internal clocks come from the PLL, fed by FPGA_REFCLK (MCO2 of the
MCU): with the MCU in reset the clock may stop. A lost lock disarms at once, without a
clock edge: `armed` is cleared asynchronously and gates every output enable after its
register, so SHIELD_OE_N, the shield, Pmod and handler outputs are released even with the
clocks stopped. ARM [2] and STATUS [10] tell the cause; the enables, rules and capture are
cleared once the clock runs again.

**Pmod supply.** `PMOD_CTL` [0] (PMOD_EN) switches +3V3_PMOD and ignores the arming: it
stays on through a disarm, a watchdog expiry and a lost lock. Off at reset (and while
the FPGA is not configured, by a pull-down). The Pmod IO outputs follow the arming.

**Handler outputs.** `HANDLER_OUT` bit set: the FPGA pin sources the optocoupler LED, the
output conducts. Cleared, disarmed or FPGA not configured: pin high-Z, LED off, output
open.

**A rule can only be enabled while the probe is armed**, whatever its target (shield IO,
SYNC_OUT, target nRST or IO0): the enable bit of a RULE CFG written while disarmed is
ignored (STATUS [25] stays 0). With the host silent, nothing acts on its own. Rules do not
drive the Pmod or handler outputs (registers only); every input is a rule source.

**Target port.** The translators of SWCLK / TCK with TDI (U19) and of the UART TX (U21)
drive the target while their direction pin is high. `TGT_PORT` [0] = 0 releases the port:
the FPGA first puts SWCLK, TDI, SWDIO and UART TX in high-Z, then lowers the two
directions 4 cycles (160 ns) later; the translators then drive the FPGA side and leave the
target lines free. `TGT_PORT` [0] = 1 takes it back in the reverse order: directions
first, FPGA outputs 4 cycles later. No cycle has the FPGA and a translator driving the
same line. The SWDIO direction follows the engine but stays towards the FPGA while the
port is released. Reset state: released, as the 1 kΩ pull-downs of the direction pins
(R188, R189, R44) hold it while the FPGA is not configured. **The firmware takes the
port before any SWD, JTAG or UART traffic.**

### Sources

64 sources in four banks of 16, all sampled by DDR input registers (20 ns timestamps).
Source number = 16 × bank + bit:

| Bank | Bits 0–15 |
|---|---|
| 0 | shield IO 0–15 |
| 1 | shield IO 16–31 |
| 2 | Pmod A 0–7 (bits 0–7), Pmod B 0–7 (bits 8–15) |
| 3 | 0 SYNC_IN, 1 PPS, 2 HANDLER_IN0, 3 HANDLER_IN1, 4 TGT_NRST_IN (target nRST read back), 5 TGT_DETECT_N, 6 FIELD_RX, 7 FIELD_TX, 8 RS485_DE, 9 SHIELD_UART_TX, 10 SHIELD_UART_RX, 11 PMOD_FLT_N; 12–15 reserved, read 0 |

Levels are those of the pins: the handler inputs, TGT_DETECT_N and PMOD_FLT_N are active
low; TGT_NRST_IN reads 0 while the target is held in reset or unpowered.

### Raw IO block (0x40 + local address)

| Local | Name | Content |
|---|---|---|
| 0x00 | SHIELD_OUT | [31:0] levels of the shield IOs 0–31 (R/W) |
| 0x01 | SHIELD_OE | [31:0] output enables of the shield IOs (R/W), effective while armed |
| 0x02 | EVT_CFG | [16] capture enable (R/W); other bits reserved, write 0 |
| 0x03 | PMOD_OUT | [7:0] Pmod A levels, [15:8] Pmod B levels, [23:16] A output enables, [31:24] B output enables (R/W), effective while armed |
| 0x04 + 4k | UNIT k CFG | **Measurement units are not built by default** (`NM` = 0). When built: W: [5:0] source (0–63), [7:6] counted edges (1 rising, 2 falling, 3 both), [8] enable (0 → 1 clears) |
| 0x05 + 4k | UNIT k COUNT | R: edges counted |
| 0x06 + 4k | UNIT k PERIOD | R: rising to rising, half cycles |
| 0x07 + 4k | UNIT k HIGH | R: rising to falling, half cycles |
| 0x20 + 4r | RULE r CFG | W: [5:0] source (0–59, 60 software, 61 previous rule's action; 62, 63 never), [7:6] edge (bit 6 rising, bit 7 falling), [8] enable (needs the probe armed), [9] repeat, [15:10] target (0–31 shield IO, 32 SYNC_OUT, 33 target nRST, 34 target IO0; others: no action), [17:16] action (0 low, 1 high, 2 toggle, 3 release), [18] delay in µs |
| 0x21 + 4r | RULE r DELAY | W: 24 bits; the action comes DELAY + 1 steps after the trigger; a step is a 40 ns cycle, or 1 µs with CFG [18]. Four rules (r = 0–3); writing CFG clears STATUS |
| 0x22 + 4r | RULE r STATUS | R: [7:0] fired (wraps), [19:16] missed (triggers while counting, saturates at 15), [24] counting, [25] armed |
| 0x30 | RULE_FIRE | W: software trigger, one bit per rule |
| 0x31 | EVT_MASK_LO | capture mask, sources 0–31 (R/W) |
| 0x32 | EVT_MASK_HI | capture mask, sources 32–63 (R/W) |
| 0x33 | IN_LO | R: levels of sources 0–31 |
| 0x34 | IN_HI | R: levels of sources 32–63 |
| 0x35 | HANDLER_OUT | [3:0] handler outputs, 1 = conducting (R/W), effective while armed |
| 0x36 | PMOD_CTL | [0] PMOD_EN, +3V3_PMOD on (R/W), outside the arming. Reset: 0 |
| 0x37 | IO_STATUS | R: [0] PMOD_FLT_N (0: Pmod supply in current limit or thermal fault), [1] TGT_DETECT_N (0: target seated), [2] target nRST read back (TGT_NRST_IN) |

A rule's nRST and IO0 actions: action 1 asserts the line, any other releases it.

## SWD stream

### Commands (downlink stream 0)

32-bit little-endian words. Header word: `[7:0]` opcode, `[15:8]` p8, `[31:16]` n16.

| Opcode | Command | Arguments | Results |
|---|---|---|---|
| 0x00 | NOP | | |
| 0x01 | SWD_XFER | p8[3:0] = {A3, A2, RnW, APnDP}; n16 transfers; writes: n16 data words follow | reads: n16 data words; then one status word |
| 0x02 | SEQ_OUT | n16 bits on SWDIO/TMS, LSB first; ⌈n16/32⌉ data words | |
| 0x03 | SEQ_IN | n16 bits captured with SWDIO released | ⌈n16/32⌉ words (last one right aligned) |
| 0x04 | ESCAPE | n16 SWDIO toggles with SWCLK high (cJTAG escapes) | |
| 0x10 | JTAG_SEQ | n16 TCK cycles; p8 [0] capture TDO, [1] TMS words given, [2] TMS value otherwise; per 32 bits: (TMS word,) TDI word | ⌈n16/32⌉ TDO words if captured |
| 0x11 | JTAG_SCAN | from and back to Run-Test/Idle; p8 [0] capture, [1] IR (else DR); n16 bits; TDI words | TDO words if captured |
| 0x20 | PINS | p8 [0] nRST, [1] IO0, [2] set nRST, [3] set IO0 | |
| 0x21 | DELAY | {p8, n16} µs | |
| 0x3F | MARK | n16 = tag | `{tag, 7'd0, error, 0x3F}`, and the SWD stream is flushed |

SWD_XFER status word: `[2:0]` last ACK (1 OK, 2 WAIT, 4 FAULT, 7 no answer), `[3]`
parity error, `[4]` error, `[5]` skipped, `[31:16]` transfers completed. WAIT is
retried up to `SWD_CFG` retries. After an error (FAULT, retries exhausted, no answer,
parity) the engine is in error: every following command is consumed and skipped,
producing the same number of result words (zeros) with the skipped bit, until
`CONTROL` bit 1 (`MARK` is not skipped). A failed read still produces its data word
(zero, or the word as received on a parity error), so the results of a queue always have
a known size. An unknown opcode is a NOP. AP reads are posted by the target: the firmware
appends a DP RDBUFF read.

In JTAG mode TMS is on SWDIO, TDI on its pin and TDO on its own pin (TGT_TDO, the same
net as SWO on a second FPGA pin), sampled by a DDR input register of the engine clock
with the sample delay of `SWD_CFG`, as SWDIO in SWD. TDO changes on the falling edge that
starts a bit: the right delay is the round trip (translators, cable, target clock-to-out)
rounded up to 10 ns. JTAG runs up to 50 MHz (`SWD_CLK` = 1): simulated with 2 to 10 ns
each way and a target clock-to-out of 2 to 10 ns, a delay window of two steps (20 ns)
every time, for example 2–3 with 5 ns each way and 5 ns clock-to-out (`sim/sweep_swd.py`).
The firmware finds the window by scanning the delay with IDCODE, as for SWD. In OScan1 mode
(cJTAG) every TCK is three TCKC cycles (nTDI, TMS, TDO); the firmware first sends the
selection escape (ESCAPE 7) and the activation packet (SEQ_OUT 12 bits).

## SWO stream

Records of 16-bit words: `w0 = time[15:0]`, `w1 = {type[1:0], n − 1 [4:0], time[24:16]}`,
then the payload. `time` is the system time (40 ns) of the first entry, 25 bits; the
full time is the latest value at or before the block's arrival (records are less than
1.34 s old).

| Type | Payload |
|---|---|
| 0 | n SWO bytes (1–32), two per word, little endian, odd n padded |
| 1 | n run lengths (mode 3): `{level, samples[12:0]}`, for baud rate detection by the firmware (iterate: bits = round(run / period), period = sum / bits) |
| 2 | Manchester packet ended on a partial byte, n − 1 = bits; no payload |
| 3 | SWO data lost before this record; no payload |

## Events stream

32-bit records (two 16-bit words, low first), times in half cycles (20 ns). Bits 31:29
give the type:

| Bits 31:29 | Record | Content |
|---|---|---|
| `0bb` | event | `{0, bank[1:0], dt[12:0], levels[15:0]}`: masked sources of bank `bank` changed; `levels` are the 16 levels of that bank (masked or not) at the end of the cycle; `dt` since the previous record |
| `100` | timer | `{100, dt[28:0]}`: time advanced by dt with no record; no levels |
| `101` | sync | header `{101, 13'd0, t[47:32]}`, then 3 words: `t[31:0]`, `{levels of bank 1, bank 0}`, `{levels of bank 3, bank 2}` (4 records in all): absolute time and the levels of the 64 sources |
| `110`, `111` | | reserved, not sent |

Decoding: keep a time t; a sync sets it and gives every level; a timer adds its dt; an
event adds its dt, then replaces the levels of its bank. The 3 words after a sync header
are not records.

- **Several banks in one cycle**: one event record per changed bank, in ascending bank
  order; the first carries dt, the following ones dt = 0. Their time is that of the first
  half cycle in which any masked source changed (a bank that changed only in the second
  half is then dated 20 ns early; within a bank, as with one record per cycle, the
  levels are those at the end of the cycle).
- **Long gaps**: an event whose dt does not fit 13 bits (more than 8,191 half cycles,
  163.8 µs) is preceded by a timer that carries the whole dt, and itself has dt = 0. With
  no change at all, a timer is sent before dt reaches 2^29 − 16 half cycles: the longest
  timer is 2^29 − 1 half cycles, 10.74 s; with no source changing, one record every
  10.7 s.
- **Sync**: first records after the capture starts, and after records were lost (the
  staging FIFO was full: header flag [1]).

The capture writes at most one entry per cycle into a staging FIFO of 256 entries (block
RAM); each entry becomes 1 to 5 records on its way to the stream.

## UART stream

16-bit words `{flags, byte}`: flags [0] framing error, [1] break.

## ECP5 board: FMC link, services, captures

Status: **study** (area and timing measured, benches green; no hardware). Gateware:
`archet_top` built with `ECP5` ([`port/ecp5`](../fpga/gateware/port/ecp5/README.md)).

### FMC link

FMC of the STM32H723, bank in synchronous multiplexed PSRAM mode, 16 bits: MTYP PSRAM,
MUXEN, MWID 16, BURSTEN and CBURSTRW, WAITEN with WAITCFG = 0 (NWAIT one cycle before the
wait state), WAITPOL low, CCLKEN (FMC_CLK continuous), **DATLAT = 4** (first data beat 6
FMC_CLK edges after the address edge). FMC_CLK 50 or 66.7 MHz; 100 MHz needs the FMC_CLK
through a PLL of the FPGA (`FMC_PLL`). NWAIT is driven on the rising edge. Pins: AD[15:0],
CLK, NE, NL (NADV), NOE, NWE, NWAIT (22). Gateware: `rtl/fmc_slave.v`.

Half-word address A (MCU byte address = bank base + 2 × A):

| A[15:14] | Window | Access |
|---|---|---|
| 00 | uplink ring, word A mod ring size | read, fixed latency |
| 01 | downlink streams: A[12:11] stream (0 SWD commands, 1 target UART TX, 2 shield UART TX, 3 second SWD port), A[10] = 1 one byte (low byte), else two bytes, low byte first | write |
| 10 | registers of this document: register A[8:1], A[0] = 0 low half, 1 high half | read (NWAIT while the register crosses to the system clock), write (the high half commits) |
| 11 | link registers (FMC clock): A[2:0] 0-1 LINK_ID (`ARCH`), 2-3 WR_PTR, 4-5 RD_PTR | read; RD_PTR write |

- Registers are read and written as 32 bits (two half-words, low first). A register read
  waits on NWAIT ~0.3 µs; the two spurious reads at the end of every synchronous burst
  (erratum ES0491 2.7.1) have no effect anywhere.
- Writes to a downlink stream wait on NWAIT while its FIFO is nearly full (bounded: the
  FIFO drains at the stream's rate).
- The link registers need no other clock: LINK_ID is the first contact.

### Uplink ring

The uplink blocks of [Uplink blocks](#uplink-blocks) no longer go to the MCU one by one:
they are cut into **chunks** of at most 16 KB, compressed or not (LINK_CFG [0]), and
written as **segments** into a ring of 8 k half-words in the FPGA, which the MCU reads.

- Segment: a header half-word, then its data, low byte first, an odd count padded:
  header [15] raw (not compressed), [14] last segment of its chunk, [10:0] data bytes
  (at most 1024).
- Compressed chunk: the concatenated data of its segments is a **heatshrink** stream,
  window 2^10, lookahead 2^5 (standard decoder; the compressor restarts at each chunk).
  Raw chunk: the blocks as they are.
- A chunk ends before it would exceed 16 KB, and when no block comes for 20 µs (a slow
  stream is not held back).
- WR_PTR (byte pointer, even) moves past a segment once it is complete; the MCU reads from
  RD_PTR to WR_PTR (bursts of up to 128 bytes, the ring wraps), then writes RD_PTR.
  FPGA_IRQ is high while WR_PTR ≠ RD_PTR.
- The ring holds back the uplink when it is full (nothing is lost, the streams wait as
  they do for a slow block reader).

### Shield services (0x20-0x2F)

| Address | Name | Description |
|---|---|---|
| 0x20 | LINK_CFG | [0] compress the uplink |
| 0x21, 0x22 | UP_IN, UP_OUT | R: block bytes taken by the uplink, bytes written into the ring |
| 0x24 | SUART_DIV | shield UART bit period, as UART_DIV |
| 0x25 | SUART_RX | R, pops: [7:0] byte, [8] valid, [9] framing error, [10] overflow |
| 0x26 | I2C_CMD | W: [7:0] data, [10:8] 1 START, 2 STOP, 3 WRITE, 4 READ; [11] NACK after a READ |
| 0x27 | I2C_STAT | R: [0] busy, [1] ACK, [15:8] byte read |
| 0x28 | I2C_QDIV | quarter of the SCL period, system cycles |
| 0x29 | LED_PWM | [7:0] LED_STATUS duty |
| 0x2A | BUZZER | [15:0] half period in µs, 0 off |
| 0x2B | UI | [0] LED_PASS, [1] shield reset; R: [8] GO, [9] PRESENT_N |
| 0x2C, 0x2D | SWD2_DIV, SWD2_CFG | second SWD port (shield MCU), as SWD_DIV, SWD_CFG |
| 0x2E | SWD2_RES | R, pops: result word of the second port (commands: downlink stream 3) |
| 0x2F | SWD2_STAT | R: [8:0] result words, [9] idle, [10] error |

The shield outputs (UART TX, I2C, second SWD port, reset) are released while the probe
is disarmed, as the shield IOs.

### Captures (0x30-0x3F, uplink stream 4)

One capture per build: oscilloscope (`CAP_SCOPE`) or logic analyser (`CAP_LA`), on the
first shield IOs. Read out through uplink stream 4 (priority after stream 3).

- Oscilloscope (`rtl/scope_cap.v`): dual 8-bit ADC (AD9288 class) at 100 MS/s on shield
  IO0-15 (A, B), ENCODE on IO16; 0x30 SCOPE_CTL (W: [0] arm, [1] force, [2] decimated
  stream, [3] channel B, [4] falling), 0x31 level, 0x32 pre-trigger samples, 0x33 samples
  per window, 0x34 status. After a trigger: 4,096 samples `{B, A}` (41 µs); stream: per
  window `{max A, min A}`, `{max B, min B}`.
- Logic analyser (`rtl/la_cap.v`): 16 channels on shield IO0-15 at 137.5 MS/s; records
  `{type[1:0], samples since the previous[13:0], levels[15:0]}` (type 0 change, 1 timer
  after 16,383 samples without one, 2 trigger); 0x38 LA_CTL (W: [0] arm, [1] force),
  0x39 pattern mask, 0x3A pattern, 0x3B edge mask, 0x3C pre-trigger records, 0x3D status.
  After a trigger: 2,048 records, low half first.
