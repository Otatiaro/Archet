// iCE40 cells used by the gateware, implemented with ECP5 primitives, to place and route
// the design on an LFE5U-25F (fallback target: area and timing measurement only).
//
// NOT functionally verified: IDDRX1F presents both samples on the next rising edge, half
// a cycle later than the iCE40 for the falling-edge sample, and no bench runs this
// mapping. The paths and their timing are those of a real implementation; the SWO
// sampler and the QSPI front end would need their latency reviewed before use.
//
// The top takes its clocks from `xc6s_clocks` and its SPRAM depth parameter under the
// XC6S define (see port/xc6s): this file provides both for the ECP5.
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
    localparam REG_OUT = OT == 4'b0101 || OT == 4'b1101;
    localparam REG_OE  = OT == 4'b1100 || OT == 4'b1101;

    wire dout;
    generate if (DDR_OUT) begin : g_oddr
        ODDRX1F oddr (.D0(D_OUT_0), .D1(D_OUT_1), .SCLK(OUTPUT_CLK), .RST(1'b0), .Q(dout));
    end else if (REG_OUT) begin : g_oreg
        reg q = 1'b0;
        always @(posedge OUTPUT_CLK) q <= D_OUT_0;
        assign dout = q;
    end else begin : g_odir
        assign dout = D_OUT_0;
    end endgenerate

    wire oe;
    generate if (!HAS_OE) begin : g_oe1
        assign oe = HAS_OUT;
    end else if (REG_OE) begin : g_oereg
        reg q = 1'b0;
        always @(posedge OUTPUT_CLK) q <= OUTPUT_ENABLE;
        assign oe = q;
    end else begin : g_oedir
        assign oe = OUTPUT_ENABLE;
    end endgenerate

    wire din;
    generate if (!HAS_OUT) begin : g_ibuf
        IB ib (.I(PACKAGE_PIN), .O(din));
    end else if (!HAS_OE) begin : g_obuf
        OB ob (.I(dout), .O(PACKAGE_PIN));
        assign din = 1'b0;
    end else begin : g_iobuf
        BB iob (.I(dout), .T(~oe), .O(din), .B(PACKAGE_PIN));
    end endgenerate

    generate if (PIN_TYPE[1:0] == 2'b00 && (!HAS_OUT || HAS_OE)) begin : g_iddr
        IDDRX1F iddr (.D(din), .SCLK(INPUT_CLK), .RST(1'b0), .Q0(D_IN_0), .Q1(D_IN_1));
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
module xc6s_clocks (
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

// Never instantiated under XC6S; kept so that the hierarchy check finds every module.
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
