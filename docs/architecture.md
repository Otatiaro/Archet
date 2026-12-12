# Archet — architecture

Status: **draft**, decisions of 2026-11-25; FPGA, MCU ↔ FPGA link and IO split of 2026-12-11 (ECP5, 16-bit FMC), as drawn in the schematic. Items marked *(to be validated)* are still open.

History: the first board had an iCE40UP5K-SG48 on a QSPI link with 16 shield IOs; it was replaced on 2026-12-09 by a Spartan-6 XC6SLX9 (full at 99 % of the slices, closed toolchain), itself replaced on 2026-12-11 by the ECP5. Their files and this document's earlier sections are at the git tag `xc6s-port`.

## Goal

Programming, debug and **production-test** probe, fully open source (hardware, gateware, firmware, host software):

- high-performance SWD and JTAG, with **reliable simultaneous SWO**;
- ARM, RISC-V and ESP32 (Xtensa) targets;
- USB HS (USB-C, PD) and 100 Mbit/s Ethernet with PoE+;
- **HIL platform**: the probe carries everything generic (communication, real time, safety, synchronisation); each project only adds a **simple, project-specific shield**, or Bornier modules.

Intended use: debugging, and running the production tests of a board (IO, analog levels, current draw…). It is **not** an oscilloscope nor a logic analyser: no massive fast capture, no high-speed link to a daughter board.

Manufacturing constraint: JLCPCB, **no BGA**.

Out of scope: parallel ETM/TPIU trace.

### HIL requirements

The probe implements the platform part of the Archet HIL harness specification:

- driven by the Rust/Python library and the MCP server over the Maestro protocol;
- rules executed on the board ("on trigger, after Δt, action"): ≤ 1 µs, jitter ≤ 50 ns on raw IOs;
- edge timestamping on raw IOs (10 to 20 ns range), counters, frequency and pulse width, 64 k capture events (buffer in MCU RAM);
- safe state (high impedance) at power-up, on reset and when the host goes silent; hard limits; emergency stop button;
- several boards linked by the network only, clocks synchronised over Ethernet (IEEE 1588), discovery by the host.

## Decisions

| Topic | Decision | Rationale |
|---|---|---|
| MCU | **STM32H723ZGT6** (LQFP-144, M7 550 MHz, 1 MB flash, 564 KB RAM, Ethernet MAC + PTP, FMC, 2 OctoSPI) | Only non-BGA part in stock combining Ethernet, USB HS and a parallel or xSPI link to the FPGA. See "MCU choice" |
| USB HS | External ULPI PHY **USB3320C** | The H723 only has an integrated FS PHY |
| Flash | Internal (1 MB): firmware only. External 128 MB quad-SPI NAND on OCTOSPI1: standalone images and trace recording. **Bitstream location not decided** (no effect on the schematic): NAND with two copies and a CRC, or compressed in the internal flash (4 of its 8 sectors) | Firmware never runs from the external flash. Bitstream 698 KB uncompressed, 401-421 KB compressed (`ecppack --compress`, measured without the IOLOGIC settings, which the local trellis database lacks) |
| Standalone programmer | GO button, PASS/FAIL LEDs, passive buzzer; GO, PASS, STATUS and buzzer on the FPGA, FAIL and STOP on the MCU | Production flashing with no host, as commercial flashers |
| Field bus | CAN FD or RS-485 on one 3-point terminal, CAN by default | Host control and bus sniffing on a HIL bench. The ROM bootloader is no longer reachable over CAN (FDCAN1 moved off PD0/PD1, taken by the FMC) |
| FPGA | **Lattice ECP5 LFE5U-25F-6TG144C** (TQFP-144, decision of 2026-12-11; grade C for the first spin, I later on the same footprint) | No BGA; open toolchain (yosys, nextpnr-ecp5), see [`fpga/gateware/port/ecp5`](../fpga/gateware/port/ecp5/README.md): the whole gateware uses 48–52 % of the logic and 50–54 of the 56 block RAMs. Not stocked at JLCPCB: consigned part (Mouser, DigiKey) |
| MCU ↔ FPGA link | **FMC 16-bit multiplexed with NL and NWAIT** (22 pins), 50 or 66.7 MHz without PLL, 100 MHz with a PLL of the FPGA | 112 MB/s measured at 66.7 MHz; timing met at the pins without fine tuning. See "MCU ↔ FPGA link" |
| Compression | In the FPGA (heatshrink-compatible LZSS, window 2^10) | The M7 only moves data between interfaces: LZ4 on the M7 reaches 22–53 MB/s, heatshrink 0.3–3 MB/s |
| Several Archets | No bus between probes: synchronisation over Ethernet (PTP) when needed (decision of 2026-12-11) | One target interface per Archet; parallelism comes from several Archets behind a PoE switch |
| Ethernet PHY | LAN8742A (RMII), LAN8720A as a cheaper variant | DP83825 out of stock |
| SWD and SWO | Two independent hardware paths | Root cause of SWO dropouts on commercial probes: shared CPU and channel |
| Bornier bus | On the STM32, as on Bornier, with **6 CS** wired (CS0–CS5; decision of 2026-12-11, a decoder may come later) | More than enough; same code. The shield takes the IOs a project needs |
| Host stack (debug) | probe-rs (dedicated driver, USB and TCP) | Covers ARM, RISC-V and Xtensa; existing target database |
| Host stack (HIL) | Rust/Python library + MCP server, Maestro protocol | One ecosystem for the test bench and the probe |
| Compatibility | CMSIS-DAP v2 over USB | OpenOCD, pyOCD, Keil and IAR with no extra work |
| Firmware | C++26 on [OpSy](https://github.com/Otatiaro/OpSy), register headers generated by [SvdGenerator](https://github.com/Otatiaro/SvdGenerator) | Same stack as Bornier: shared module drivers |
| External input | VIN_EXT 10.8–24 V (bench supply) | Feeds VIN_BUS at 12 or 24 V without conversion |
| PoE | PoE+ through an SDAPO PD module (DP5700-12V2A), 12 V output | No flyback to design; 24 W |
| ESP32 | UART bridge + EN/IO0 control (esptool), JTAG for debug | ESP32 programming mostly goes through the UART bootloader |

## Block diagram

```
 USB-C (FS, PD) ─┐                    ┌────── ECP5 LFE5U-25F ───────────┐
                 ├── STM32H723 ═══════╡ SWD/JTAG/cJTAG engine           ├── level shifters ── target: STDC14 + ESP-Prog PROG
 Ethernet ───────┤   USB, TCP,  FMC   │ SWO capture + timestamping      │   1.65–5 V
 + PoE+          │   PTP, Maestro, 16b│ target UART, reset, EN/IO0, RTCK│
                 │   CMSIS-DAP   ─────┤ uplink compression              │
                 │            SPI3    │ raw IOs: timestamping, rules    ├── shield: IDC 2 × 20 (26 IOs) + IDC 2 × 17 (services, power)
                 │        (bitstream) │ shield I²C, UART, second SWD    ├── handler: 2 inputs, 4 outputs, isolated
                 │                    │ field bus listening, PPS        │
                 │                    │ LEDs, buzzer, GO                ├── front panel
                 │                    └─────────────────────────────────┘
                 ├── ULPI PHY USB3320C ── USB-C (HS, 5 V)
                 ├── RMII PHY ── RJ45
                 ├── NAND 128 MB (OCTOSPI1): images, traces, bitstream
                 ├── Bornier bus (SPI, 6 CS, I²C, LATCH, OE, IRQ) ── IDC 2 × 17
                 └── field bus (CAN FD / RS-485), STOP, FAIL
```

### SWD/JTAG engine (FPGA)

- Transaction queue executed autonomously: retry on WAIT, parity, auto-incremented block reads/writes.
- Adjustable SWDIO sampling delay, to compensate for the cable at high frequency. The SWD engines run on a 50 MHz clock (`clk_e`); on the ECP5 the IO registers add **8 half-cycles** to the sample delay, and a block read costs 1,170 ns per word at 50 MHz (3.42 MB/s), against 1,010 ns on the iCE40 ([`port/ecp5`](../fpga/gateware/port/ecp5/README.md), "IO cells and their latencies").
- SWCLK and SWDIO in DDR cells (`ODDRX1F`, `IDDRX1F`), as are the SWO inputs.
- Separate pins for everything the earlier boards shared or lacked: **TDO on its own FPGA pin** (139, on the same connector wire as SWO), **RTCK wired** (STDC14 pin 9, FPGA pin 113), **nRST read back** by the FPGA (pin 112), GNDDetect (STDC14 pin 11, pin 114).
- Translator directions driven by the FPGA (SN74LVC1T45 / SN74LVC2T45, no auto-direction parts): SWDIO (TGT_SWDIO_DIR), SWCLK and TDI together (TGT_OUT_DIR, which releases the target port), UART TX (TGT_UART_DIR). Each has a 1 kΩ pull-down that holds it B to A while the ECP5 is unconfigured (its IOs then have a weak pull-down, 30–150 µA). nRST and IO0 are open drain through AO3400A logic-level N-MOS, as on the ESP-Prog, with 1 kΩ gate pull-downs.

### SWO (FPGA)

- UART and Manchester, baud rate detection, timestamping on the common clock. SWO sampled by a DDR cell at 137.5 MHz.
- FIFO in block RAM, then the uplink ring (compressed or raw chunks), the FMC link and DMA into an MCU RAM buffer, then a **dedicated** USB endpoint or TCP socket.

### MCU ↔ FPGA link (FMC)

Decision of 2026-12-11: **FMC of the H723, 16-bit multiplexed, synchronous, with NL and NWAIT** (22 pins: AD0–15, CLK, NE1, NL, NOE, NWE, NWAIT); the FPGA is the slave. It replaces the QSPI link of the earlier boards. NWAIT is kept for flow control (the FPGA inserts wait states when a FIFO is empty or full). FMC setup, address map and streams: [`protocol.md`](protocol.md), "ECP5 board"; gateware `rtl/fmc_slave.v`.

MCU pins (fixed by the FMC): AD0–AD15 on PD14, PD15, PD0, PD1, PE7, PE8, PC12, PD2, PE11–PE15, PD8–PD10; CLK PD3, NOE PD4, NWE PD5, NE1 PC7, NWAIT PC6, NL PB7. FPGA side: bank 2 (FMC_CLK on PCLKT2_0, pin 90; control; AD0–AD11) and bank 3 (AD12–AD15). Point to point, no part on the link: the schematic sheet "Core FMC link" only carries its description and probe pads (FMC_CLK, NE1, NWAIT, AD0).

**Clock.** `FMC_CLK = fmc_ker_ck / (CLKDIV + 1)`, whatever the width (RM0468 § 24.7.5). The H723 allows up to 137 MHz (DS13313). The default gateware runs the FMC at 66.7 MHz; 50 MHz meets timing too; 100 MHz needs FMC_CLK through PLL 2 of the ECP5 (`FMC_PLL`), hence a continuous clock (CCLKEN) and a phase setting. PLL 2 then serves the FMC or the oscilloscope capture, not both.

**Timing at the pins** (DS13313 tables 66–69: data and NWAIT setup 3 ns, NWAIT hold 2.5 ns; ECP5 grade -6, FPGA-DS-02012 v3.4: clock-to-out 6.8 ns without PLL, 4.1 ns with; 0.5 ns of board each way). A read needs a period of at least clock-to-out + 0.5 + 3 ns: 10.3 ns without PLL (~95 MHz at best, no margin), 7.6 ns with. Writes (the MCU changes AD at most 3 ns after the falling edge) leave 2 ns of setup and 5 ns of hold at 100 MHz. Checked by `sim/tb_fmc.v`: **met at 50 and 66.7 MHz without PLL and at 100 MHz with it, violated at 100 MHz without.** Reservation: NWAIT leaves on the rising edge and its 2.5 ns hold relies on the minimum clock-to-out of the ECP5, which Lattice does not specify. 100 MHz is proven by no measurement on hardware.

**Throughput** measured on a Discovery board with the FMC (16 KB batches, CPU < 1 %); the 8-bit figures at 50 and 66.7 MHz are prorated:

| FMC_CLK | 8 bits | 16 bits | QSPI at 50 MHz (earlier link) |
|---|---|---|---|
| 50 MHz | ~45 MB/s | ~82 MB/s (prorated) | ~49 MB/s |
| 66.7 MHz | ~60 MB/s | **112 MB/s** | |
| 100 MHz (PLL) | ~90 MB/s | 164 MB/s | |

The 16-bit width lets the clock come down and stay robust (only it keeps 40 MB/s with margin without a PLL or a tuned sampling point); the QSPI reached ~49 MB/s only at 50 MHz with its DLYB tuned (0.45 ns of margin), 25 MHz by default.

**Need.** With **compression in the FPGA** (decision of 2026-12-11), the link carries what USB takes away, at most ~40 MB/s (33 to 40 MB/s measured on the USB HS bench), compressed or not; the M7 only moves data from one interface to the other. Compressor: heatshrink-compatible LZSS (window 2^10, lookahead 2^5, restarted at each chunk of at most 16 KB), 2,104 logic cells and 7 block RAMs, 69.2–73.7 MHz for its 68.75 MHz clock; 1.05–1.22 cycle per byte accepted (decision of 2026-12-11). Measured on the M7 for comparison (16 KB blocks): LZ4 22–40 MB/s on SWO data, 39–53 MB/s on SPI events, heatshrink 0.3–3 MB/s. **Uncompressed mode**: the uplink sends raw chunks (LINK_CFG [0] = 0); in standalone programming the flow goes from the MCU to the FPGA (FMC writes, the easiest timing), bounded by the SWD engine (4.2 MB/s in block writes).

**Design points** (from the Discovery measurement): DMA copy from the FPGA into SRAM in 16 KB blocks, then the MCU works from SRAM (a direct access to the FPGA costs 128 to 880 ns). The uplink ring and its pointers: [`protocol.md`](protocol.md), "Uplink ring".

**Erratum ES0491 § 2.7.1**: two spurious reads at the end of every synchronous burst; the protocol is built so that they have no effect anywhere (ring reads do not move its pointer, which the MCU writes as RD_PTR; [`protocol.md`](protocol.md), "FMC link").

Peak need per stream (unchanged from the earlier boards):

| Stream | Throughput |
|---|---|
| SWD at 50 MHz (~46 cycles per 32-bit word) | ~4 MB/s |
| JTAG at 50 MHz | ~6 MB/s |
| SWO (up to ~50 Mbit/s, 5 MB/s of data in UART 8N1) + timestamps | ~6 MB/s |
| Raw IO events (bursts absorbed by block RAM) | a few MB/s |
| **Realistic peak total** | **~15–20 MB/s** |

That total sits well under the link; what bounds the flow to the host is USB HS (~40 MB/s) or Ethernet (~11 MB/s). Conditions kept from the earlier link: **batched transactions** (the FPGA executes whole SWD queues and returns results in blocks), **one FIFO per stream** in the FPGA so SWO never blocks SWD, and **FPGA_IRQ** (PG3) high while the uplink ring holds unread data.

**Buffers: no external RAM** (decision of 2026-12-11). The LFE5U-25F has 56 block RAMs (~126 KB); the default gateware uses 50 of them (stream FIFOs, the 16 KB uplink ring, the compressor's 7), the variants with a capture 54. These buffers cover the MCU service latency (a few tens of µs), not storage: the 64 k events live in STM32 RAM. Block RAM and the two PLLs are the limits of the 25F, not the logic (48–52 %).

**No fast instrument** in Archet (decision of 2026-12-11): the oscilloscope and logic analyser captures of the gateware (`CAP_SCOPE`, `CAP_LA`) stay out of the default design; what does not fit the host channel is out of scope, and a shield with its own FPGA and link would carry such a need.

### FPGA pin assignment (ECP5 LFE5U-25F, TQFP-144)

Source of truth: [`hardware/fpga-io-ecp5.csv`](../hardware/fpga-io-ecp5.csv) (signal, gateware port, group of equivalent pins, bank, clock need, pin, pin function, direction, pull wish, DRIVE, destination), written by [`hardware/gen/fpga_pins.py`](../hardware/gen/fpga_pins.py) from the prjtrellis database, cross-checked against the pin table of the U13 symbol (Lattice FPGA-SC-02033 rev 2.0, TQFP144 column): budget per bank, clock inputs, reserved configuration pins. The intent (signals, groups, banks, clock needs) lives in the generator; the assignment is a state held by the CSV: a pin already given is checked, never moved, and only a new signal gets a pin proposed. A router pin-swap table (`<board>.swaps.tsv`, Cordeau format "pin-swaps 1") is applied with `fpga_pins.py --swaps`, then the schematic and the LPF are regenerated (`test_fpga_pins.py` checks that path). The same table carries the exchanges of the MCU chip selects (U11, `Swap = "BUS_CS*"`, class `GPIO_BUS_CS`): `--swaps` applies them to `hardware/mcu-pins.csv` (`hardware/gen/swaps.py`, shared). Both parts are checked the same way, against their `Swap` / `Swap_Pins` fields read from the committed sheets (no KiCad needed): every listed pin in `Swap_Pins` with its class, net_before on the pin, moves only within a `Swap` group and a class; a table row for any other reference is refused. The FPGA result then goes through the pin rules again (bank, clock inputs, reserved pins), and `pincheck.py` checks the MCU list. CI (`.github/workflows/gateware.yml`) regenerates the pin list and both LPFs, fails on any difference with the commit, and runs the swap test without KiCad (netlist part skipped). The schematic (`hardware/gen/circuit.py`) and the LPF ([`gen_lpf.py`](../fpga/gateware/port/ecp5/gen_lpf.py)) both read this one file.

The package has **98 IOs** (same pinout for the 12F and the 25F). Slave SPI configuration reserves five shared pins of bank 8 (MISO 46, MOSI 47, SN 48, HOLDN 49, DOUT/CSON 51, which drives high from power-up): rule of 2026-12-10, a pin that already has a use, even only at start-up, is not reused. **93 usable, 92 assigned, 1 spare** (pin 14, on a bottom-side test pad, as every remaining IO). All VCCIO at 3.3 V.

| Bank (usable IO) | Signals | IO |
|---|---|---|
| 0 (10) | Target port, fast: SWCLK/TCK, SWDIO/TMS (DDR), TDI, TDO, SWO (DDR), UART TX/RX, the three translator directions (TGT_UART_DIR on 128) | 10 |
| 1 (16) | Target port, slow: IO0, nRST, nRST read back, RTCK, GNDDetect; shield services: UART TX/RX, I²C, second SWD, RESET_N, PRESENT_N; SYNC_IN, SYNC_OUT, SHIELD_OE_N | 16 |
| 2 (18) | FMC: CLK on PCLKT2_0 (90), NE1, NL, NOE, NWE, NWAIT, AD0–AD11 | 18 |
| 3 (15) | FPGA_REFCLK (50 MHz from MCO2) on GPLL0T_IN (69, PLL 1); FMC AD12–AD15; FPGA_IRQ; PPS; field bus listening (FIELD_RX, FIELD_TX, RS485_DE); handler inputs 0–1 and outputs 0–2 | 15 |
| 6 (15) | Shield IO0–IO14; IO14 on GPLL0T_IN (37): a shield clock, through PLL 2 only | 15 |
| 7 (12) | Shield IO15–IO25; spare pin 14 (PCLKC7_0) on a test pad | 11 + 1 |
| 8 (7) | Handler output 3, BUZZER, GO, LED_LINK, LED_SPARE, LED_STATUS (50, CS1N), LED_PASS (52, WRITEN) | 7 |

Clocks: only "T" pins are plain clock inputs (a PCLKC pin is not, FPGA-DS-02012 v3.4 p. 94), and a PLL input pin only feeds its PLL (FPGA-TN-02200 v1.4 table B.1). Hence FMC_CLK on PCLKT2_0, FPGA_REFCLK on the PLL 1 input, the shield clock on the PLL 2 input, and SYNC_IN (pin 125) as data sampled by the system clock. Gateware clocks from PLL 1: 137.5 MHz (SWO sampling), 68.75 MHz (decoders, compressor), 50 MHz (SWD engines), 25 MHz (system).

**PULLMODE**: after configuration the ECP5 IOs default to a pull-down. The pins whose net is pulled on the board, directly or behind one series resistor (translator directions, target inputs, I²C, SHIELD_OE_N, SHIELD_RESET_N, handler inputs, BUZZER, GO, FIELD_TX, FMC_NWAIT, RS485_DE…, 25 today) get `PULLMODE=NONE` in the LPF, so the default pull does not fight the board. They are derived from the circuit, no list by hand: `python circuit.py` writes them to [`hardware/fpga-pulls.csv`](../hardware/fpga-pulls.csv) (signal, net, rail, resistors), `schematic.py` fails when that table no longer matches the circuit, and `gen_lpf.py` reads it, so the LPF builds without KiCad (CI). SHIELD_UART_RX, with no pull on the board, gets `PULLMODE=UP` (column `pull`): idle high with no shield. **DRIVE**: 12 mA on the four handler outputs (~9.5 mA per optocoupler LED, column `drive`).

**Groups of equivalent pins** (for the router, Cordeau's format): U13 carries a `Swap` field, the net patterns of one group each (`TGT_*`, `SHIELD_IO*`, `SHIELD_S*`, `SHIELD_UART_*`, `SHIELD_*ES*_N`, `SYNC_*`, `FMC_AD*`, `FMC_N*`, `FIELD_*`, `HANDLER_IN*`, `HANDLER_OUT*`, `LED_*`), and a `Swap_Pins` field, one pin class per bank. A net may move to another pin of its bank within its pattern; the router returns a `<board>.swaps.tsv` table. Fixed: SHIELD_OE_N, RS485_DE, FPGA_IRQ, PPS, BUZZER, GO, FMC_CLK, FPGA_REFCLK, the shield clock (37) and the configuration pins. The MCU carries the same fields for BUS_CS0–CS5.

### FPGA supply and configuration

**Supplies** (sheet "Core FPGA power"): VCC 1.1 V and **VCCAUX 2.5 V (mandatory)** from two more **TLV62569** bucks fed by +3V3, EN tied to VIN (decision of 2026-12-11).

- +1V1: feedback 100 kΩ / 120 kΩ (1.100 V), 2.2 µH, 22 µF at the inductor plus the 30.6 µF of the VCC pins (TLV62569 datasheet table 4 validates 2 × 22 µF for 0.6–1.2 V; C171 removed, decision of 2026-12-12, close to that point). +2V5: 150 kΩ / (47 kΩ + 470 Ω) (2.496 V; 2.41–2.59 V with VFB 0.588–0.612 V and 1 % resistors, inside the 2.375–2.625 V of DS-02012 table 3.2; decision of 2026-12-12, palette values), 2.2 µH, 22 µF, then a 120 Ω ferrite (BLM18PG121SN1D) to the VCCAUX pins (FPGA-TN-02038 § 3.2).
- Static current (FPGA-DS-02012 v3.4 table 3.8, 25F): ICC 77 mA, ICCAUX 16 mA, ICCIO 0.5 mA per bank. Dynamic current of the gateware not estimated *(to be validated)*.
- Sequencing (FPGA-TN-02038 v2.1 § 4: VCCIO before or together with VCC and VCCAUX): every VCCIO is +3V3, and both bucks start from it. Ramp: 800 µs soft start, 1.4 V/ms on +1V1 and 3.1 V/ms on +2V5, inside the 0.01–10 V/ms monotonic range (DS-02012 table 3.3). Not simulated.
- Decoupling (TN-02038 table 3.1): VCC 3 × 10 µF + 100 nF per pin (6 pins); VCCAUX ferrite + 10 µF + 100 nF per pin (4); VCCIO 10 µF + 100 nF per pin (9). Single-sided assembly: the TQFP asks for nothing under it.

**Configuration**: **slave SPI from the MCU over SPI3**, a real SPI not shared with the FMC (rule of 2026-12-10): CCLK PC10 (33 Ω series at the MCU pin, 1 kΩ pull-up to VCCIO8 on the FPGA side as TN-02038 v2.1 figure 6.2 and table 6.2, decision of 2026-12-12), MOSI PB2, MISO PB4, SN PD11, PROGRAMN PD6, INITN PC11, DONE PG5. No configuration flash: the MCU holds the bitstream (location not decided, see Decisions) and loads it at start-up.

- CFGMDN = 001 (FPGA-TN-02039 table 4.6): CFG_0 pulled up (4.7 kΩ), CFG_1 and CFG_2 grounded.
- SN 4.7 kΩ pull-up (TN-02039 table 6.3): the FPGA ignores CCLK while the MCU pin is high-Z. HOLDN pulled high by 4.7 kΩ: TN-02039 v2.6 contradicts itself (table 4.5 a pull-up, § 4.7.1 a weak pull-down outside MSPI, 4.7–10 kΩ recommended), and 10 kΩ against 150 µA would give 1.8 V, under VIH. INITN and DONE 4.7 kΩ pull-ups, read by the MCU; INITN reaches PC11 through 1 kΩ in series at the MCU pin (R252): 3.3 mA at most if the ROM bootloader drives PC11 (SPI3 MISO) while the ECP5 holds INITN low.
- **PROGRAMN held low** by 1 kΩ (decision of 2026-12-11): the FPGA stays cleared, IOs tristated, until the MCU drives PROGRAMN. Its internal pull-up (150 µA at most) gives 0.15 V. The 4.7 kΩ pull-up of TN-02038 table 6.2 is for a board that boots on its own from a flash. Firmware rule: hold PROGRAMN low longer than tINITL, then wait for INITN high before any new pulse (TN-02039 § 4.6.2: no falling edge during initialization).
- JTAG of the ECP5 on bottom-side pads (TDI, TDO, TMS, TCK, GND, VCCIO8, PROGRAMN) for the first spin (TN-02038 § 6): TCK pulled down, TDI/TMS/TDO pulled up (4.7 kΩ, TN-02038 table 6.1).
- Bitstream: 5.42 Mbit (~680 KB) uncompressed for a 25F (TN-02039 table 4.1); 698 KB uncompressed and 401–421 KB compressed measured on the gateware builds (`ecppack --compress`, seed 1, without the IOLOGIC settings missing from the trellis database used). The gap between 680 and 698 KB is not explained *(to be validated)*.

**Safe states while the FPGA is unconfigured.** Before DONE every user IO is tristated with a weak pull-down of 30 to 150 µA (TN-02039 p. 23, DS-02012 table 3.7); the D[7:0] pins of bank 8 have none, CS1N and WRITEN are pulled up. VIL 0.8 V, VIH 2.0 V. Each line that must hold a level has an external pull strong enough:

| Line | Level while unconfigured | How |
|---|---|---|
| Translator directions (SWDIO, SWCLK/TDI, UART TX) | low: target port not driven | 1 kΩ pull-downs |
| Target nRST, IO0 | released | 1 kΩ on the AO3400A gates |
| FPGA_CCLK_IN | high | 1 kΩ to +3V3 (R267) |
| TGT_DETECT_N | read as an input: high with no target (R191 10 kΩ through R192 1 kΩ) | the FPGA drives it only once configured |
| SHIELD_OE_N | high: shield drivers off | 4.7 kΩ to +3V3: 2.6 V against 150 µA (10 kΩ gave 1.8 V) |
| SHIELD_RESET_N | high: shield out of reset | 4.7 kΩ to +3V3_OUT |
| SHIELD_SDA, SHIELD_SCL | high | 2 kΩ to +3V3_OUT, header side of their 33 Ω |
| SHIELD_UART_TX, SHIELD_SWDIO | high (UART idle, SWDIO idle per ADIv5) | 4.7 kΩ to +3V3_OUT on the probe side of the 33 Ω |
| SHIELD_SWCLK, SYNC_OUT, shield IOs | low, no edge; shield drivers off by OE_N | weak pull-down (accepted) |
| FMC_NWAIT | high: an FMC access does not stall | 4.7 kΩ to +3V3 (R259): 2.6 V |
| FMC_AD0–15, FPGA_IRQ | low | firmware rule: the MCU ignores them before DONE |
| FIELD_TX (also driven by PB9) | high: CAN recessive, RS-485 idle | 4.7 kΩ to +3V3 (R253): 2.6 V, above the 2.31 V VIH of the TCAN3413 |
| Handler outputs | open | optocoupler LED off |
| BUZZER, GO | low | 10 kΩ pull-downs (pins with no pull) |
| LEDs on the FPGA | off | active low; STATUS and PASS on pins pulled up during configuration, LINK and spare on pins with no pull |

## Target connectors

Two connectors, both industry standards, no in-house adapter. Pinouts in [`hardware/connectors.csv`](../hardware/connectors.csv).

| Probe | Target connector | UART | Target supply |
|---|---|---|---|
| J-Link | 20-pin 2.54 mm (adapters to 10-pin 1.27 mm) | VCOM on 2 pins of the 20 | 5 V on pin 19 |
| STLINK-V3 | STDC14 (Cortex 10-pin + UART on 13–14) | yes | no, T_VCC is a sense input |
| ARM 20-pin (J-Link PRO) | 2.54 mm, nTRST, 9 grounds | — | 5 V on pin 19 (J-Link) |
| Black Magic Probe | Cortex 10-pin | separate | 3.3 V on VTref, on command |
| ESP-Prog | JTAG 2×5 + PROG 2×3 (EN, IO0, UART, VDD) | on PROG | VDD |

- **J_TARGET: STDC14** (2 × 7, 1.27 mm). SWD/JTAG, SWO, nRST, T_VCC and the UART (T_VCP_RX on pin 13 is a probe output, to the target RX). A 10-pin Cortex target plugs on the centre pins 3–12. **Pin 9 (RTCK) is read by the FPGA** (pin 113) through an SN74LVC2T45 (B to A), with 100 kΩ pull-downs on both sides: RTCK is often not wired on the target. **Pin 11 (GNDDetect)**: 10 kΩ pull-up, grounded by a seated target, read by the FPGA (pin 114) through 1 kΩ. The FPGA pin is bidirectional (decision of 2026-12-12): the firmware may also drive it low, 0.3 V on the connector through R192 against R191, for adapters that expect GNDDetect from the probe.
- **Pins 1–2, reserved by ST, used as on the STLINK-V3SET**: there, pin 1 carries USB 5 V when jumper JP2 is fitted (default; UM2448: "provides 5 V power on connectors, required for SWIM usage, B-STLINK-VOLT and B-STLINK-ISOL boards": ST's own add-on boards are powered from it), and pin 2 the SWDIO direction (3.3 V, high when the probe drives; community measurement, not in ST's manual). Pin 1 checked on a STLINK-V3SET (2026-11-27); pin 2 is Archet's own definition, whatever the V3SET does. ST still asks targets to leave them unconnected. Archet: **pin 1 = TGT_VSUP**, **pin 2 = SWDIO_DIR**, the FPGA signal that already drives our SWDIO translator, copied through a 74LVC1G125 buffer and a series resistor. A board made for a STLINK-V3SET (5 V on pin 1, translator on pin 2) works on Archet. nTRST is not provided (old ARM7/9 only).
- **J_PROG: ESP-Prog PROG pinout** (2 × 3, 2.54 mm): EN, VDD, TXD, GND, RXD, IO0. An ESP32 board with this header plugs in directly; also takes Dupont wires for any board. EN is the same line as nRST, TXD/RXD the same UART as STDC14: one connector in use at a time. Checked against the ESP-Prog user guide (Program Interface table) and schematic SCH_ESP32-PROG_V2.1: ESP_TXD (pin 3) is the target TX, read by the FT2232 (FT_RXD), so it lands on TGT_UART_RX; ESP_RXD (pin 5) is driven by FT_TXD, so TGT_UART_TX. Unlike the ESP-Prog, which supplies 3.3 or 5 V on VDD, Archet only senses it: a board powered by the ESP-Prog alone needs its own supply here.
- **Target supply: adjustable 1.65–5.04 V out (translator floor, DAC buffer range), the target logic voltage comes back**, as with the J-Link pin 19 (fixed 5 V there): the probe sends **TGT_VSUP** (STDC14 pin 1), set by the firmware to what the target expects (1.8, 3.3 or 5 V, 5 V for a STLINK-V3SET board, or its regulator input), and the target returns its logic rail on T_VCC. **TGT_VCC** (T_VCC and PROG VDD) is a sense input only (ADC PF11), the reference of the translators.
  - **TPS63020 buck-boost** fed from +5V: 1.2–5.5 V out, 3 A switch, true 5 V even when +5V is in dropout on a 5 V USB port. Output disconnected in shutdown: no back-feed from a target that has its own supply. **PS/SYNC low** (power save): the converter never sinks current from a target that holds the rail higher. 2.2 µH inductor (FXL0420-2R2, Isat 5 A, the inductor of the TLV62569 bucks; 1.84 A peak at 1 A out, `hardware/sim/tgt_vsup.py`) with four 22 µF at the output, as datasheet table 1 asks for 2.2 µH (decision of 2026-12-12; was 1.5 µH and three 22 µF). PG unused (no MCU pin left): the INA226 reads the output.
  - **Set** by DAC1_OUT1 (PA4) injecting into the FB divider (150 kΩ / 18 kΩ, 120 kΩ from the DAC, all preferred 0402): Vout = 0.5 + 150 kΩ × (0.5 / 18 kΩ + (0.5 − VSET) / 120 kΩ). DAC at 0 V gives 5.29 V (5.44 V worst case, under the 5.5 V rating), 3.3 V gives 1.17 V; ~1 mV per 12-bit step. The 120 kΩ loads the DAC (~15 kΩ with its buffer off), so the firmware runs it buffered: 0.2–3.1 V gives 1.42–5.04 V, and **5.04 V is the ceiling** (no unbuffered 0 V setting); 4.90–5.18 V at the 1 % and VFB corners, within 5 % of a 5 V target. R178 1 kΩ isolates the buffer from the 100 nF node (50 pF maximum load), 0.8 % gain error trimmed through the INA226. The INA226 bus voltage trims the setpoint. DAC pin in high-Z (reset, bootloader): 4.67 V, but EN on PE3 is pulled low (100 kΩ), so the converter stays off until the firmware has set the DAC. 100 nF on the DAC node: the output ramps in ~3 ms with the DAC buffer off. Simulated in [`hardware/sim/tgt_vsup.py`](../hardware/sim/tgt_vsup.py) at the tolerance corners (1 % resistors, VFB 0.495–0.505 V).
  - **Monitored** by a fourth INA226 (internal I²C, I2C4, address **0x45**, A1 = A0 = VS) on a 50 mΩ shunt after the output capacitors (81.9 mV full scale = 1.64 A): voltage and current, alert on overcurrent or undervoltage, limit enforced by firmware: **1 A max** (one supply pin on STDC14, 1.27 mm ribbon ~1 A per conductor), set lower per target; the TPS63020 can deliver more, the limit is software. The firmware enables TGT_VSUP only when T_VCC reads zero, and cuts it if T_VCC exceeds the setpoint (target powered from elsewhere).
- **nRST readback** by the FPGA (pin 112), through the same SN74LVC2T45 as RTCK (5.5 V inputs whatever the target voltage; a divider would miss VIH on a 1.65 V target), 100 kΩ pull-down so an unpowered target reads as held in reset: the firmware sees a target that resets itself (watchdog, brown-out) or a reset button, and checks that its own nRST pulse reached the connector.

## Standalone programmer

Archet also works without a host, as a production flasher: firmware images and their programming recipe (target, algorithm, option bytes, verification) are loaded once over USB or Ethernet, then each press on GO programs the board on the target connector.

- **Storage: W25N01KV, 128 MB (1 Gbit) quad-SPI NAND on OCTOSPI1** (PF10 CLK, PF8/PF9/PE2/PF6 IO0–3, PB6 NCS with pull-up). It holds the standalone images, records SWD / SWO traces (Kymo) and possibly the FPGA bitstream (not decided). No SD card: no socket, no file system, no card to lose. Decision of 2026-12-12: the 1 Gbit part ($5.07 against $8.73 for the 2 Gbit W25N02KV, 10,040 in stock); same WSON-8 8 × 6 pinout and exposed pad, same command set less what the firmware does not use (4-byte reads, deep power-down, sequential read: the W25N01KV keeps BUF = 1).
  - Why NAND rather than NOR: a trace at 1–2 MB/s fills 16 MB in seconds; 128 MB holds about one minute of trace at 2 MB/s. A single chip serves both uses, so no NOR next to it.
  - Reads go through the 2 KB page buffer (25 µs page load, 60 µs with ECC; quad reads at 104 MHz), so no memory mapping: the firmware copies page by page into RAM. That is far faster than programming a target.
  - Writes (W25N01KV datasheet rev. H): page program 250 µs typ / 700 µs max, block erase (128 KB) 2 / 10 ms. Recording into pre-erased blocks, a 2 KB page costs at worst 700 µs + ~80 µs of quad load, ≈ 2.6 MB/s; typically ≈ 6 MB/s.
  - Firmware duties: internal 8-bit ECC on by default; skip the factory-marked bad blocks (at least 1,004 of 1,024 valid; blocks 0–7 and 1020–1023 guaranteed at shipment) and retire the ones that fail later (P-FAIL / E-FAIL); program the pages of a block in order, at most 4 partial programs per page; one block per recipe, since erase is per 128 KB.

Split between the MCU and the FPGA (decision of 2026-12-11, IO budget of the FMC link): **GO, PASS, STATUS, LINK, spare LED and buzzer on the FPGA** (bank 8), **STOP and FAIL on the MCU**. The MCU drives the FPGA ones through registers (`LED_PWM`, `BUZZER`, `UI`: [`protocol.md`](protocol.md), "Shield services"); they need the bitstream, as the SWD engine does. FAIL and STOP work with no bitstream.

- **GO button** on the FPGA (pin 41, D4: no pull during configuration), active high with a 10 kΩ pull-down and a 100 nF debounce; also BOOT0 (below). **STOP button** (emergency stop) on the MCU, PG7 (EXTI), active low: target supply and outputs off.
- **PASS LED** on the FPGA (pin 52, WRITEN) and **FAIL LED** on the MCU (PA10, TIM1_CH3, PWM). All LEDs are active low through 1 kΩ (cathode on the pin, anode to +3V3): the ROM bootloader pull-up on PA10 (USART1 RX) keeps FAIL off and the RX line idle; the FPGA LEDs stay dark until DONE (see the safe states table).
- **Buzzer: passive magnetic transducer MLT-8530** (2.7 kHz resonance) driven by the FPGA (pin 40, D7) in PWM: the gateware sets the tone through the `BUZZER` register (half period in µs; short high beep for PASS, low beeps for FAIL). AO3400A low-side with a 10 kΩ gate pull-down (the pin has no pull during configuration) and a 1N5819WS flyback diode, fed from +5V through a 22 Ω 1206 series resistor (~95 mA bursts kept off the +3V3 logic rail). The coil is 16 Ω, and the datasheet's 95 mA at 5 Vo-p puts its impedance near 53 Ω at resonance; 22 Ω brings it to its 3.6 Vo-p rating. With the gate held high the resistor would take 0.34 W, above its 0.25 W rating: the gateware never leaves the pin high.
- **LEDs on the FPGA**: STATUS (pin 50, CS1N, PWM), PASS (52), LINK (44) and one spare (45).

## Field bus: CAN FD or RS-485

One 3-point pluggable terminal (J_FIELD, J9, KF2EDGR-3.5-3P, the 3.5 mm family of every terminal of the probe): H, L, GND. Silkscreen FIELD, against CONSOLE on J6, the other 3-point terminal of the family. CAN FD and RS-485 are both a differential pair with a 120 Ω termination, so they share the terminal, the termination and the ESD; one is active at a time.

- **Uses**: drive Archet from a host or a PLC over the field bus, sniff or send frames to other devices of a HIL bench. FDCAN1 / UART4 on **PB8 (RX) / PB9 (TX)**: PD0/PD1 went to the FMC, so the **STM32 ROM bootloader is no longer reachable over CAN** (the ROM uses FDCAN1 on PD0/PD1). The FPGA also listens to FIELD_RX, FIELD_TX and RS485_DE (bank 3) and timestamps them.
- **Transceivers**: TCAN3413 (CAN FD, 5 Mbit/s, 3.3 V supply, ISO 11898-2: mixes with 5 V nodes; independent of +5V, which sags on a 5 V USB source) and THVD2450 (RS-485 half duplex, 3.3 V, 50 Mbit/s, ±70 V bus fault: survives 24 V wired to H or L, where a MAX3485-class part stops at ±13 V; fail-safe receiver, no bias on the probe). Both TX inputs on PB9 (FDCAN1_TX or UART4_TX); RX back to PB8 through a 74LVC1G157 mux.
- **Mode: FIELD_SEL_485 (PE9), pulled down: CAN by default**, the state the ROM bootloader and an unprogrammed board see. High: mux on the RS-485 receiver and TCAN3413 in standby (STB pin on the same net), so the CAN driver never fights the RS-485 driver.
- **RS-485 direction**: DE on PG15, pulled down (driver off); receiver always on (RE tied low). CAN listen-only (sniffing) uses the FDCAN bus monitoring mode, no extra pin.
- **Termination**: 120 Ω through a slide switch (MSK-12C02), off when Archet sits in the middle of a bus. ESD: H24VNT2B (preferred part, SOT-23 dual bidirectional, 24 V working voltage, NUP2105L footprint and role; covers both CAN and RS-485 common-mode range).

## Daughter boards

Two independent interfaces:

| Interface | Probe side | Typical use |
|---|---|---|
| **Shield** (stacked or on ribbons) | FPGA 3.3 V LVCMOS raw IOs (26) + services, all on the FPGA | Project-specific shield: transceivers, level shifters, relays, measurements |
| **Bornier local bus** | STM32 | Bornier DIN-rail extension modules: slow IOs on SPI chips |

**Throughput ceiling to the host**: about 40 MB/s over USB HS and 11 MB/s over Ethernet. Roles (decision of 2026-12-11): Ethernet with PoE+ for gang programming, production, HIL and remote targets (one PoE switch powers every probe, each probe floats behind the isolated DP5700 and the magnetics; PTP; 100 m); USB HS (J5) with PD (J2) for debugging at a desk, not isolated from the PC.

**No bus between Archets** (decision of 2026-12-11): when several probes must agree on time, they synchronise over Ethernet (PTP). The SYNC_IN / SYNC_OUT lines of the shield connector stay for cross-triggering within a bench.

### Handler port

J15, a pluggable 8-point terminal (KF2EDGR-3.5-8P, 3.5 mm): two isolated inputs and four isolated open-collector outputs, all through LTV-817S optocouplers, for a test handler or a machine. On FPGA IOs (inputs and outputs 0–2 on bank 3, output 3 on bank 8), read and driven by the gateware. Outputs are open while the FPGA is unconfigured. Pinout in [`hardware/connectors.csv`](../hardware/connectors.csv).

- **Inputs** (decision of 2026-12-12: threshold raised, "cibler 3.3V plutôt que 5V"): 4.7 kΩ in series, 3.3 kΩ across the LED, so that a 3.3 V output still activates the input (decision of 2026-12-12). Activation ~2.75 V typical, inactive below ~2.1 V (LED < 10 µA); 3.3 V gives ~0.23 mA in the LED and ~0.14 mA of collector current, 1.9 × the 70 µA the 47 kΩ pull-up needs; 5 V gives 0.57 mA in the LED (5.3 ×); 24 V gives 4.9 mA (111 mW in the 1206, 163 mW at 28.8 V). Figures from the typical curves of the LTV-817S (VF fig. 4, CTR fig. 5), the pessimistic side for rank C. A reversed input meets the antiparallel Schottky.
- **Outputs, limits**: open collector to OUT_COM, 35 V max (VCEO), ≥ 10 mA guaranteed (IF ~9.5 mA, DRIVE 12 mA, CTR ≥ 200 % at 5 mA), 50 mA absolute. Resistive loads or PLC inputs only: no relay coil or other inductive load (no flyback path), no reverse polarity (the phototransistor takes 6 V reverse).
- **Filter**: input debounce and glitch filtering in the gateware *(gateware task)*.

### Bornier local bus

Taken from `hardware/base/gen/bus.py` in [Bornier](https://github.com/bornier-dev/bornier):

- **IDC 2 × 17** connector, ribbon cable to DIN-rail modules;
- SPI 8 MHz, mode 0; **CS0 to CS11 shifted by each module** (barrel shift), up to 12 chained modules with no address configuration on Bornier. **Archet wires CS0–CS5 only** (decision of 2026-12-11): up to 6 modules; RB_CS6–RB_CS11 keep their 10 kΩ pull-ups to +3V3_BUS and their ESD, not wired to the MCU, so a 7th module stays deselected. A decoder may come later;
- I²C, IRQ, active-low OE, **LATCH** (on Bornier: EtherCAT Distributed Clocks SYNC0);
- +3V3_BUS limited to ~0.5 A; +VIN_BUS1 and +VIN_BUS2, supply voltage (12 or 24 V), 480 mA each, current-limited switch per pin;
- 49.9 Ω source series resistors, pulls holding CS, LATCH and OE inactive, ESD at the connector.

Adaptation to the probe:

- **driven by the STM32**, as on Bornier; **LATCH** on an STM32 timer slaved to the synchronised clock (IEEE 1588);
- **VIN_BUS**: with a 24 V input (VIN_EXT, 10.8–24 V), straight through the limited switches. On USB or PoE, a **24 V boost converter** takes over, current-limited to the remaining budget. The boost is turned off as soon as a real 24 V input is present;
- **+VIN_BUS1, +VIN_BUS2**: one **TPS27S100B** per ribbon pin (40 V, 80 mΩ, enable from the MCU, auto-retry). Limit **525 mA** (R_ILIM 4.7 kΩ, ±28 %) rather than Bornier's 480 mA: TI recommends a limit of 0.5 A or more. DIAG_EN tied high: protections and IMON always on. The two IMON current outputs (I/500) join on one 2 kΩ load, 3.84 V at 0.96 A, under the 4 V linear limit; half of it goes to PF7 (1.92 V full load). A fault pulls IMON to 4.3–4.9 V, read 2.15–2.45 V: total current and fault on one ADC input;
- **+3V3_BUS**: TPS2553 from +3V3, 505–616 mA limit (R_ILIM 47 kΩ), enable from the MCU (PE4, pulled low), open-drain FAULT on PE5 with a red LED;
- **module identification**: one I²C EEPROM per module, with one address pin (A0) tied to the module CS (its local CS0, after shifting). Only the selected module answers the read address. The probe scans CS0 to CS5 and reads each EEPROM: it gets the number of modules, their position and their descriptor. Constraints:
  - addresses 0x50 and 0x51 reserved on the whole bus (all unselected modules answer on the other one);
  - 8-pin EEPROM whose address pins are sampled at every start condition (to be checked per part);
  - pulling a CS low without SPI clock must not trigger anything on the module (beware of ADCs starting a conversion on the CS edge);
- the Bornier schematic block (`bus.py`, `kicadgen` generator) is reused: same pinout, terminations, pulls and ESD grouping (sheet "Local bus", block of the same name in `hardware/gen/circuit.py`).

### Board

**4 layers** (JLCPCB, JLC04161H-3313 stack-up), decision of 2026-11-27: USB HS 90 Ω and Ethernet 100 Ω differential pairs, ULPI, RMII and the FMC link at 50–100 MHz over a continuous ground plane. 432 parts on ~150 cm² for the iCE40 board; the ECP5 schematic has 532 parts, and `board.py` has an outline of 170 × 110 mm since 2026-12-10 (from 150 × 100 mm: Spartan-6, Pmod and handler ports).

**Schematic** (`hardware/gen/schematic.py`, ERC 0, netlist 0 difference). The **reusable core** sits on its own sheets, prefixed "Core": Core MCU, Core FPGA power, Core FPGA (IO banks, configuration, JTAG and rescue pads), Core FMC link (description and probe pads, no part), Core NAND, Core USB HS PHY, Core Ethernet PHY. Decision of 2026-12-11: one board, whose core is designed as a reusable block rather than a physical module; the schematic is reused as it is, the routing as a proven base (first of all the area between the H723 and the ECP5), not copied as a block. No fast bus crosses the core boundary: the USB D+/D− pair, the Ethernet MDI pairs, slow or medium IOs (target port on the FPGA side, analog, power controls) and the shield IOs and services do. **Supply boundary** (decision of 2026-12-12): the core takes +3V3 and makes its own internal rails (1.1 V and 2.5 V for the ECP5, 1.8 V for the USB3320); the +3V3 buck stays on the board, since it also feeds the translators, the field bus and the Bornier bus. One exception: the USB3320 1.8 V LDO is fed from +5V, so that 1.8 V is up before VDDIO (its absolute maximum ratings), which holds as long as +3V3 is made from +5V; a board reusing the core brings +5V too, or an equivalent order.

**Fields for the router** (Cordeau, read from the schematic):

- `Frequency` on every label of the fast nets, so the router lays the fastest first: USB HS 480 MHz, Ethernet MDI 125 MHz, FMC 100 MHz (66.7 MHz without PLL), NAND 100 MHz, shield IOs 137.5 MHz, ULPI and CCLK 60 MHz, RMII, MCO2 and target port 50 MHz, crystals 24–25 MHz, USB FS 12 MHz. Whether the router reads a decimal value (`137.5MHz`) is *(to be validated)*.
- `Swap` and `Swap_Pins` on the ECP5 and on the MCU (bornier CS): groups of equivalent pins, see "FPGA pin assignment".
- `Decouple` on every supply capacitor (below).

Net classes and custom DRC rules are generated by `hardware/gen/netclasses.py` (justifications in the script): Default 0.15/0.15 mm, power by current (1 A, 3 A), field bus and PoE primary at 0.6 mm (IPC-2221B B2, 31–100 V), impedance classes (USB 90 Ω, Ethernet 100 Ω, 50 Ω single-ended, and FMC_50R, the same geometry for the 22 FMC nets so the link forms one group), and a 2 mm PoE isolation barrier in `archet.kicad_dru` (the magjack and the DP5700 keep their own pad geometry). Both rules are proven active by a faulty DRC. Parts whose own land pattern puts pads of different nets closer than their class (power MOSFET gate beside source or drain, QFN exposed pads) keep that geometry too, pad to pad only: rule "Tight parts, own pads", list computed by the script. Widths are for JLC04161H-3313 (0.1 mm prepreg: 50 Ω at 0.16 mm, narrower than the ULPI, FMC and RMII pads; 7628 would need 0.35 mm) and must be confirmed with the JLCPCB impedance calculator. Power rails are tracks, not zones (decision of 2026-11-27): 0.9 mm for 3 A, necked down only to enter the 110 pads narrower than that (down to 0.24 mm, HSOP-8 and SOT-23-6), by a `track_width` rule (min 0.2 mm, opt 0.9 mm) proven active by a faulty DRC. The router's neck-down is pending. **Inner layers are planes, never signal layers** (typed "power" in KiCad): In1.Cu a whole GND plane, In2.Cu a whole +3V3 plane (decision of 2026-12-11). Rule "Planes, no tracks" in `archet.kicad_dru` forbids any track on them (vias only), proven active by a faulty DRC. The other rails (+1V1, +2V5, +5V, +3V3_BUS, TGT_VCC...) are tracks or pours on F.Cu / B.Cu; high-current rails (PWR_3A) stay tracks.

Why not GND / GND with +3V3 poured on B.Cu (the usual advice for EMI on a 1.6 mm 4-layer board: Hartley, Ritchey, Altium): it would take most of B.Cu from routing. The B.Cu signals reference In2.Cu, 0.1 mm away (the 1.265 mm core decouples In2 from In1, about 3 pF/cm² of plane capacitance); the DC voltage of a reference plane does not change the impedance, so the impedance classes hold on B.Cu too. The cost is only at a layer change, where the return current goes from GND to +3V3 through the nearest decoupling capacitor. With edges of 1–2 ns at the fastest (USB HS 0.5 ns, but differential and on F.Cu) this matters for radiated emissions, not for signal integrity. Rules for the layout:

1. **In2.Cu is never cut**: no rail region in it, so no B.Cu signal crosses a split.
2. **Fast signals stay on F.Cu** over GND: USB HS, Ethernet, ULPI, OCTOSPI1 (NAND), RMII, FMC link, SWD/JTAG/SWO clocks. If one must go to B.Cu, a +3V3–GND capacitor sits within ~5 mm of its via. Slow signals (UART, I²C, LEDs, buttons, control lines) go to B.Cu freely.
3. **No track on In1.Cu or In2.Cu.**

**Placement and enclosure below describe the iCE40 board** (150 × 100 mm, 2 × 17 shield headers); they are to be redone for the ECP5 schematic (170 × 110 mm outline, J10 in 2 × 20, handler terminal J15, new FPGA supplies, Pmod removed), and `hardware/kicad/archet.kicad_pcb` is out of date.

**Outline** (decision of 2026-11-27): a rectangle with rounded corners and M3 standoffs at the corners, shared with the shield, **100 × 150 mm**: the courtyards of the 434 parts add up to 71.4 cm², a 0.48 fill. **Host side and target side on the two short edges**, so the signal runs along the board (USB and Ethernet, MCU, FPGA, target): J3 (RJ45 PoE), J1 (power), J2 and J5 (USB-C) on one; J9 (field bus), J7 (STDC14) and J8 (ESP-Prog) on the other. J12 (local bus, 51.9 mm) goes on the bottom long edge at the host end (decision of 2026-11-28): it takes a ribbon to the Bornier, like the host cables. The shield headers J10 and J11 go on both long edges at the target end (decision of 2026-11-28). J4 (TC2030) and J6 (console) stay inside.

**Board file** (`hardware/gen/board.py`, 2026-11-28): generated from a fresh netlist export, overwritten only with `--force` once placement starts. 4 layers, 1.6 mm, outline with 4 mm corner radius, NPTH 3.2 mm standoff holes on the radius centres and two enclosure joint holes. Locked parts (board frame: origin at the top-left corner, x along 150 mm from the host edge, y down; the bottom edge is on the left seen from the target):

| Part | Position | Note |
|---|---|---|
| J3, J1, J2, J5 | host edge, top to bottom, equal gaps | faces on one plane 1.04 mm beyond the edge: the HRO TYPE-C-31-M-12 drawing puts the PCB edge 5.79 mm behind the front shell-oval line, so its shell overhangs by 1.04 mm; the ARJM11 drawing gives no edge position, the magjack and J1 take the same plane, the enclosure wall |
| U6 (DP5700) | behind J3, courtyard x 23.5–44.9, y 15.1–47.9 | 13.0 mm tall, see the shield below. Primary pins (VIN+, TYP2-DET, VIN-) face J3; its 3 mm keep-out band (10.87 mm past each end) runs along y from y ≈ 5 to y ≈ 58, and walls nothing in. To move aside at placement, to let the Ethernet pairs pass and save space |
| J9, J7 | target edge, top to bottom, grouped at mid-edge, 4 mm between courtyards | long axes along the edge: the ribbon leaves perpendicular to the target edge. J7 as CN1 of the STLINK-V3SET (UM2448 fig. 8, mirrored): odd row outside, pin 1 toward the bottom. Its cable leaves flat under the shield |
| J8 (ESP-Prog) | top edge, host side of the joint, ending 8 mm before H5 (courtyard x 41.3–50.0), so its plug's well stays clear of the target lid's tongue (x ≥ 54) | vertical header: the ESP-Prog plug (~11 mm) would hit the shield's underside on the target side. Odd row outside. It sits in a well of the host lid, open through the long wall, so the ribbon leaves sideways; the well guides the plug but, open outward, does not key it |
| J12 | bottom edge, from the host corner (x 8–60) | |
| SW4 (bus termination) | target edge, above J9, same 4 mm gap | slide switch on the edge: housing front 0.35 mm inside (its front shell tabs keep the 0.3 mm copper-to-edge rule), knob 1.1 mm beyond the edge, through a slot in the wall |
| D11, D12, D10 / D13, D14, D19 | top side at the host end, 2 × 3 on a 10 mm pitch (2.8 mm engraved labels): x 20, 30, 40; y 62 and 70 | PASS, FAIL, STATUS on the first row, LINK, spare, local bus fault on the second: one light pipe per LED through the lid, outside the shield |
| SW2 (GO), BZ1, SW3 (STOP) | top side, row at y ≈ 82: x 16, 30, 44 | buzzer between the buttons, 28 mm apart; pressed through the lid by actuators; clear of J1/J2/J5, J12 and the DP5700 keep-out band |
| J10, J11 | top and bottom edges, x 90–142 | pin 1 at x = 95.74 on both, rows 35 × 2.54 mm apart: a perfboard shield takes both |
| H1–H4, H5, H6 | corners (4, 4) to (146, 96); joint (58, 4) and (58, 83.5) | M3 NPTH 3.2 mm. H5 and H6 hold the two printed lids together (Enclosure below): H5 on the line of the corner holes, H6 pulled in behind J12, far enough that the host lid's insert hole keeps 1.3 mm of wall to the J12 well's lead-in chamfer |

**Enclosure heights** (decision of 2026-11-28): two levels. The target end sits as low as the shield allows. At the host end, the printed lid is **2 mm** thick and its inner ceiling stands **15.3 mm above the board**, set by the light pipes:

- Light pipes: **Bivar PLP2-625** (clear polycarbonate, 2.8 mm pipe, 3.3 mm flange, dome 0.8 mm proud; body 15.9 mm from under the flange; press-fit in a 2.92 mm hole, panel 1.2 to 2.4 mm; DigiKey 492-1342-ND, Mouser 749-PLP2-625, RS 713-4721). With the flange on the lid's outer face (17.3 mm), the pipe tip ends 1.4 mm above the board.
- LED heights from the datasheets: KT-0805Y/G 0.8 mm (0.3 substrate + 0.5 resin); the NCD0805R1 drawing reads either 0.6 mm overall or 0.5 resin on 0.6 substrate, so 1.1 mm is assumed. The tip clears the red LED by 0.3 mm and the yellow and green ones by 0.6 mm. The printed hole needs a test print for the press fit.
- Clearances under the ceiling: J3 (13.45 mm, the tallest part) 1.85 mm, DP5700 (13.0 mm) 2.3 mm.
- **Vents** in the lid above the DP5700: it loses ~2.4 W at full PoE+ load (91 % typical). The shield sits on the target lid beyond x = 62, so nothing covers it.
- Plungers, printed with the enclosure: ~16.8 mm from the TS-1187A top (1.5 mm) to 1 mm proud of the lid, guided by a boss with no vertical play (short travel). 9.5 mm across, the fingertip minimum for a push button in human factors guidance (FAA HF design guidance, controls table), with a 0.5 mm dish on top (MIL-STD-1472: concave or high-friction face); a 4.5 mm foot presses the switch. That size sets the UI layout: buttons at y 79.5, their holes clear of the J12 well's lead-in, LEDs at y 60 and 68.

**Enclosure** (decision of 2026-11-28, first iteration in [`hardware/enclosure/`](../hardware/enclosure/README.md)): three printed parts. A one-piece bottom takes the M3 button heads from below; the top is split in two lids so each prints top face down, and carries the Ruthex M3 × 5.7 inserts. **No overhang anywhere** (rule of 2026-11-28): every face printed over the bed rests on what is under it, which rules out shelves, tabs and wall strips left under an opening.

- **Host lid**, x −1.04 to 62, 17.3 mm over the board (above). It ends 4 mm past J12, whose IDC plug (≥ 11.5 mm with its ribbon) must stay out of the shield's way. J12 and J8 sit in wells open from the board up and through the long wall, so the plugs go straight down and the ribbons leave outward.
- **Target lid**, x 62 to the target edge, its top face 9.0 mm over the board. The inner ceiling is 7.2 mm, which becomes the height limit for parts under it (openings aside). Its corner columns at H2 and H3 end flush with the top face, each with one insert set from the top: the enclosure screw comes from below, the shield screw from above. J10 and J11 come through the lid; J7 sits in a well open at the top and the end so the plug and ribbon leave outward; J9 and the SW4 knob go through the end wall.
- **Connector wells** (J7, J8, J12): walls from the board to the lid's top face around the plug, 0.3 mm clearance, open through the outer wall for the ribbon. J7 is sized on the STDC14 cable's Samtec FFSD-07-D socket (13.08 × 5.08 mm, Samtec print FFSD-XX-X-XX.XX-01-X-X-XXX), J8 on a 2 × 3 IDC socket (12.3 × 6.4 mm, Multicomp MC-254-06, plus 1 mm for a polarisation bump; the ESP-Prog's own cable is not dimensioned).
- **Print chamfers** (rule of 2026-11-28): every edge of a part's bed face is chamfered 30° off vertical (printable, and no elephant's foot): 1 mm on the outline, 2.5 mm as a lead-in around the J7, J8 and J12 wells (2.0 mm on J7's side toward J9). Not around J10 and J11, whose shield headers pass close to the lid's openings. A collar under the lead-in thickens the well wall, tapering down to it. J12's well is open on the joint side: no thin strip of end wall left beside it.
- **Markings**: top-face engravings 0.9 mm deep with a 0.5 mm, 30° chamfer around each glyph (the first layer's elephant's foot would close them otherwise); side engravings between the floor chamfer and the board pocket. The name runs across the width of the host lid, at the joint end.
- **Shield**: it sits on two 2 mm M3 spacers on the columns (catalogue nylon washers, or printed), so its underside stays 11 mm over the board. **Design rule for every shield: nothing more than 2 mm below its board** (through-hole leads trimmed to 1.8 mm, no bottom-side parts). An optional printed cover goes over it.
- **Joint**, a sandwich at H5 and H6: board, target lid, host lid. A tongue of the target lid's top plate runs under the host lid to each joint screw, on a post standing on the board; the host lid's insert column lands on the tongue. One M3 × 18 each, head in the bottom, clamps the stack into the host lid insert. Posts (7.6 mm) are keep-outs for placement, and the tongues (x 54–62, 7.2 mm over the board) cap the parts under them.
- **KiCad 3D**: `build.py` also writes the shells as VRML models, which `board.py` hangs semi-transparent on a board-only footprint (ENC1): the enclosure shows in KiCad's 3D viewer during placement.

The other 423 parts are parked below the outline by schematic sheet for the placer. GND plane on In1.Cu, +3V3 plane on In2.Cu. Check: DRC with schematic parity, no error; silkscreen warnings on the edge connectors are left for the layout pass. Without "Barrier parts, own pads", 13 clearance errors appear on the pads of J3 and U6.

Every supply capacitor carries a `Decouple` field, `REF:pin` (e.g. `U11:17`), naming the pin it serves: the router places it there. Set in `hardware/gen/circuit.py` (`c.decouple`), checked against the netlist; signal capacitors have none.

### Shield connectors

**J_SHIELD_IO (J10): IDC 2 × 20, LAIL-SI-2.54-2X20P-ZC** (shrouded and keyed, C55118378; decision of 2026-12-11) for **26 raw IOs**. **J_SHIELD_SVC (J11): IDC 2 × 17, the same part as the Bornier bus** (C20920). Shrouded headers take a ribbon or a direct plug; a simple shield can be built on perfboard. No Bornier ribbon fits J10 (keying against a mix-up). Pinout of all three: [`hardware/connectors.csv`](../hardware/connectors.csv).

Every shield signal comes from the FPGA (banks 1, 6 and 7): raw IOs, and the services (SYNC, OE_N, I²C master, UART, second SWD port, reset, presence) through the gateware registers of [`protocol.md`](protocol.md), "Shield services". Consequence: **the shield ID EEPROM is read only once the FPGA is configured**, which happens at start-up. A production shield can carry N UART receivers, N nRST and a BOOT0 line on these IOs to program a panel of STM32 boards through their ROM bootloader. Probe side, checked on 2026-12-11: 26 IOs = 1 broadcast TX + 1 BOOT0 + N RX + N nRST, so **N ≤ 12**; every shield IO is a bidirectional 3.3 V LVCMOS pin behind 33 Ω, so RX inputs, nRST as an emulated open drain (drive low or release) and BOOT0 need no part on the probe; fan-out of the shared TX to 12 boards and the nRST pull-ups belong to the shield. Not done yet: the N receivers in the gateware (the UART block alone is 210 cells, ~2,500 for 12 against ~11,000 free) and the broadcast bootloader session itself *(to be validated: protocol and limits, see the study of 2026-12-11)*.

LAIL drawing: shroud 58.50 × 8.90 mm, 9.05 mm high, Ø1.02 holes, 4.50 mm key; the KiCad IDC 2 × 20 footprint (58.46 × 8.9 mm, 1.0 mm drill) fits. The shield-side female header for J10, its fit in the LAIL shroud and the shroud floor height are *(to be validated)*; the stacking text below was written for two 2 × 17 headers.

**The shield stacks on top of the probe** (decision of 2026-11-27): J_SHIELD_IO (J10) and J_SHIELD_SVC (J11) on the two long edges at the target end, so its area does not add to the probe's. **The shield covers the target end** (decision of 2026-11-28): it keeps clear of the DP5700 (13.0 mm, courtyard x 23.5–44.9, y 15.1–47.9 in the board frame of the Board section) and of J3 (13.45 mm, x up to 21.0), and of the user interface (LEDs, GO, STOP, buzzer, x 14–49), and of the J12 plug: it stops beyond x = 62, sits on the target lid of the enclosure and uses the two target-corner standoffs (the columns of that lid). The shield plugs in with 2 × 17 female headers on its underside, through-hole, 8.5 mm body (HC-PM254-8.5H-2x17PZ, C22373922): its 5.0 × 43.6 mm body enters the 6.57 × 48.5 mm shroud of C20920, which guides it, and the pins align the boards. Board-to-board height = shroud floor height + 8.5 mm. The C20920 drawing does not dimension the floor; scaled within its 8.8 mm shroud on the end view, the floor stands 2.5 mm and the pin tips 6.3 mm above the board. **11 mm M3 standoffs** (decision of 2026-11-27): the female seats on the floor, or floats up to a few tenths above it with ~3.5 mm of pin still engaged, so a floor error of ±0.3 mm does not matter. In the enclosure, the 11 mm are the target lid's columns plus 2 mm spacers, and nothing may stand more than 2 mm below the shield's board. Under the shield, parts stay below 7.2 mm, the target lid's inner ceiling (11 mm less the 2 mm spacers, less the 1.8 mm lid), except under its openings. The headers stay male and shrouded, so a ribbon still serves a remote shield. Under the shield, nothing stands taller than the standoff height.

- **J_SHIELD_IO**: the 26 raw IOs (FPGA 3.3 V LVCMOS, 33 Ω series, ESD at the header) in a ground, IO, IO, ground pattern (grounds on pins 1, 4, …, 37 and 40): conductor n = pin n, so every IO has a ground on one side in the ribbon. IO14 (pin 23) reaches the PLL 2 input of the FPGA: a shield can bring a clock there.
- **J_SHIELD_SVC**: services, then power.

| Signal | Role |
|---|---|
| SYNC_IN / SYNC_OUT | Cross-triggering (FPGA). SYNC_OUT stays low with no edge while the FPGA is unconfigured |
| SHIELD_OE_N | Global enable of the shield output drivers (FPGA), pulled up on the probe (4.7 kΩ): off at power-up, on reset, when the host goes silent |
| I²C + ID EEPROM | I²C master in the FPGA, 2 kΩ pull-ups to +3V3_OUT. Shield detection and **descriptor**: role of each IO (functional name, interface type), limits, power budget. The library and the MCP server expose these names with no specific firmware |
| Secondary SWD | Second SWD engine in the FPGA: the probe programs the shield MCU, if any, with no external tool |
| UART | UART in the FPGA: console of the shield MCU, tunnelled to the host |
| SHIELD_RESET_N, SHIELD_PRESENT_N | Reset (open drain) and detection (tied to ground on the shield) |
| +3V3_OUT ×2, +5V_OUT ×4 | 0.5 A per pin at the eFuse ceilings |
| VIN_EXT ×2 (VIN_EXT_SH) | VIN_EXT through F2 (2 A, 63 V, decision of 2026-12-12), then F1 and D1, both ways: shield supply into the probe (~1.3 A max: probe and full VIN_BUS at 12 V), or J1 to the shield through F1 and F2. **Shield rule**: a shield draws or feeds at most ~1.3 A on these two pins; F2 (12H1200C: 100 % for 4 h, 250 % opens within 5 s) opens on a ribbon short from either side |

Signals on even pins 2–22, a ground on each odd pin; rail groups separated by a column of grounds (pins 25–26, 31–32), VIN_EXT last with a ground as its only ribbon neighbour.

**Crossed ribbon** (the services cable on the Bornier header or the reverse), J11 and J12 being the same part; J10 takes no 34-way ribbon:

- 3V3_OUT comes on when SHIELD_PRESENT_N goes low, budgeted by the firmware to a few mA until a valid descriptor is read on the shield I²C: it powers the ID EEPROM. 5V_OUT stays off until then. On the Bornier header, the shield I²C pins face CS lines: no descriptor, no 5V_OUT; 3V3_OUT pin 23 meets a ground there, and the eFuse trips and flags it;
- VIN_BUS and +3V3_BUS faults are limited by their switches; the other lines are 3.3 V logic on both sides, behind series resistors;
- a shield cabled to the Bornier header J12 puts its grounds on RB_CS0, RB_CS2, RB_CS4 and RB_LATCH, its PRESENT_N on RB_MOSI and its +5V_OUT input on RB_OE. Firmware rule: CS, OE, LATCH, SCK and MOSI stay high-Z until a module descriptor has been read on the bus I²C, and the bus is given up if BUS_3V3_FLT falls;
- silkscreen names each header; a second key would need a different part.

## Power

### Sources

Four sources ORed by ideal diodes into VSYS (4.5–24 V). A single wide-input buck makes +5V, from which the logic and shield rails are derived; the VIN_BUS boost is fed straight from VSYS:

```
USB-C PD VBUS (5–20 V) ── MX74700T ─┐
USB-C HS VBUS (5 V)    ── MX74700T ─┤  (after the Q11 soft start)
PoE module (12 V)      ── MX74700T ─┼── VSYS ─┬─ LMR33630 ── +5V ───┬── TLV62569 ── +3V3      (probe)
VIN_EXT (10.8–24 V)    ┬─ MX74700T ─┘ SMBJ24CA│  (36 V, 3 A)        ├── TLV62569 ── +3V3_AUX ─── eFuse ── 3V3_OUT (shield)
                       │                      │                     ├── TPS63020 ── TGT_VSUP 1.65–5.04 V (target, STDC14 pin 1)
                       │                      │                     └── eFuse ── 5V_OUT (shield, if VSYS ≥ 6 V)
                       │                      └─ LM5155 boost ── 24 V ──┐  (disabled in hardware
                       └── MX74700T ────────────────────────────────────┴── VIN_BUS switches     when VIN_EXT is present)
```

+3V3 also feeds the FPGA rails: two TLV62569 for **+1V1** (VCC) and **+2V5** (VCCAUX, through a ferrite), see "FPGA supply and configuration"; an ME6211 LDO makes the 1.8 V of the USB3320C from +5V. The 1.2 V rail of the iCE40 is gone.

**VIN_EXT is limited to 24 V** (Archet runs on a bench, from a stable supply; 12 or 24 V nominal as on Bornier). A 5 A fuse (12H1500C) then the SMBJ24CA TVS protect it. The TVS is bidirectional: a reversed supply only meets the MX74700T (anode −90 V) instead of conducting through the TVS. It starts conducting at 26.7 V and clamps at 38.9 V: below the 40 V of the TPS27S100 and the 45 V of the LM5155.

- **Priority: highest voltage wins**, with no control logic: VIN_EXT 24 V > PD 15–20 V > PoE 12 V > USB 5 V in the usual cases. A forced priority would need back-to-back FETs per source (an ideal diode with EN low still conducts through the body diode of its FET); none of the cases below justifies it. The firmware identifies the active source from the ADC inputs (VIN_EXT, PD VBUS, PoE 12 V, HS port CC) and the VSYS INA226, and derives the budget from it.
- **One ideal diode per source**, both USB ports included: a sink P-MOS alone would back-feed the host VBUS through its body diode as soon as VSYS exceeds 5 V.
- **MX74700T** (Wuxi Maxin Micro, C22468156): pin-compatible with the TI LM74700 (same KiCad symbol and SOT-23-6), same figures (datasheet V10: V(AK REV) −17 mV max, tReverse 0.75 µs max, 2.37 A gate sink), anode ±90 V operating, cathode–anode 75 V; $0.41 against $2.61, 45,000 in stock. Simulated with the LM74700 figures (`oring.py`). VCAP 1 µF 50 V 0603 (0.1 µF minimum): ~0.5 µF left at the 12–13 V VCAP–ANODE bias. The 300 µA pump then needs ~22 ms to reach its 6.6 V UVLO at power-up, on the body diode meanwhile, as the simulations assume.
- **LMR33630 rather than TPS5430**: the TPS5430 needs 5.5 V and would not run on a 5 V USB port. 36 V, 1.5 × the 24 V maximum: the SMBJ24CA only clamps at 38.9 V at its full rated surge current (15.5 A), an EMC test case; on a bench it only conducts on hot-plug ringing, at low current, around 27–30 V. No basic or preferred buck fits (TPS54331: 28 V, too close to the TVS breakdown). Synchronous, it runs up to ~98 % duty: on 5 V USB, +5V is 4.6 V typical and 4.1 V worst case ([`hardware/sim/buck5.py`](../hardware/sim/buck5.py)), enough for the TLV62569 (2.5–5.5 V); 5V_OUT stays off.
- **+3V3_AUX separate from +3V3**: a shield or target short never pulls the probe rail down.
- **VIN_BUS**: VIN_EXT through a fourth ideal diode (U52 MX74700T + Q10, < 10 mW at 1 A; ~2 µA reverse leakage, where a Schottky would lift VIN_EXT_P from the boost output and fake a VIN_EXT), or the boost when VIN_EXT is absent. The boost enable is gated in hardware by VIN_EXT presence: with a 12 V VIN_EXT, the 24 V boost would otherwise take over.
- **Boost: LM5155 controller** (3.5–45 V input), external 60 V N-MOS, Schottky and sense resistor. Fed from VSYS, it takes the whole source budget: no detour through the +5V rail. Current sense sized for ~4 A peak: ~0.5 A at 24 V from 5 V, ~1 A (the two VIN_BUS pins) from 12 V and above. 10 µH inductor FXL1040-100-M (Isat 8.5 A), 15 mΩ sense, 24.5 V out, ~430 kHz; loop and switching simulated by `hardware/sim/boost.py`. Disabled, it passes VSYS to VIN_BUS through its inductor and diode: with a 20 V PD charger and a 12 V VIN_EXT, VIN_BUS is then fed by the charger, which the VSYS INA226 counts. The integrated MT3608B and SX1308 stop at 24 V input, with no margin; the TPS55340 has too little stock.
- **Switchover**: losing the active source falls back to the next one with no interruption, but the budget may collapse (VIN_EXT unplugged with a 10 W shield, fallback on a 500 mA USB port). The firmware watches the active source on the ADC and cuts 5V_OUT, 3V3_OUT and VIN_BUS within milliseconds; the host port's own protection covers the rest.

1. **VIN_EXT** (10.8 to 24 V), through the shield or a power terminal block: also powers the probe, including on Ethernet without PoE, and goes straight to VIN_BUS;
2. **PoE+** 802.3at class 4 (25.5 W at the PD), through an **integrated isolated SDAPO PD module**: DP5700-12V2A (24 W, documented 802.3at compliance); the DP9700 "at" is out of stock at JLCPCB (2026-11-25). To check:
   - TYP2-DET tells an at PSE (25.5 W) from an af one (13 W): a switch and 27 kΩ to VIN-, closed under a Type 2 PSE (the DP5700 copies the Silvertel Ag5700, datasheet §2.2.3, figure 4), carried to PG4 (POE_AT_N) by an optocoupler;
   - input circuit as in the datasheet: MB10S bridges on both pair sets, a 58 V TVS (SMBJ58CA, preferred part, in place of the SMAJ58A), RJ45 line-side centre taps on pins 7–10;
3. **USB-C, two ports**. A host port rarely gives more than 5 V (laptops included), so the 480 Mbit/s link and PD are split:
   - **J2, PD and FS**: STUSB4500 sink up to 20 V, D+/D− to the internal FS PHY (PA11/PA12): ROM DFU, or a 12 Mbit/s port for the firmware. The power input for a PD charger. The sink switch Q4 closes at attach on 5 V with a Miller soft start (C141 + R181, C134 1 µF): 0.27 A peak into VSYS, within the default current of a USB 2.0 port ([`hardware/sim/vbus_switch.py`](../hardware/sim/vbus_switch.py));
   - **J5, HS, 5 V only**: Rd 5.1 kΩ on both CC lines, D+/D− to the USB3320C. A self-biased P-MOS soft start (Q11, no driver) keeps the ~90 µF of VSYS under the USB 2.0 attach limit (10 µF / 50 µC): on 13 ms after attach, 88 mA peak ([`hardware/sim/usb_hs_inrush.py`](../hardware/sim/usb_hs_inrush.py)). D21 (gate to GND) re-arms it when VBUS falls: a hub cycling the port finds Q11 off again. The CC lines are averaged into PA6 (R7/R8 100 kΩ): 0.51 × vRd, < 0.34 V default USB, 0.34–0.63 V 1.5 A, above 3 A. The Rd seen by the source stays at 4.98 kΩ (4.59–5.61 kΩ allowed);
   - a PD controller on J5 too would cost ~$4 and a second I²C device for a case (a PD charger on the data port) that J2 already covers;
   - current advertised on CC without PD: 0.5 A on a USB-A port, 1.5 or 3 A on a USB-C port (up to 15 W);
   - **USB PD** (independent of the USB 2.0 data rate, goes through CC): up to 20 V on a charger, hence the "PD charger + Ethernet without PoE" case;
   - v1: standalone PD controller (STUSB4500 preferred, in stock; AP33772 low stock; CH224K out of stock), negotiating before the MCU boots; the H723 has no UCPD: the PD controller remains sole master of CC, driven over I²C;
   - on a 500 mA USB-A port, the probe runs without powering the target or the shield;
   - PDOs programmed in the STUSB4500 NVM: 5 V, 15 V, 20 V at the highest current the charger offers (up to 3 A, 60 W); the firmware reads the negotiated contract over I²C and takes it as the budget. Useful up to ~45 W: probe, 11.5 W of shield on +5V and a fully loaded VIN_BUS.

### Output to the shield

- **5V_OUT** and **3V3_OUT**, separate from VIN_EXT: no bidirectional rail.
- Two levels of limit: an eFuse per rail with a **fixed hardware ceiling** (5V_OUT 2 A, 3V3_OUT 1 A, set by resistor), and the **budget enforced by firmware** below it, from **INA226** monitors: VSYS (total drawn from the source, VIN_BUS and target included), 5V_OUT, 3V3_OUT, and TGT_VSUP for the target. On overrun the firmware disables the rail through the eFuse EN. The probe enforces the budget, it does not merely document it.
- Available budget = active source − measured VSYS power, capped by the +5V rail. It is exposed to the shield through an I2C register and to the host.
- A shield exceeding the probe budget **must** use its own supply and provide VIN_EXT. In that case, 5V_OUT is switched off.

### Power budget

Probe +3V3 rail, estimates to be confirmed against datasheets and on the prototype:

| Consumer | Typ. (mA) | Max (mA) |
|---|---|---|
| STM32H723, 550 MHz, Ethernet + USB HS + OCTOSPI active | 150 | 250 |
| USB3320C, HS active | 50 | 70 |
| LAN8742A, 100BASE-TX, line drivers included | 80 | 100 |
| ECP5 LFE5U-25F through its two bucks (90 %), static: VCC 77 mA at 1.1 V, VCCAUX 16 mA at 2.5 V, VCCIO 0.5 mA per bank (DS-02012 table 3.8) | 45 | *(to be validated: dynamic current not estimated)* |
| LEDs (STATUS, PASS, FAIL, LINK, spare, 2 RJ45), W25N01KV, THVD2450 | 25 | 50 |
| Crystals, INA226, EEPROM, translators (MCU side), pull-ups | 10 | 20 |
| **Total +3V3** | **≥ 360 (1.2 W)** *(to be validated)* | **490 + ECP5 (≥ 45)** *(to be validated)* |

+3V3_BUS (U44, ribbon modules) also draws from +3V3, up to its 616 mA limit: about 1.1 A plus the ECP5 dynamic current in the worst case, against the 2 A of the TLV62569 *(to be validated once the ECP5 consumption is estimated)*.

On +5V directly: buzzer (~95 mA during a beep), negligible against the 3 A rail.

Efficiencies: TLV62569 ~90 %, LMR33630 ~90 %, DP5700 91 % peak (DP5712 datasheet, typical). **Probe: 1.4 W typical, 2.1 W max at VSYS** (iCE40 board; the ECP5 static figures add ~15 mA on +3V3, ~0.06 W at VSYS; the maximum waits for its dynamic current *(to be validated)*). Target supply: 1 A max (5.6 W at VSYS at 5 V); 300 mA (1.7 W) reserved by default, anything above is taken from the shield and VIN_BUS share by the firmware.

The +5V rail is sized for 3 A (15 W, the LMR33630 rating; ~1.25 W of losses at 3 A at maximum RDS(on), +54 °C on the JEDEC 42.9 °C/W, ESOP-8 with exposed pad). After the probe and the target (~3.5 W on +5V), **11.5 W remain on +5V for 5V_OUT and 3V3_OUT**. VIN_BUS does not go through it: the boost draws on VSYS.

Remaining at VSYS after the probe and the target (3.8 W max), shared between the shield (≤ 11.5 W) and VIN_BUS:

| Source | Available at VSYS | Shield + VIN_BUS |
|---|---|---|
| USB-A 500 mA | 2.5 W | none: probe only, target not powered |
| USB-C 1.5 A (no PD) | 7.5 W | ~3.5 W (no 5V_OUT: +5V in dropout) |
| USB-C 3 A (no PD) | 15 W | ~11 W (no 5V_OUT) |
| USB PD 15–20 V | negotiated contract, up to 60 W | contract − 3.8 W |
| PoE af (12.95 W at the PD) | ~11 W | ~7 W |
| PoE+ at (25.5 W at the PD) | ~22 W | ~18 W |
| VIN_EXT | supply rating, configured | shield ≤ 11.5 W; VIN_BUS straight from VIN_EXT, 2 × 525 mA (378–672 mA at the corners) |

Under an af PSE (TYP2-DET open) the probe takes the 13 W budget. This table is to be published in the shield documentation.

### Power simulations

Scripts in [`hardware/sim/`](../hardware/sim/), run with KiCad's Python (ngspice through `ngs.py`, or datasheet equations at the tolerance corners). Each one asserts its pass criteria.

| Script | Checks | Result |
|---|---|---|
| `vbus_switch.py` | Q4 (AO4407A, VDMOS fitted to the datasheet) turn-on into VSYS, hot plug, PD 5 → 20 V | 0.27 A peak at 5 V, VSYS in 1.7 ms (3 A with C134 alone, 6.6 A bare gate); 1.5 A at 20 V (×10 inside the SOA); 5 V hot plug keeps Vgs at −0.42 V, a 20 V one (non-compliant source) −1.8 V and 40 mA; 2.5 A on the PD step |
| `usb_hs_inrush.py` | J5 attach through the Q11 soft start (1 and 50 µs edges, 0.35 A load); VBUS dropouts of 1–10 ms (hub port cycled, cable out) | 5.6 µC in the first ms (50 µC allowed), Vgs −0.66 V at attach (VGS(th) −1.3 V), on after 13 ms, 90 mA peak (396 mA loaded), final Vgs −3.9 V; 6–13 µC back from a dropout (400–670 µC without D21) |
| `oring.py` | MX74700T handover, PD step with PoE feeding, VIN_EXT shorted | USB-C pulled: VSYS ≥ 11.9 V on PoE; 2.2 A back into PoE for < 1 µs; short: ~120 A reverse for < 1 µs (IDM 156 A), 31 V on the drain |
| `buck5.py` | LMR33630 ripple, peak and valley vs limits, COUT vs eq. 6, dropout | peak 3.7 A at 36 V with L −20 % (ISC 3.85 A min); 3.38 A available; 61 µF effective vs 60–65 µF; ±5 % on a 2 A step |
| `sequence.py` | iCE40 VCC/VCCPLL → SPI_VCCIO1/VPP_2V5, USB3320 VDD18 → VDDIO | VCCPLL ≥ 0.65 V when +3V3 starts (0.5 V required); +1V8 up first. **Obsolete for the iCE40 part**: the ECP5 sequencing (+1V1, +2V5 from +3V3) is not simulated |
| `efuse.py` | TPS259531, TPS2553, TPS27S100B limits and start-up | 202 mA into 470 µF at 0.42 V/ms; +3V3_BUS charges 107 µF without limiting |

Layout rules from these: **C8 at the Q1 drain** and **C121 at the Q10 drain** (without a local capacitor the drain rings to 83 V on a VIN_EXT short, MX74700T cathode–anode 75 V).

Residual points:

- Both shield rails at their maximum limits (2.19 A + 1.12 A) plus the probe and the default target draw 3.7 A from a buck guaranteed for 3.38 A. The 11.5 W shield share is a firmware rule, enforced on INA_ALERT.
- The ECP5 rails ramp at 1.4 V/ms (+1V1) and 3.1 V/ms (+2V5) from the TLV62569 soft start, inside the 0.01–10 V/ms of DS-02012; while +3V3 itself rises, the 2.5 V converter may track it at 100 % duty. Not simulated.

### Safety rules for shield design

- The probe puts all shield IOs in high impedance at power-up, on reset and when the host goes silent. The shield guarantees its safe state with pull resistors. SHIELD_OE_N is pulled up to the probe +3V3 (R29, 4.7 kΩ against the ECP5 configuration pull-down), not to +3V3_OUT: a self-powered shield stays disabled while +3V3_OUT is off. Its OE_N input must accept 3.3 V while unpowered (Ioff buffer), 0.7 mA at most.
- Overcurrent shutdown is **local and in hardware** on the shield. It never depends on the link with the probe.
- The ≤ 10 µs shutdown on a real-time rule is commanded by the FPGA rule engine, through a raw IO.

### Accepted limits and firmware rules

From the schematic review of 2026-11-27:

- **+5V and 5V_OUT on a 5 V USB source** sit at 4.1–4.6 V (cable drop, buck in dropout at 98 % duty); 5V_OUT stays off there anyway.
- **TGT_VSUP** ceiling 5.04 V nominal, 4.90 V worst case (buffered DAC range), floor 1.65 V (translators).
- **TVS clamp**: the SMBJ24CA clamps at 38.9 V only at its full surge current, above the 36 V of the LMR33630; accepted for a bench supply (see Sources). On J2 it starts conducting at 26.7 V, under the 28 V absolute maximum of the STUSB4500 VBUS pin only at low current: only a faulty charger gets there.
- **Two USB ports at 5 V**: both feed VSYS through their ideal diodes and either can carry the load. The firmware budgets the smaller of the two announced currents (STUSB4500 contract on J2, CC level on PA6 for J5).
- **TGT_VSUP 1 A and STOP** are firmware limits (INA226 alert, GPIO). A hung MCU is reset by the IWDG; the PE3 pull-down (R60) then turns U25 off.
- **PoE MPS**: R14 loads the 12 V output with 12 mA (DP5700 minimum 10 mA), only ~4 mA at 48 V on the PSE side against the 10 mA 802.3 maintain power signature. To measure on the prototype with VIN_EXT winning the OR-ing: if the PSE drops power, the fallback to PoE is no longer seamless.
- **IMON** of the VIN_BUS switches saturates above ~1 A total; the fault level (2.15–2.45 V at PF7) stays distinct.
- **SWCLK, TDI and UART_TX** are driven by their translators while their DIR is high. Port released (DIR low) or FPGA unconfigured, the B side is an input and must not float (SN74LVC1T45 / SN74LVC2T45, recommended operating conditions note 3): 100 kΩ hold SWCLK low (SWD idle) and TDI, UART_TX and nRST (the U54 read-back input) high to TGT_VCC (R255–R258).
- **RS-485**: no fail-safe bias on the probe. The THVD2450 receiver reads an idle or open bus as high; other nodes may still need the bias of a terminated node.
- **Back-powering rule**: the firmware keeps every line to the Bornier bus low or high-Z while +3V3_BUS is off, and every shield line while +3V3_OUT is off. The pull-ups already go to those rails, not to +3V3.

## Software principle

- The probe firmware is a **generic tunnel** to the shield: register access and streams. It knows no shield in particular.
- A shield's logic lives in its optional MCU and in a host-side driver, selected by the ID EEPROM.

## MCU choice

Surveyed from ST's open pinout database (`STMicroelectronics/STM32_open_pin_data`, CubeMX XML), 2026-11-25. Non-BGA packages only:

| Part | Package | IO | Ethernet | USB HS | Spare xSPI for the FPGA | JLCPCB stock |
|---|---|---|---|---|---|---|
| STM32H7R3/S3 V8T6 | LQFP-100 | 67 | **no** | integrated PHY | no | 16 |
| STM32H7R3/S3 Z8T6 | LQFP-144 | 98 | yes | integrated PHY | no | 0 |
| STM32H7R3/S3 I8T6 | LQFP-176 | 119 | yes | integrated PHY | no | 0 to 2 |
| STM32H7R7/S7 I8T6 | LQFP-176 | 118 | yes | **no (FS only)** | yes | 3 to 5 |
| **STM32H723ZGT6** | **LQFP-144** | **114** | **yes** | **external ULPI** | **yes** | **~330** |

The real criterion is **a spare xSPI for the FPGA**. An H7R/S only has 64 KB of flash: its firmware occupies one xSPI (XIP), so two are needed, which no non-BGA package offers together with Ethernet and USB HS (short of running the firmware from RAM, on an out-of-stock package). The H723 has 1 MB of internal flash: a single OctoSPI is enough, for the FPGA; the second one stays spare. It costs a ULPI PHY (USB3320C, 13 pins, in stock). Since 2026-12-11 the FPGA link is the FMC, which the H723 also has; OCTOSPI1 serves the NAND, OCTOSPI2 is unused. BGA options (ECP5 BG256, H7R3 TFBGA225, 6-layer board) were costed and set aside on the same day: ECP5 in TQFP-144, H723 in LQFP-144 with the USB3320C.

### Fixed pins (H723ZGT6, checked conflict-free)

| Function | Pins |
|---|---|
| ULPI | CK PA5, STP PC0, DIR PC2_C, NXT PC3_C, D0 PA3, D1 PB0, D2 PB1, D3 PB10, D4 PB11, D5 PB12, D6 PB13, D7 PB5 |
| RMII | REF_CLK PA1, MDIO PA2, MDC PC1, CRS_DV PA7, RXD0 PC4, RXD1 PC5, TX_EN PG11, TXD0 PG13, TXD1 PG14 |
| FMC → ECP5 | AD0–AD15 PD14, PD15, PD0, PD1, PE7, PE8, PC12, PD2, PE11–PE15, PD8–PD10; CLK PD3, NOE PD4, NWE PD5, NE1 PC7, NWAIT PC6, NL PB7 |
| PPS (PTP) → ECP5 | PG8 (PTP correction in "coarse" mode: "fine" mode corrupts the flexible PPS interval, ES0491 §2.24.9) |

Consequences: TX_EN and TXD on port G (PB11–PB13 are taken by ULPI); DAC1_OUT2 (PA5) lost, DAC1_OUT1 (PA4) remains; ULPI DIR and NXT only exist on PC2_C/PC3_C. These are dual pads: the direct ADC input (`_C`) is connected to the digital pad PC2/PC3 through an analog switch (SYSCFG_PMCR bits PC2SO/PC3SO), which must be closed at boot for the digital function. ST states ULPI is supported on all packages through this path (ST forum, moderator, January 2026), with a **1 mA** limit on `_C` pins; ST recommends the UFBGA144, which brings PC2/PC3 out directly (excluded: BGA). DIR and NXT are inputs on the MCU side, the limit is not reached in operation. Precautions:

- never configure PC2/PC3 as outputs;
- PHY and MCU on the same 3.3 V (no current injection if one is powered without the other);
- PHY held in reset by the MCU until the switch is closed and the pins are configured;
- IO compensation cell enabled, VERY_HIGH speed (ST recommendation);
- software workaround for the boot lockup reported on H750 (STP, DIR, NXT stuck high; released by toggling PC2SO).

Residual risk: reports of dead ULPI PHYs on H723/H750 with no established cause. To be validated on the prototype; fallback: USB FS (CMSIS-DAP compatibility) and Ethernet for performance.

Errata (read 2026-11-25): ES0491 rev 9 (H72x/73x) has no entry on `_C` pins or on ULPI; its only OTG_HS entry concerns host mode through a hub. The 1 mA limit comes from ES0445 rev 7 (H747, §2.3.10), which classifies it as a documentation erratum: "current sunk or sourced by Pxy_C pins is limited to 1 mA when the analog switch … is closed", with no workaround required. Same erratum: no Ethernet MII on these packages, RMII only (our choice).

### Pin assignment (114 IO)

Source of truth: [`hardware/mcu-pins.csv`](../hardware/mcu-pins.csv) (pin, signal, net, group), checked against ST's CubeMX XML (pin exists, signal available on it, no duplicate pin, signal or net). **114 assigned, none spare.**

| Group | IO | Pins |
|---|---|---|
| ULPI + PHY reset | 13 | fixed above, ULPI_RST PA8 |
| RMII + PHY reset | 10 | fixed above, PG6 reset (no IRQ: REF_CLK Out mode, link polled over MDIO) |
| FMC to the FPGA | 22 | fixed above |
| FPGA: slave SPI configuration (SPI3, SN, PROGRAMN, INITN, DONE), MCO2, PPS, PPS loopback, IRQ | 11 | PC10, PB2, PB4, PD11, PD6, PC11, PG5, PC9, PG8, PA0, PG3 |
| MCU debug and recovery: SWD, SWO, ROM DFU (USB FS), console UART8 | 7 | PA13, PA14, PB3, PA11, PA12, PE0, PE1 |
| HSE 25 MHz | 2 | PH0, PH1 |
| Bornier bus: SPI2, CS0–CS5, I2C2, IRQ, LATCH, OE | 14 | PA9, PB14, PB15, PF2–PF4, PG0, PG1, PG10, PF1, PF0, PC8, PA15, PF15 |
| Bornier power: VIN_BUS1/2 and 3V3_BUS enables, 3V3_BUS fault, boost | 5 | PG2, PG9, PE4, PE5, PE6 |
| Power: internal I2C4, PD and INA alerts, eFuse enables and faults, target supply enable and setpoint (DAC), PoE at | 11 | PD12, PD13, PC13, PC14, PD7, PE10, PC15, PG12, PE3, PA4, PG4 |
| Analog: VTref, VIN_EXT, VBUS, PoE 12 V, HS port CC, VIN_BUS, VIN_BUS current | 7 | PF11–PF14, PA6, PF5, PF7 |
| User interface: FAIL (TIM1_CH3), STOP | 2 | PA10, PG7 |
| External NAND flash (OCTOSPI1) | 6 | PF10, PF8, PF9, PE2, PF6, PB6 |
| Field bus: FDCAN1/UART4, CAN/RS-485 select, RS-485 DE | 4 | PB8, PB9, PE9, PG15 |

No spare MCU pin (114/114, `pincheck` 0 error). To fit the FMC (decision of 2026-12-11), the shield services, the target nRST readback and GO, PASS, STATUS and the buzzer moved to the FPGA, and the bornier keeps six CS.

Choices made at assignment:

- **ECP5 configured in slave SPI over SPI3** (CCLK PC10, MOSI PB2, MISO PB4), a dedicated SPI not shared with the FMC; SN, PROGRAMN, INITN and DONE on GPIOs. Details in "FPGA supply and configuration".
- **USB3320C**: the C variant (not the USB3300) because RESETB low suspends it with every ULPI output high-Z, CLKOUT included (PA5 is SPI1_SCK of the ROM bootloader); RESETB has no internal pull, R33 holds it low. External 1.8 V from an ME6211C18 LDO on **+5V**, so VDD18 rises before +3V3 (absolute maximum: VDDIO 0.7 V while VDD18 is off). 24 MHz 3.3 V CMOS oscillator on REFCLK, XO open (decision of 2026-12-12; DS00001792F § 5.4.2: square wave up to 3.6 V), REFSEL[2:0] tied high; VBUS sensed through RVBUS 10 kΩ (VBUS_HS_CONN, the J5 port, 5 V; 20 V by mistake); ID tied to +3V3 (device only).
- **LAN8742A**: REF_CLK Out mode (nINTSEL low through 10 kΩ): its own 25 MHz crystal, 50 MHz REF_CLK driven to PA1, since MCO1 (PA8) is taken. nINT is then unavailable, and the link state is polled over MDIO. R42 (10 kΩ) holds nRST low until PG6 drives it; the straps are latched at that edge and left to the internal pulls (MODE = 111, PHYAD = 0, REGOFF low: internal 1.2 V regulator). 49.9 Ω terminations to the centre tap, fed from +3V3 through a ferrite bead; RBIAS 12.1 kΩ 1 % (12 kΩ + 100 Ω in series, palette values); MDIO pull-up 1 kΩ. RJ45 LEDs: anodes driven by LED1/LED2 through 120 Ω (~9 mA), cathodes to GND.
- **Three I²C buses**: internal (I2C4 on PD12/PD13: STUSB4500, INA226), Bornier (I2C2 on PF1/PF0), shield (I²C master in the FPGA). An external bus fault (ribbon cable, unknown shield) never cuts the power management.
- **CS0–CS5 on PF2–PF4, PG0, PG1, PG10**: six direct CS (decision of 2026-12-11), CS6–CS11 of the ribbon not wired.
- **LATCH on TIM2_CH1 (PA15)**, 32-bit timer; its phase is reset every PTP second by ETH PPS, TIM2 internal trigger ITR4 (RM0468 table 355, slave reset mode), with no wire. The PPS (PG8) is also looped back through R175 to TIM5_CH1 (PA0, 32-bit) for an input capture of its edge: TIM2_CH1 is taken by LATCH, and ETR is no capture input.
- **FPGA reference clock on MCO2 (PC9)**, from PLL2P: frequency chosen in firmware, same crystal as the MAC.
- LSE unused: PC13–PC15 (low-speed pads, 3 mA) only carry slow inputs (PD alert, INA alert, 5V_OUT eFuse fault).
- JTAG disabled (SWD only): PA15 (BUS_LATCH) and PB4 (SPI3 MISO) are regular pins. PB4 (NJTRST) keeps its pull-up from reset until the firmware reconfigures it: harmless on an MCU input whose FPGA pin (46, MISO) is pulled high during configuration anyway.

### Programming a board with no debug probe

Goal: someone who receives an Archet and owns no debug probe can still program it. A blank H723 does not start the ROM bootloader on its own (AN2606 pattern 10: BOOT0 high only, no empty-flash check), so BOOT0 must be raised in hardware.

- **GO is also BOOT0**: SW2 pulls GO_BTN to +3V3 (R68 pull-down), and R24 (1 kΩ) carries it to BOOT0 (R21 22 kΩ pull-down: 3.16 V). BOOT0 is only sampled at reset, so the button keeps its GO role once the firmware runs (GO_BTN is read by the FPGA, pin 41, D4, which has no pull during configuration): GO is active high (rising edge), and GO held at power-up or reset enters the ROM bootloader. No separate BOOT0 button.
- **J2, USB-C PD/FS port, on PA11/PA12** (ROM DFU). Any USB host powers the board through it (5 V, 150–250 mA in the bootloader). GO held at plug-in, then STM32CubeProgrammer or `dfu-util`. In normal use J2 is a 12 Mbit/s port for the firmware. The FS PHY and ULPI share the one OTG_HS controller: one or the other at a time.
- **J6, console terminal** (decision of 2026-12-12): KF2EDGR-3.5-3P, the 3.5 mm pluggable family of J1, J9 and J15, at the board edge: GND, RXD (CONSOLE_RX, PE0, UART8 RX), TXD (CONSOLE_TX, PE1, UART8 TX). An external port, to a PC adapter, the target or another device of a HIL bench: 100 Ω in series and a TPD4E05U06 channel on each line. PE0 / PE1 are FT pins: 5 V is accepted while the probe is powered (DS13313 table 9); with the probe off the 100 Ω limits the current a 5 V TXD pushes in. The FTDI pads (BOOT0, VCC, RTS) and their parts (D8, R177, D9) are gone. Silkscreen CONSOLE, against FIELD on J9 (same family, same pole count). **No UART reaches the ROM bootloader** in F-cs6: the bootloader USART3 pins (PD8/PD9, AN2606 rev 71 table 143) carry FMC_AD13/AD14 and UART8 is not a bootloader interface. Programming without a probe goes through the DFU on J2; SWD stays on J4.
- **J4 (SWD)** remains the full recovery path.

**Bootloader interface selection.** The ROM polls every interface and keeps the first that shows activity (AN2606 rev 71, §62, figure 79): FDCAN frame, 0x7F on a USART, I²C address 0x5C, SPI synchronisation byte, then USB cable. AN2606 §4.4 asks for the RX lines of unused interfaces and D+/D− at a known level, no floating. The ROM also drives some pins as outputs. Survey of every ROM pin against its use on Archet:

| ROM interface | Pins (direction in the ROM) | Use on Archet | Condition |
|---|---|---|---|
| USART1 | PA10 RX (pull-up), PA9 TX | LED_FAIL, BUS_SCK | FAIL LED active low: the pull-up keeps it off and RX idle. TX drives BUS_SCK: the modules stay deselected by their CS pull-ups |
| USART2 | PA3 RX (pull-up), PA2 TX | ULPI_D0, RMII_MDIO | **ULPI PHY held in reset** by default (ULPI_RST pull), so D0 stays quiet |
| USART3 | PB11 RX, PB10 TX (pull-down) | ULPI_D4, ULPI_D3 | same: PHY in reset |
| USART3 | PD9 RX, PD8 TX (pull-down) | FMC_AD14, FMC_AD13 | **FPGA held cleared** (PROGRAMN pulled low): its pins are tristated with a weak pull-down, RX stays low. No longer usable as a bootloader port |
| I²C1 | PB6 SCL, PB9 SDA | FLASH_NCS, FIELD_TX | SCL held high by the NCS pull-up; SDA on the transceiver TX inputs, which nothing drives in the ROM: a start condition is not excluded *(to be validated)* |
| I²C2 | PF1 SCL, PF0 SDA | BUS_SCL, BUS_SDA | no other master on the Bornier I²C; +3V3_BUS is off (enable pulled low) *(to be validated: line levels with the bus supply off)* |
| I²C3 | PA8, PC9 | ULPI_RST, FPGA_REFCLK | PA8 pulled down (PHY in reset), PC9 into a tristated FPGA pin: no master, no match |
| SPI1 | PA5 SCK, PA7 MOSI, PA4 NSS, PA6 MISO (output) | ULPI_CK, RMII_CRS_DV, TGT_VSET, CC_HS_SENSE | **both PHYs in reset**: no clock on ULPI_CK, CRS_DV weakly high (MODE2 strap pull-up). MISO high drives the CC lines through R7/R8 (≤ 30 µA each): the source still sees Rd (attach below 2.6 V), and the CC reading only matters once the firmware runs |
| SPI3 | PC10 SCK, PC12 MOSI, PA15 NSS, PC11 MISO (output) | FPGA_CCLK, FMC_AD6, BUS_LATCH, FPGA_INITN | CCLK goes to the FPGA, which ignores it while SN is high (R184). NSS has no pull while +3V3_BUS is off; a false detection still needs a sync byte clocked on SCK, which only the MCU drives *(to be validated)*. MISO driven onto INITN, which the FPGA pulls low during initialisation: the contention is bounded to 3.3 mA by R252 (1 kΩ in series at PC11) |
| SPI4 | PE12 SCK, PE14 MOSI, PE11 NSS, PE13 MISO (output) | FMC_AD9, FMC_AD11, FMC_AD8, FMC_AD10 | FPGA cleared: its pins are tristated with a weak pull-down, so no clock; MISO drives a tristated pin *(to be validated)* |
| FDCAN1 | PD0 RX, PD1 TX (output, recessive high) | FMC_AD2, FMC_AD3 | FPGA cleared: no frame on RX, TX into a tristated pin. **No longer reachable from J_FIELD** (FDCAN1 of the firmware is on PB8/PB9) |
| DFU | PA11/PA12 | USB_FS_DM/DP (J2) | 100 kΩ pull-downs on D+/D−: known level when J2 is unplugged |

Rules that follow, for every later sheet:

- every part that can drive an MCU pin stays in reset until the firmware releases it: **USB3320C and Ethernet PHY in reset by a pull on their reset line**, ECP5 cleared by PROGRAMN pulled low (R27, 1 kΩ);
- every enable driven by the MCU (eFuses, target supply, boost, VIN_BUS, 3V3_BUS) has a pull to its off state: the MCU pins are high-Z in reset and in the bootloader;
- J5 (ULPI) and J2 (FS) are not used together while the ROM selects (AN2606 §4.4: no USB host on the DFU port while the other interfaces are polled).

## Sourcing (JLCPCB, surveyed 2026-11-25)

Unit price for 1 to 9 parts (first runs of 2 to 5 boards). Type: BASIC and PREF (preferred) carry no extended-part fee; ext = $3 per part number per order.

**Parts with no basic/preferred alternative**

| Function | Part | Code | Type | Stock | Price |
|---|---|---|---|---|---|
| MCU | STM32H723ZGT6 (LQFP-144) | C730146 | ext | 330 | $11.79 |
| FPGA | LFE5U-25F-6TG144C (TQFP-144), grade C for the first spin | C19979187 | ext, **consigned** | 0 at JLCPCB; ~170 at Mouser (2026-12-11) | $18.5–24 (Mouser, DigiKey, 2026-12-11) |
| PoE at module, 12 V | DP5700-12V2A | C22358555 | ext | 66 | $6.85 |
| PoE RJ45 (magnetics, centre taps, 600 mA per pair; the -114 is rated 350 mA) | ARJM11D7-104-AB-EW2 (through-hole) | C5554250 | ext | 64 | $3.72 |
| PD controller | STUSB4500QTR | C2678061 | ext | 5,587 | $2.84 |
| Ideal diode controller (×5: USB PD, USB HS, PoE, VIN_EXT, VIN_EXT to VIN_BUS), LM74700 pin-compatible | MX74700T | C22468156 | ext | 45,440 | $0.41 |
| VSYS → +5V synchronous buck (3.8–36 V, 3 A) | LMR33630ADDAR | C841384 | ext | 22,086 | $0.52 |
| Bucks (×4): +5V → +3V3 and +3V3_AUX; +3V3 → +1V1 and +2V5 (ECP5) | TLV62569DBVR | C141836 | ext | 486,606 | $0.07 |
| 24 V boost controller for VIN_BUS (external FET) | LM5155DSSR | C545416 | ext | 11,468 | $1.62 |
| 60 V N-MOS (×6: five ideal diodes, VIN_BUS boost), 8.1 mΩ | CSD18543Q3A | C840100 | ext | 2,253 | $1.03 |
| VIN_EXT terminal block, pluggable 3.5 mm, 8 A UL (plug KF2EDGK-3.5-2P, C440847) | KF2EDGR-3.5-2P | C441171 | ext | 13,956 (2026-12-12) | $0.05 |
| Shield VIN_EXT fuse F2, 2 A 63 V, 1206 | 12H1200C | C182310 | ext | 7,877 (2026-12-12) | *(to be validated)* |
| USB3320 reference, 24 MHz 3.3 V CMOS oscillator (no basic or preferred one) | OT2EL4C4JI-111OLP-24M (YXC YSO110TR) | C5203548 | ext | 36,458 (2026-12-12) | *(to be validated)* |
| Console J6 and field bus J9 terminals, pluggable 3.5 mm, 3 points (×2, plug KF2EDGK-3.5-3P, C440848) | KF2EDGR-3.5-3P | C441172 | ext | 5,602 (2026-12-12) | $0.07 |
| ULPI PHY | USB3320C-EZK-TR | C132156 | ext | 9,766 | $1.52 |
| VIN_BUS switch (40 V, 4 A) | TPS27S100BRRKR | C1849486 | ext | 3,448 | $1.57 |
| RMII PHY | LAN8742A-CZ-TR (variant LAN8720A-CP-TR C45223, $0.79) | C621424 | ext | 5,927 | $1.40 |
| Current measurement (×4 on I2C4: 5V_OUT 0x40, VSYS 0x41, 3V3_OUT 0x44, TGT_VSUP 0x45) | INA226AIDGSR | C49851 | ext | 40,449 | $0.67 |
| Shield eFuse (×2; 5.7 V clamp, auto-retry: the TPS259521 clamps at 3.8 V) | TPS259531DSGR | C2155674 | ext | 3,207 | $0.89 |
| Target supply buck-boost (1.2–5.5 V, 3 A switch) | TPS63020DSJR | C15483 | ext | 18,923 | $0.82 |
| 2.2 µH inductor, Isat 5 A (×5: target supply L4, the four TLV62569 bucks) | FXL0420-2R2-M | C167206 | ext | 204,237 (2026-12-12) | $0.11 |
| 10 µH inductor, Isat 8.5 A (×2: +5V buck L1, VIN_BUS boost L5; one line, decision of 2026-12-12) | FXL1040-100-M | C475915 | ext | 85,527 (2026-12-12) | $0.26 |
| TGT_VSUP shunt 50 mΩ 1 % (only basic: 100 mΩ thick film, ±800 ppm/°C, over the INA226 range at 1 A) | WSL1206R0500FEA | C844686 | ext | 7,475 | $0.31 |
| SWDIO_DIR buffer to STDC14 pin 2 | SN74LVC1G125DBVR | C23654 | ext | 184,728 | $0.07 |
| Target translators: SWDIO, UART TX (×2) | SN74LVC1T45DBVR | C7843 | ext | 256,161 | $0.08 |
| Target translators: SWCLK + TDI, SWO + UART RX, RTCK + nRST read back (×3) | SN74LVC2T45DCUR | C15741 | ext | 52,973 | $0.21 |
| Header and USB ESD, flow-through (×21: 20 Bornier + 37 shield + 12 target + 2 console lines, and D+/D− of J2 and J5 in place of two USBLC6-2SC6, decision of 2026-12-12) | TPD4E05U06DQAR | C138714 | ext | 28,195 (2026-12-12) | $0.10 |
| J_TARGET STDC14, 2 × 7 1.27 mm SMD | Samtec FTSH-107-01-L-DV-K | C5307809 | ext | 2,383 | $3.24 |
| J_PROG ESP-Prog, 2 × 3 2.54 mm | PZ254V-12-6P | C492420 | ext | 77,009 | $0.04 |
| USB-C 16-pin (×2: J2 PD/FS, J5 HS) | TYPE-C-31-M-12 | C165948 | ext | 437,460 | $0.19 |
| 1.8 V LDO (USB3320C VDD18, from +5V) | ME6211C18M5G-N | C236671 | ext | 26,442 | $0.06 |
| CAN FD transceiver (3.3 V supply) | TCAN3413DR | C22433320 | ext | 1,806 | $0.94 |
| RS-485 transceiver, 3.3 V half duplex, ±70 V bus fault | THVD2450DR | C2672621 | ext | 22,517 | $0.87 |
| Field bus RX mux (CAN / RS-485) | 74LVC1G157GW,125 | C135822 | ext | 10,352 | $0.21 |
| Field bus termination switch | MSK12C02 | C431540 | ext | 173,785 | $0.05 |
| Buzzer, passive magnetic, 2.7 kHz | MLT-8530 | C94599 | ext | 100,540 | $0.19 |
| Quad-SPI NAND flash 128 MB (standalone images, trace recording, bitstream), WSON-8 8 × 6 (decision of 2026-12-12; was the 256 MB W25N02KVZEIR, $8.73) | W25N01KVZEIR | C22472329 | ext | 10,040 (2026-12-12) | $5.07 |
| J_SHIELD_IO, IDC 2 × 20 shrouded | LAIL-SI-2.54-2X20P-ZC | C55118378 | *(to be validated)* | 703 (2026-12-11) | *(to be validated)* |
| Handler terminal, pluggable 3.5 mm, 8 points (plug C440853) | KF2EDGR-3.5-8P | C441177 | *(to be validated)* | *(to be validated)* | *(to be validated)* |

**Basic/preferred alternatives selected**

| Function | Part | Code | Type | Price |
|---|---|---|---|---|
| EEPROM | M24C02-WMN6TP | C7562 | PREF | $0.12 |
| Schottky (×4: buzzer flyback, Q11 soft start re-arm, two handler inputs) | 1N5819WS | C191023 | BASIC | $0.01 |
| 25 MHz crystal, ×2 (Y1 HSE, Y3 RMII PHY); the CL 10 pF variant X322525MMB4SI is extended only, so CL 12 pF stays (decision of 2026-12-12) | X322525MOB4SI | C9006 | BASIC | $0.09 |
| GO (also BOOT0) and STOP buttons | TS-1187A-B-A-B | C318884 | BASIC | $0.02 |
| Green LEDs (PASS, LINK) | KT-0805G | C2297 | BASIC | $0.02 |
| Yellow LEDs (STATUS, spare) | KT-0805Y | C2296 | BASIC | $0.02 |
| Red LED (FAIL) | NCD0805R1 | C84256 | BASIC | $0.01 |
| Logic-level N-MOS (×3: buzzer driver Q7, target nRST and IO0 Q5 / Q6), < 48 mΩ at VGS 2.5 V, VGS ±12 V | AO3400A | C20917 | BASIC | $0.08 |
| N-MOS for the VIN_EXT boost inhibit Q9 (its gate reaches ±12.4 V at the TVS clamp, above the ±12 V of the AO3400A) | 2N7002 | C8545 | BASIC | $0.02 |
| Buzzer series resistor, 22 Ω 1206 | 1206W4F220JT5E | C17958 | BASIC | $0.01 |
| Field bus termination and RJ45 LEDs, 120 Ω | 0402WGF1200TCE | C25079 | BASIC | $0.01 |
| VCCAUX ferrite, 120 Ω at 100 MHz, 50 mΩ, 2 A | BLM18PG121SN1D | C14709 | BASIC | *(to be validated)* |
| Optocouplers (×7: six handler, POE_AT_N; the PC817 of POE_AT_N replaced, decision of 2026-12-12) | LTV-817S-TA1-C | C109227 | BASIC | $0.07 |
| VIN_EXT and USB VBUS input TVS, bidirectional (×3: D1, D2, D7) | Hongjiacheng SMBJ24CA (was the extended C78416) | C19077579 | PREF | $0.05 |
| PoE input TVS, 58 V bidirectional (in place of the SMAJ58A, SMB footprint) | Hongjiacheng SMBJ58CA | C19077592 | PREF | $0.06 |
| 24 V dual ESD, SOT-23 (×3: field bus in place of the NUP2105L, CC lines of J2 and J5 in place of the ESDA25W) | H24VNT2B | C20615827 | PREF | $0.06 |
| 8.06 kΩ as 8.2 kΩ ∥ 470 kΩ (USB3320C RBIAS, +5V feedback), 12.1 kΩ as 12 kΩ + 100 Ω (LAN8742A RBIAS), 500 Ω as 1 kΩ ∥ 1 kΩ (crystal RS), 47.47 kΩ as 47 kΩ + 470 Ω (+2V5 feedback): palette values in place of four extended resistors (decision of 2026-12-12) | 0402WGF8201TCE, 0402WGF4703TCE, 0402WGF1202TCE | C25924, C25790, C25752 | PREF, PREF, BASIC | $0.001 |

The basic/preferred library (≈ 1,600 parts, mostly passives) has nothing for: PHY, ULPI, PoE, PD, USB-C, RJ45, variable-voltage translators (only the LVC4245A, with fixed port voltages), ideal diode, eFuse, load switch, current measurement, high-side switch. Discrete substitutes (AO3401A P-MOS rated 30 V with no margin, Schottky dissipating ~1 W at 2 A, LM358 + shunt) cost more in quality than they save.

Out of stock on 2026-11-25: DP9700-AT, DP83825IRMQR, CH224K.

**Cost per board (excluding PCB, assembly and the three IDC headers)**

| | 2 boards | 5 boards |
|---|---|---|
| Active parts | ~$65–70 | ~$65–70 |
| Passives and small connectors | ~$10 | ~$10 |
| Extended-part fees (46 extended lines × $3 = $138 per order) | ~$69 | ~$28 |
| **Total** | **~$144–149** | **~$103–108** |

Fee count from the BOM of 2026-12-12 (`hardware/gen/circuit.py`, one line per LCSC code, library type from the JLCPCB API): 99 lines, 46 extended, 44 basic, 9 preferred; the decisions of 2026-12-12 took it from 105 lines and 57 extended. The former "~23 parts" predated the ECP5 board.

Survey of 2026-11-25 for the iCE40 board (~$63 of active parts), updated by the FPGA alone: iCE40 ($12.67) out, ECP5 ($18.5–24) in, two TLV62569 in, the 1.2 V LDO out. The handler, the 2 × 20 header, the extra translator and ESD parts, the fee count and the fee on a consigned part are *(to be validated)*.

Fixed costs (PCB, assembly setup, stencil) are also divided by the run size. Consequences:

- order 5 boards: JLCPCB makes at least 5 PCBs, the extra 3 cost ~$200 in parts;
- hand-solder through-hole parts (RJ45, three IDC headers): no through-hole assembly to pay for;
- passives are pooled into a short palette (`hardware/gen/circuit.py`, 99 BOM lines on 2026-12-12): a new value or size needs a reason;
- each extended part removed saves $1.50 per board on a run of 2: take the alternatives above, without bending the design;
- reserve the PoE module and PoE RJ45 in JLCPCB parts inventory as soon as the schematic is frozen; the ECP5 is not stocked by JLCPCB: order it from Mouser or DigiKey and consign it. Grade I (LFE5U-25F-6TG144I, −40 to 85 °C, same footprint) is the production target.

To check: no fee for preferred parts in Standard assembly (granted in Economic).

## Open items


- **Bank 3 A/B pairs at power-up** (FIELD_TX / RS485_DE): their behaviour while the rails rise is to be measured on the first spin; nothing changes on the schematic (decision of 2026-12-12).
- **Handler input filter**: debounce and glitch filtering in the gateware *(gateware task)*; `tgt_detect_n` becomes an inout of the gateware top (GNDDetect driven low on firmware request).
- **Firmware rules from the schematic**: WAITPOL = 0 (NWAIT active low, held high by R259 before DONE); PROGRAMN low longer than tINITL, then INITN high before a new pulse.
- **FMC at 100 MHz** (PLL 2 on FMC_CLK, continuous clock, phase setting): met in simulation, proven by no measurement. **NWAIT hold** (2.5 ns) relies on the minimum clock-to-out of the ECP5, which Lattice does not specify: to measure on the prototype (probe pads on FMC_CLK, NE1, NWAIT, AD0).
- **ROM bootloader on SPI3** (PC10 FPGA_CCLK, PC12 FMC_AD6, PA15 BUS_LATCH as NSS, PC11 FPGA_INITN as MISO): risk of false detection not evaluated; contention on INITN bounded to 3.3 mA by R252. Also I²C1 (PB6/PB9) and I²C2 levels in the ROM, see the bootloader table.
- **ECP5 dynamic current** not estimated: +3V3 budget and the 2 A of its TLV62569 to confirm. The TLV62569 ramps and the ECP5 sequencing are not simulated (`sequence.py` still models the iCE40).
- Bitstream location not decided (NAND with two copies and a CRC, or the internal flash); the 698 KB measured against the 5.42 Mbit (~680 KB) of TN-02039 to explain.
- ULPI DIR / NXT series resistors (R244, R245, 100 Ω on the schematic): value awaits ST's answer on PC2_C / PC3_C.
- Board file, placement and enclosure to redo for the ECP5 schematic (outline 170 × 110 mm, J10 in 2 × 20, J15, FPGA supplies); shield-side header for J10 to choose.
- Module EEPROM choice and descriptor format (shared with Bornier).
- Shield descriptor format.
- Future of the earlier Archet harness schematic (HV/LV channels, RS-485, DAC): first generic shield?
- TGT_VSUP: TPS63020 behaviour when a target back-drives its output, to measure on the prototype (load disconnect in shutdown, §7.3.3; no sinking in power save).
- Power budget figures to confirm against datasheets (H723 at 550 MHz, LAN8742A, DP5700 efficiency) and on the prototype.
- **FPGA capacity**: the whole gateware ([`fpga/gateware`](../fpga/gateware/README.md)) fits the LFE5U-25F with every clock met (system clock **25 MHz**, decision of 2026-12-08); block RAM (50–54 of 56) and the two PLLs are the limits. The iCE40UP5K (8,851 logic cells needed for 5,280) and the Spartan-6 XC6SLX9 (99 % of the slices, closed toolchain) did not hold.
- **JTAG TCK limited to 25 MHz** (accepted 2026-12-08, when TDO shared the SWO pin). TDO now has its own FPGA pin (139) on the SWO wire: whether TCK can go higher is *(to be validated)*.
- `Frequency` with a decimal value (`137.5MHz`) to check with the router.
- Transport protocol: [`docs/protocol.md`](protocol.md) (draft); framing of the host streams to align with Maestro.
- Field bus termination switch reachable once the case is drawn. (The ROM bootloader over CAN is gone with the FMC.)
- Standalone image format and recipe (target, algorithm, option bytes, verification), shared with the host-driven path.
