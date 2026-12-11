// iCE40 cells used by the gateware, implemented with ECP5 primitives (LFE5U-25F).
//
// IO latencies of the ECP5 (measured on an LFE5U-25F by the Amaranth and Glasgow
// projects: amaranth vendor/_lattice.py, "fix OE phase for ECP5 DDR buffer", tested on
// hardware; glasgow gateware/iostream.py, DDR latency t1 = 3, t2 = 1):
//   ODDRX1F  D0 and D1 taken on a rising edge, driven two cycles later (two more pipeline
//            stages than an output register): D0 in the high phase, D1 in the low phase.
//   IDDRX1F  Q0 = sample of a rising edge, Q1 = sample of the falling edge that follows,
//            both presented on the next rising edge.
// The simulation models of port/ecp5/sim_prims.v follow these latencies.
//
// SB_IO emulation (PIN_TYPE as on the iCE40, see port/xc6s/cells.v):
//   - DDR input: D_IN_0 = Q0, D_IN_1 = Q1. On the iCE40 the fabric sees at a rising
//     edge the sample of the edge before (D_IN_0) and of the falling edge between
//     (D_IN_1); the ECP5 presents the same pair one cycle later.
//   - Every registered output whose enable is registered or absent, and every DDR
//     output, goes through an ODDRX1F and comes out exactly three cycles later than on
//     the iCE40; registered enables take three fabric registers and the output register
//     of the tristate path, so they keep their alignment with the data. The pins of
//     one port (SWCLK, SWDIO and its direction, TDI) therefore keep their relative
//     timing; the sample delay of the SWD engine grows by 8 half-cycles (6 out, 2 in).
//   - A registered output with an unregistered enable (shield IOs: the enable is
//     released by `armed` without a clock) keeps the latency of the iCE40: output
//     register of the pin (OFS1P3DX), enable straight to the buffer.
module SB_IO #(
    parameter [5:0] PIN_TYPE = 6'b000000,
    parameter [0:0] PULLUP = 1'b0,
    parameter [0:0] NEG_TRIGGER = 1'b0,
    parameter IO_STANDARD = "SB_LVCMOS"
) (
    inout  PACKAGE_PIN,
    input  LATCH_INPUT_VALUE,
    input  CLOCK_ENABLE,
    input  INPUT_CLK,
    input  OUTPUT_CLK,
    input  OUTPUT_ENABLE,
    input  D_OUT_0,
    input  D_OUT_1,
    output D_IN_0,
    output D_IN_1
);
    localparam [3:0] OT = PIN_TYPE[5:2];
    localparam HAS_OUT = OT != 4'b0000;
    localparam HAS_OE  = OT[3];
    localparam DDR_OUT = OT == 4'b0100 || OT == 4'b1000 || OT == 4'b1100;
    localparam REG_OUT = OT == 4'b0101 || OT == 4'b1101 || OT == 4'b1001;
    localparam REG_OE  = OT == 4'b1100 || OT == 4'b1101;
    localparam PIPE    = DDR_OUT || (REG_OUT && (REG_OE || !HAS_OE));
    localparam DDR_IN  = PIN_TYPE[1:0] == 2'b00 && (!HAS_OUT || HAS_OE);

    // output data
    wire dout;
    generate if (PIPE && DDR_OUT) begin : g_oddr
        reg d0 = 1'b0;                      // D_OUT_0 leaves half a cycle after D_OUT_1
        always @(posedge OUTPUT_CLK) d0 <= D_OUT_0;
        ODDRX1F oddr (.D0(d0), .D1(D_OUT_1), .SCLK(OUTPUT_CLK), .RST(1'b0), .Q(dout));
    end else if (PIPE) begin : g_oreg3
        reg d = 1'b0;
        always @(posedge OUTPUT_CLK) d <= D_OUT_0;
        ODDRX1F oddr (.D0(d), .D1(d), .SCLK(OUTPUT_CLK), .RST(1'b0), .Q(dout));
    end else if (REG_OUT) begin : g_oreg
        OFS1P3DX oreg (.D(D_OUT_0), .SP(1'b1), .SCLK(OUTPUT_CLK), .CD(1'b0), .Q(dout));
    end else begin : g_odir
        assign dout = D_OUT_0;
    end endgenerate

    // output enable, as T of the buffer (active low)
    wire t;
    generate if (!HAS_OE) begin : g_oe1
        assign t = !HAS_OUT;
    end else if (REG_OE) begin : g_oereg
        reg [2:0] e = 3'b000;
        always @(posedge OUTPUT_CLK) e <= {e[1:0], OUTPUT_ENABLE};
        OFS1P3DX treg (.D(~e[2]), .SP(1'b1), .SCLK(OUTPUT_CLK), .CD(1'b0), .Q(t));
    end else begin : g_oedir
        assign t = ~OUTPUT_ENABLE;
    end endgenerate

    // buffer
    wire din;
    generate if (!HAS_OUT) begin : g_ibuf
        IB ib (.I(PACKAGE_PIN), .O(din));
    end else if (!HAS_OE) begin : g_obuf
        OB ob (.I(dout), .O(PACKAGE_PIN));
        assign din = 1'b0;
    end else begin : g_iobuf
        BB iob (.I(dout), .T(t), .O(din), .B(PACKAGE_PIN));
    end endgenerate

    // input data
    generate if (DDR_IN) begin : g_iddr
        wire q0, q1;
        IDDRX1F iddr (.D(din), .SCLK(INPUT_CLK), .RST(1'b0), .Q0(q0), .Q1(q1));
        assign D_IN_0 = q0;
        assign D_IN_1 = q1;
    end else begin : g_idir
        assign D_IN_0 = din;
        assign D_IN_1 = din;
    end endgenerate
endmodule

module SB_GB (input USER_SIGNAL_TO_GLOBAL_BUFFER, output GLOBAL_BUFFER_OUTPUT);
    assign GLOBAL_BUFFER_OUTPUT = USER_SIGNAL_TO_GLOBAL_BUFFER;   // nextpnr promotes clocks
endmodule

// Every clock from one VCO (550 MHz), rising edges aligned: clk_s 137.5 MHz (feedback),
// clk_r 68.75 MHz, clk_e 50 MHz, clk 25 MHz. Same interface as port/xc6s.
`ifndef SIM
module pll_clocks (
    input  REFERENCECLK,
    output CLK_E,
    output CLK_SYS,
    output CLK_S,
    output CLK_R,
    output LOCK
);
    (* FREQUENCY_PIN_CLKI = "50" *)
    (* FREQUENCY_PIN_CLKOP = "137.5" *)
    (* FREQUENCY_PIN_CLKOS = "68.75" *)
    (* FREQUENCY_PIN_CLKOS2 = "50" *)
    (* FREQUENCY_PIN_CLKOS3 = "25" *)
    EHXPLLL #(
        .CLKI_DIV(4), .CLKFB_DIV(11), .FEEDBK_PATH("CLKOP"),
        .CLKOP_ENABLE("ENABLED"), .CLKOP_DIV(4), .CLKOP_CPHASE(3), .CLKOP_FPHASE(0),
        .CLKOS_ENABLE("ENABLED"), .CLKOS_DIV(8), .CLKOS_CPHASE(7), .CLKOS_FPHASE(0),
        .CLKOS2_ENABLE("ENABLED"), .CLKOS2_DIV(11), .CLKOS2_CPHASE(10), .CLKOS2_FPHASE(0),
        .CLKOS3_ENABLE("ENABLED"), .CLKOS3_DIV(22), .CLKOS3_CPHASE(21), .CLKOS3_FPHASE(0),
        .PLLRST_ENA("DISABLED"), .STDBY_ENABLE("DISABLED"), .DPHASE_SOURCE("DISABLED"),
        .OUTDIVIDER_MUXA("DIVA"), .OUTDIVIDER_MUXB("DIVB"), .OUTDIVIDER_MUXC("DIVC"),
        .OUTDIVIDER_MUXD("DIVD")
    ) pll (
        .CLKI(REFERENCECLK), .CLKFB(CLK_S), .RST(1'b0), .STDBY(1'b0),
        .PHASESEL0(1'b0), .PHASESEL1(1'b0), .PHASEDIR(1'b0), .PHASESTEP(1'b0),
        .PHASELOADREG(1'b0), .PLLWAKESYNC(1'b0),
        .ENCLKOP(1'b0), .ENCLKOS(1'b0), .ENCLKOS2(1'b0), .ENCLKOS3(1'b0),
        .CLKOP(CLK_S), .CLKOS(CLK_R), .CLKOS2(CLK_E), .CLKOS3(CLK_SYS), .LOCK(LOCK));
endmodule

// Second PLL: 100 MHz from FPGA_REFCLK (oscilloscope ADC clock), VCO 600 MHz.
module pll_100 (input REFERENCECLK, output CLK, output LOCK);
    (* FREQUENCY_PIN_CLKI = "50" *)
    (* FREQUENCY_PIN_CLKOP = "100" *)
    EHXPLLL #(
        .CLKI_DIV(1), .CLKFB_DIV(2), .FEEDBK_PATH("CLKOP"),
        .CLKOP_ENABLE("ENABLED"), .CLKOP_DIV(6), .CLKOP_CPHASE(5), .CLKOP_FPHASE(0),
        .PLLRST_ENA("DISABLED"), .STDBY_ENABLE("DISABLED"), .DPHASE_SOURCE("DISABLED"),
        .OUTDIVIDER_MUXA("DIVA")
    ) pll (
        .CLKI(REFERENCECLK), .CLKFB(CLK), .RST(1'b0), .STDBY(1'b0),
        .PHASESEL0(1'b0), .PHASESEL1(1'b0), .PHASEDIR(1'b0), .PHASESTEP(1'b0),
        .PHASELOADREG(1'b0), .PLLWAKESYNC(1'b0), .ENCLKOP(1'b0),
        .CLKOP(CLK), .LOCK(LOCK));
endmodule
`endif

// FMC_CLK through the second PLL (archet_top, FMC_PLL): 100 MHz in and out, VCO 600 MHz.
`ifndef SIM
module pll_fmc (input REFERENCECLK, output CLK, output LOCK);
    (* FREQUENCY_PIN_CLKI = "100" *)
    (* FREQUENCY_PIN_CLKOP = "100" *)
    EHXPLLL #(
        .CLKI_DIV(1), .CLKFB_DIV(1), .FEEDBK_PATH("CLKOP"),
        .CLKOP_ENABLE("ENABLED"), .CLKOP_DIV(6), .CLKOP_CPHASE(5), .CLKOP_FPHASE(0),
        .PLLRST_ENA("DISABLED"), .STDBY_ENABLE("DISABLED"), .DPHASE_SOURCE("DISABLED"),
        .OUTDIVIDER_MUXA("DIVA")
    ) pll (
        .CLKI(REFERENCECLK), .CLKFB(CLK), .RST(1'b0), .STDBY(1'b0),
        .PHASESEL0(1'b0), .PHASESEL1(1'b0), .PHASEDIR(1'b0), .PHASESTEP(1'b0),
        .PHASELOADREG(1'b0), .PLLWAKESYNC(1'b0), .ENCLKOP(1'b0),
        .CLKOP(CLK), .LOCK(LOCK));
endmodule
`endif

// Never instantiated with a four-clock PLL; kept so that the hierarchy check finds
// every module.
module SB_PLL40_CORE #(
    parameter FEEDBACK_PATH = "SIMPLE",
    parameter PLLOUT_SELECT = "GENCLK",
    parameter [3:0] DIVR = 0,
    parameter [6:0] DIVF = 0,
    parameter [2:0] DIVQ = 0,
    parameter [2:0] FILTER_RANGE = 0
) (
    input  REFERENCECLK, input RESETB, input BYPASS, output PLLOUTGLOBAL, output LOCK
);
    assign PLLOUTGLOBAL = REFERENCECLK;
    assign LOCK = 1'b1;
endmodule

// SPRAM stand-in in block RAM (DP16KD), 2^AW words.
module SB_SPRAM256KA #(parameter AW = 12) (
    input [13:0] ADDRESS, input [15:0] DATAIN, input [3:0] MASKWREN,
    input WREN, CHIPSELECT, CLOCK, STANDBY, SLEEP, POWEROFF,
    output reg [15:0] DATAOUT
);
    reg [15:0] mem [0:(1 << AW) - 1];
    always @(posedge CLOCK) if (CHIPSELECT) begin
        if (WREN) mem[ADDRESS[AW-1:0]] <= DATAIN;
        DATAOUT <= mem[ADDRESS[AW-1:0]];
    end
endmodule

// RGB current sinks: open-drain outputs (sink while PWM is high).
module SB_RGBA_DRV #(
    parameter CURRENT_MODE = "0b0",
    parameter RGB0_CURRENT = "0b000000",
    parameter RGB1_CURRENT = "0b000000",
    parameter RGB2_CURRENT = "0b000000"
) (
    input CURREN, input RGBLEDEN, input RGB0PWM, input RGB1PWM, input RGB2PWM,
    output RGB0, output RGB1, output RGB2
);
    OBZ b0 (.I(1'b0), .T(~RGB0PWM), .O(RGB0));
    OBZ b1 (.I(1'b0), .T(~RGB1PWM), .O(RGB1));
    OBZ b2 (.I(1'b0), .T(~RGB2PWM), .O(RGB2));
endmodule
