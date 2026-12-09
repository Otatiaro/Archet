# Archet — MCU ↔ FPGA protocol

Status: **draft**, as implemented by the gateware that passes its test benches and is
placed and routed for the Spartan-6 ([`fpga/gateware`](../fpga/gateware/README.md)). This
is the link between the STM32H723 firmware and the FPGA gateware over OCTOSPI2 in quad DTR.

Time base: the system clock of the gateware is 25 MHz. A **cycle** is 40 ns and a **half
cycle** 20 ns everywhere below, except in the SWD engine, which runs at 50 MHz (`SWD_CLK`,
sample delay in 10 ns steps). The host protocol (Maestro)
sits above the firmware; it carries the same streams (SWD results, SWO, events, UART)
but its framing is not defined here.

## Transport

Quad DTR on OCTOSPI2: clock mode 0, every phase on 4 lines, one byte per clock cycle,
high nibble on the rising edge. No DQS (erratum ES0491 §2.8.8): the MCU samples read
data with its DLYB delay block. Clock up to 50 MHz.

A transaction is an opcode byte, an address byte, then data:

| Opcode | Name | Address | Then |
|---|---|---|---|
| `0x57` 'W' | WRITE_REG | register | 4 data bytes, little endian, then **1 pad byte** |
| `0x52` 'R' | READ_REG | register | **13 dummy cycles**, then 4 data bytes from the FPGA |
| `0x53` 'S' | WRITE_STREAM | downlink stream | n data bytes, then **1 pad byte** |
| `0x42` 'B' | READ_BLOCK | 0 | **13 dummy cycles**, then up to 528 bytes: the oldest ready block |

Opcode and address are the two cycles the erratum requires before data (§2.8.5).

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
4,096 words (2,048 records) plus 256 records of staging, UART RX 256 words. When the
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
| 0x01 | VERSION | R | `0x00010000` |
| 0x02 | STATUS | R | [7:0] header flags, [8] PLL locked, [9] IRQ |
| 0x03 | CONTROL | W | pulses: [0] clear loss flags, [1] SWD clear error, [2] SWD abort (engine reset, command FIFO emptied), [3] discard the SWD results waiting, [4] discard SWO, [5] discard events, [6] discard UART RX |
| 0x04 | TIME_LO | R | system time, 40 ns cycles, bits 31:0; latches TIME_HI |
| 0x05 | TIME_HI | R | bits 47:32 at the last TIME_LO read |
| 0x06 | PPS_TIME | R | half-cycle time (20 ns) of the last PPS rising edge, low 32 bits |
| 0x07 | PPS_COUNT | R | PPS edges, 8 bits |
| 0x08 | SYNC_TIME | R | same for SYNC_IN |
| 0x09 | SYNC_COUNT | R | |
| 0x0A | WDOG_TIMEOUT | W | µs, 1–65535; 0 forbids arming |
| 0x0B | ARM | W / R | write `0x21314D41` ("AM1!") to arm the shield outputs, anything else disarms; read: [0] armed, [1] watchdog expired |
| 0x0C | WDOG_KICK | W | any value |
| 0x0D | BLOCK_TIMEOUT | W | µs (1–1023; 0 is 1024). Reset: 200 |
| 0x0E | SYNC_OUT | W | [0] level (XOR with the rule output) |
| 0x0F | LEDS | W | [0] LED_LINK, [1] LED_SPARE |
| 0x10 | SWD_CLK | W | SWCLK = 50 MHz / value (≥ 1). Reset: 10 |
| 0x11 | SWD_CFG | W | [4:0] sample delay in 10 ns steps (0–31), [7:6] turnaround − 1, [9:8] mode (0 SWD, 1 JTAG, 2 cJTAG OScan1), [10] data phase after WAIT/FAULT, [23:16] WAIT retries, [29:24] idle cycles after a transfer (0–32). Reset: delay 2, 8 retries, the rest 0 |
| 0x12 | TGT_PINS | W | [0] nRST asserted, [1] IO0 asserted (2N7002, active high) |
| 0x18 | SWO_CFG | W | [1:0] mode (0 off, 1 UART, 2 Manchester, 3 run lengths), [2] Manchester polarity, [15:8] record gap (40 ns cycles), [23:16] run lengths to capture |
| 0x19 | SWO_PERIOD | W | UART bit period in samples (275 MS/s), 6 fractional bits |
| 0x1A | SWO_MANCH | W | [11:0] 1.5 half bits, [27:16] 2.5 half bits, in samples |
| 0x1C | UART_DIV | W | bit period in 40 ns cycles, 4 fractional bits (≥ 4.0: 6.25 Mbaud at most; simulated up to 5 Mbaud). Reset: 434 (921.6 kbaud) |
| 0x40–0x7F | raw IO block | | see below |

Shield arming: the shield drivers (SHIELD_OE_N, open drain, released) and the
raw IO outputs are off at power-up, after a disarm and when the watchdog expires. Each of
these also clears the output enables of `IO_OUT`, disarms the rules and stops the event
capture: the firmware writes `IO_OUT`, `EVT_CFG` and the rules again after arming. Arming
needs a non-zero watchdog timeout.

**A rule can only be enabled while the probe is armed**, whatever its target (raw IO,
SYNC_OUT, target nRST or IO0): the enable bit of a RULE CFG written while disarmed is
ignored (STATUS [25] stays 0). With the host silent, nothing acts on its own.

### Raw IO block (0x40 + local address)

| Local | Name | Content |
|---|---|---|
| 0x00 | IO_OUT | [15:0] levels, [31:16] output enables (R/W) |
| 0x01 | IO_IN | R: [15:0] raw IOs, [16] SYNC_IN, [17] PPS |
| 0x02 | EVT_CFG | [15:0] channel mask, [16] capture enable (R/W) |
| 0x04 + 4k | UNIT k CFG | **Measurement units are not built by default** (`NM` = 0). When built: W: [4:0] source (0–15 IO, 16 SYNC_IN, 17 PPS), [6:5] counted edges (1 rising, 2 falling, 3 both), [7] enable (0 → 1 clears) |
| 0x05 + 4k | UNIT k COUNT | R: edges counted |
| 0x06 + 4k | UNIT k PERIOD | R: rising to rising, half cycles |
| 0x07 + 4k | UNIT k HIGH | R: rising to falling, half cycles |
| 0x20 + 4r | RULE r CFG | W: [4:0] source (0–17, 18 software, 19 previous rule's action), [6:5] edge, [7] enable (needs the probe armed), [8] repeat, [13:9] target (0–15 IO, 16 SYNC_OUT, 17 target nRST, 18 target IO0), [15:14] action (0 low, 1 high, 2 toggle, 3 release), [16] delay in µs |
| 0x21 + 4r | RULE r DELAY | W: 24 bits; the action comes DELAY + 1 steps after the trigger; a step is a 40 ns cycle, or 1 µs with CFG [16]. Four rules (r = 0–3); writing CFG clears STATUS |
| 0x22 + 4r | RULE r STATUS | R: [7:0] fired (wraps), [19:16] missed (triggers while counting, saturates at 15), [24] counting, [25] armed |
| 0x30 | RULE_FIRE | W: software trigger, one bit per rule |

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

In JTAG mode TMS is on SWDIO, TDI on its pin and TDO on the SWO pin. In OScan1 mode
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

32-bit records (two 16-bit words, low first), times in half cycles (20 ns):

| Record | Content |
|---|---|
| event | `{0, dt[14:0], levels[15:0]}`: one or more masked channels changed, dt since the previous record |
| timer | `{1, dt[14:0], levels}`: no change for dt (sent before dt can overflow) |
| sync | `{0x8000, levels}`, `t[31:0]`, `{0, t[47:32]}`: absolute time; first record after the capture starts and after lost records |

## UART stream

16-bit words `{flags, byte}`: flags [0] framing error, [1] break.
