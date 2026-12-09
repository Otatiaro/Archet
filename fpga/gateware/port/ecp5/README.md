# ECP5 fallback (LFE5U-25F-6TQFP144): area and timing measurement

The target is the Spartan-6 ([`../xc6s`](../xc6s/README.md)). The ECP5 in TQFP-144 is the
documented fallback: same package class, three densities with one footprint (12F, 25F,
45F), and a fully open toolchain (yosys and nextpnr, no licence, no private image). It was
out of stock at JLCPCB when this was measured (2026-12-09).

**This port is a measurement, not a working target.** `cells.v` maps the iCE40 primitives
to ECP5 ones; the DDR input cell (IDDRX1F) delivers its falling-edge sample half a cycle
later than the iCE40 one, and no bench runs this mapping. The pinout (`archet.lpf`) is
arbitrary: DDR IOs on the left and right banks, clocks on PCLK pins.

```
yosys -p "read_verilog -DXC6S -DSPRAM_AW=12 -DSWO_AW=13 -DNR=4 port/ecp5/cells.v ../swo/swo_rx.v rtl/lib.v rtl/qspi_slave.v rtl/spram_fifo.v rtl/uplink.v rtl/swd_engine.v rtl/swo_path.v rtl/uart.v rtl/rawio.v rtl/regs.v rtl/archet_top.v; synth_ecp5 -top archet_top -json build/ecp5/archet.json"
nextpnr-ecp5 --25k --package TQFP144 --speed 6 --json build/ecp5/archet.json --lpf port/ecp5/archet.lpf --seed 1
```

The `XC6S` define selects the clocks from a PLL (`xc6s_clocks`, provided here with an
EHXPLLL) and the SPRAM depth parameter, as for the Spartan-6.

## Results (yosys 0.71, nextpnr-ecp5, OSS CAD Suite 2026-12-04, 4 rules)

| Resource | Used | Available (25F) | |
|---|---|---|---|
| Logic cells (TRELLIS_COMB) | 5,817 | 24,288 | 23 % |
| Flip-flops | 3,313 | 24,288 | 13 % |
| Block RAM (DP16KD) | 31 | 56 | 55 % |
| IOs | 39 | 98 | |
| PLL | 1 | 2 | |

The same design would take 48 % of the logic of a 12F and 31 of its 32 block RAMs.

Maximum frequency over three seeds (worst), nextpnr timing, same-clock paths only:

| Clock | Target | Achieved |
|---|---|---|
| `qspi_clk` | 50 MHz | 92.0 MHz |
| `clk` | 25 MHz | 90.6 MHz |
| `clk_e` | 50 MHz | 100.0 MHz |
| `clk_r` | 68.75 MHz | 124.4 MHz |
| `clk_s` | 137.5 MHz | 509 MHz (not comparable: IDDRX1F hides the half-cycle path) |

Not covered: crossings between the PLL clocks (nextpnr reports them without a
constraint), IO timing, hold.
