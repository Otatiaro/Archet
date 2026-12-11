// iCE40 cells used by the gateware, implemented with Spartan-6 primitives, so that the
// same RTL builds for the XC6SLX9 (first port, for measurement: the Spartan-6 specific
// features, ISERDES2 for SWO and IODELAY2 for SWDIO, come later).
//
// SB_IO PIN_TYPE: input [1:0] 00 registered DDR (IDDR2: D_IN_0 rising, D_IN_1 falling),
// 01 not registered; output [5:2] 0000 none, 0100 DDR, 0101 registered, 0110 not
// registered, 1000 DDR with OE not registered, 1001 registered with OE not registered,
// 1010 not registered with OE not registered, 1100 DDR with OE registered, 1101
// registered with OE registered.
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
    // A tile with a DDR input register (IDDR2) cannot also hold an SDR output register
    // (PhysDesignRules:2004), and an ODDR2 on the data needs one on the enable (LIT:675).
    // With a registered enable (SWDIO), data and enable are ODDR2 aligned on C0 with
    // D0 = D1, which behave as one register clocked on the rising edge. With an
    // unregistered enable (shield and Pmod IOs: released by `armed` without a clock),
    // the data register stays in the fabric.
    localparam DDR_IN  = PIN_TYPE[1:0] == 2'b00 && HAS_OE;

    // output data
    wire dout;
    generate if (DDR_OUT) begin : g_oddr
        ODDR2 #(.DDR_ALIGNMENT("NONE"), .SRTYPE("ASYNC"), .INIT(HAS_OE && !REG_OE)) oddr (
            .Q(dout), .C0(OUTPUT_CLK), .C1(~OUTPUT_CLK), .CE(1'b1),
            .D0(D_OUT_0), .D1(D_OUT_1), .R(1'b0),
            .S(HAS_OE && !REG_OE ? ~OUTPUT_ENABLE : 1'b0));   // shares the set of the T register
    end else if (REG_OUT && DDR_IN && REG_OE) begin : g_oreg2
        ODDR2 #(.DDR_ALIGNMENT("C0"), .SRTYPE("ASYNC"), .INIT(1'b0)) oddr (
            .Q(dout), .C0(OUTPUT_CLK), .C1(~OUTPUT_CLK), .CE(1'b1),
            .D0(D_OUT_0), .D1(D_OUT_0), .R(1'b0), .S(1'b0));
    end else if (REG_OUT && DDR_IN) begin : g_oregf
        reg q = 1'b0;
        always @(posedge OUTPUT_CLK) q <= D_OUT_0;
        assign dout = q;
    end else if (REG_OUT) begin : g_oreg
        (* IOB = "TRUE", keep *) reg q = 1'b0;
        always @(posedge OUTPUT_CLK) q <= D_OUT_0;
        assign dout = q;
    end else begin : g_odir
        assign dout = D_OUT_0;
    end endgenerate

    // output enable: T of the buffer, active low. A registered enable is registered
    // already inverted, so that the register can sit in the IOB (no LUT after it).
    wire t_n;
    generate if (!HAS_OE) begin : g_oe1
        assign t_n = !HAS_OUT;
    end else if (REG_OE && DDR_IN) begin : g_oereg2
        ODDR2 #(.DDR_ALIGNMENT("C0"), .SRTYPE("ASYNC"), .INIT(1'b1)) toddr (
            .Q(t_n), .C0(OUTPUT_CLK), .C1(~OUTPUT_CLK), .CE(1'b1),
            .D0(~OUTPUT_ENABLE), .D1(~OUTPUT_ENABLE), .R(1'b0), .S(1'b0));
    end else if (REG_OE) begin : g_oereg
        (* IOB = "TRUE", keep *) reg q = 1'b1;
        always @(posedge OUTPUT_CLK) q <= ~OUTPUT_ENABLE;
        assign t_n = q;
    end else begin : g_oedir
        assign t_n = ~OUTPUT_ENABLE;
    end endgenerate

    // buffer
    wire din;
    generate if (!HAS_OUT) begin : g_ibuf
        IBUF ib (.I(PACKAGE_PIN), .O(din));
    end else if (!HAS_OE) begin : g_obuf
        OBUF ob (.I(dout), .O(PACKAGE_PIN));
        assign din = 1'b0;
    end else if (DDR_OUT && !REG_OE) begin : g_iobuf_ddr
        // Spartan-6: a DDR data path needs its tristate path through an ODDR2 too. The
        // enable is sampled on the edges (it changes one cycle before the data) and
        // released asynchronously, since the QSPI clock stops after a transaction.
        wire t;
        ODDR2 #(.DDR_ALIGNMENT("NONE"), .SRTYPE("ASYNC"), .INIT(1'b1)) toddr (
            .Q(t), .C0(OUTPUT_CLK), .C1(~OUTPUT_CLK), .CE(1'b1),
            .D0(~OUTPUT_ENABLE), .D1(~OUTPUT_ENABLE), .R(1'b0), .S(~OUTPUT_ENABLE));
        IOBUF iob (.I(dout), .T(t), .O(din), .IO(PACKAGE_PIN));
    end else begin : g_iobuf
        IOBUF iob (.I(dout), .T(t_n), .O(din), .IO(PACKAGE_PIN));
    end endgenerate

    // input data
    generate if (PIN_TYPE[1:0] == 2'b00 && (!HAS_OUT || HAS_OE)) begin : g_iddr
        IDDR2 #(.DDR_ALIGNMENT("NONE"), .SRTYPE("SYNC")) iddr (
            .Q0(D_IN_0), .Q1(D_IN_1), .C0(INPUT_CLK), .C1(~INPUT_CLK), .CE(1'b1),
            .D(din), .R(1'b0), .S(1'b0));
    end else begin : g_idir
        assign D_IN_0 = din;
        assign D_IN_1 = din;
    end endgenerate
endmodule

// QSPI clock on the Spartan-6 (archet_top, XC6S): UG382 v1.10, "DDR Data Rate (IDDR2,
// ODDR2, No IOSERDES2)": without a DCM the GCLK pin drives two BUFIO2, the first for C0,
// the second inverted (I_INVERT) for C1; the fabric logic takes a BUFG fed by the DIVCLK
// of the first (DIVIDE_BYPASS: DIVCLK is the input clock). USE_DOUBLER is for IOSERDES2
// only (table 1-19). For GCLK30 (P50): BUFIO2_X1Y1 and BUFIO2_X1Y0 (I_INVERT), region BL
// (tables 1-3 and 1-4), which holds the data pins (UG385, TQG144).
module xc6s_qspi_clk (input I, output IOCLK0, output IOCLK1, output GCLK);
    wire div;
    BUFIO2 #(.DIVIDE(1), .DIVIDE_BYPASS("TRUE"), .I_INVERT("FALSE"), .USE_DOUBLER("FALSE")) b0 (
        .I(I), .IOCLK(IOCLK0), .DIVCLK(div), .SERDESSTROBE());
    BUFIO2 #(.DIVIDE(1), .DIVIDE_BYPASS("TRUE"), .I_INVERT("TRUE"), .USE_DOUBLER("FALSE")) b1 (
        .I(I), .IOCLK(IOCLK1), .DIVCLK(), .SERDESSTROBE());
    BUFG bg (.I(div), .O(GCLK));
endmodule

// QSPI data pin on the Spartan-6: as SB_IO PIN_TYPE 1000_00 (DDR output with an
// unregistered enable, DDR input), with the C0 / C1 clocks of the I/O clock network.
module xc6s_qspi_io (
    inout  PAD,
    input  C0,
    input  C1,
    input  OE,
    input  D0,                  // driven from the rising edge
    input  D1,                  // driven from the falling edge
    output Q0,                  // sampled on the rising edge
    output Q1                   // sampled on the falling edge
);
    wire dout, t, din;
    ODDR2 #(.DDR_ALIGNMENT("NONE"), .SRTYPE("ASYNC"), .INIT(1'b1)) oddr (
        .Q(dout), .C0(C0), .C1(C1), .CE(1'b1), .D0(D0), .D1(D1), .R(1'b0), .S(~OE));
    ODDR2 #(.DDR_ALIGNMENT("NONE"), .SRTYPE("ASYNC"), .INIT(1'b1)) toddr (
        .Q(t), .C0(C0), .C1(C1), .CE(1'b1), .D0(~OE), .D1(~OE), .R(1'b0), .S(~OE));
    IOBUF iob (.I(dout), .T(t), .O(din), .IO(PAD));
    IDDR2 #(.DDR_ALIGNMENT("NONE"), .SRTYPE("SYNC")) iddr (
        .Q0(Q0), .Q1(Q1), .C0(C0), .C1(C1), .CE(1'b1), .D(din), .R(1'b0), .S(1'b0));
endmodule

module SB_GB (input USER_SIGNAL_TO_GLOBAL_BUFFER, output GLOBAL_BUFFER_OUTPUT);
    BUFG b (.I(USER_SIGNAL_TO_GLOBAL_BUFFER), .O(GLOBAL_BUFFER_OUTPUT));
endmodule

// 50 MHz in, VCO 550 MHz, 137.5 MHz out (the DIV parameters of the iCE40 are ignored).
module SB_PLL40_CORE #(
    parameter FEEDBACK_PATH = "SIMPLE",
    parameter PLLOUT_SELECT = "GENCLK",
    parameter [3:0] DIVR = 0,
    parameter [6:0] DIVF = 0,
    parameter [2:0] DIVQ = 0,
    parameter [2:0] FILTER_RANGE = 0
) (
    input  REFERENCECLK,
    input  RESETB,
    input  BYPASS,
    output PLLOUTGLOBAL,
    output LOCK
);
    wire fb, c0;
    PLL_BASE #(
        .CLKIN_PERIOD(20.0), .DIVCLK_DIVIDE(1), .CLKFBOUT_MULT(11),
        .CLKOUT0_DIVIDE(4), .COMPENSATION("SYSTEM_SYNCHRONOUS")
    ) pll (
        .CLKIN(REFERENCECLK), .CLKFBIN(fb), .CLKFBOUT(fb), .RST(~RESETB),
        .CLKOUT0(c0), .LOCKED(LOCK));
    BUFG b (.I(c0), .O(PLLOUTGLOBAL));
endmodule

// Spartan-6 only (archet_top, XC6S): every clock from one VCO (550 MHz), rising edges
// aligned: clk_s 137.5 MHz, clk_r 68.75 MHz, clk_e 50 MHz (SWD engine), clk 25 MHz.
module xc6s_clocks (
    input  REFERENCECLK,
    output CLK_E,
    output CLK_SYS,
    output CLK_S,
    output CLK_R,
    output LOCK
);
    wire fb, c0, c1, c2, c3;
    PLL_BASE #(
        .CLKIN_PERIOD(20.0), .DIVCLK_DIVIDE(1), .CLKFBOUT_MULT(11),
        .CLKOUT0_DIVIDE(4), .CLKOUT1_DIVIDE(8), .CLKOUT2_DIVIDE(11), .CLKOUT3_DIVIDE(22),
        .COMPENSATION("SYSTEM_SYNCHRONOUS")
    ) pll (
        .CLKIN(REFERENCECLK), .CLKFBIN(fb), .CLKFBOUT(fb), .RST(1'b0),
        .CLKOUT0(c0), .CLKOUT1(c1), .CLKOUT2(c2), .CLKOUT3(c3), .LOCKED(LOCK));
    BUFG bs (.I(c0), .O(CLK_S));
    BUFG br (.I(c1), .O(CLK_R));
    BUFG be (.I(c2), .O(CLK_E));
    BUFG by (.I(c3), .O(CLK_SYS));
endmodule

// The Spartan-6 LX9 has 72 KB of block RAM: each SPRAM becomes 2^AW words (spram_fifo
// passes its block depth).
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
    OBUFT b0 (.I(1'b0), .T(~RGB0PWM), .O(RGB0));
    OBUFT b1 (.I(1'b0), .T(~RGB1PWM), .O(RGB1));
    OBUFT b2 (.I(1'b0), .T(~RGB2PWM), .O(RGB2));
endmodule
