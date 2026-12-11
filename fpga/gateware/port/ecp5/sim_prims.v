// Simulation models of the ECP5 primitives used by port/ecp5/cells.v (yosys has only
// black boxes for the IO registers). Latencies as measured on hardware (see cells.v):
// ODDRX1F t1 = 3, IDDRX1F t2 = 1 in the terms of amaranth lib/io.py DDRBuffer.
`timescale 1ns/1ps

module IB (input I, output O);
    assign O = I;
endmodule

module OB (input I, output O);
    assign O = I;
endmodule

module OBZ (input I, input T, output O);
    assign O = T ? 1'bz : I;
endmodule

module BB (input I, input T, output O, inout B);
    assign B = T ? 1'bz : I;
    assign O = B;
endmodule

// Output (or tristate) register of the IO cell, asynchronous clear.
module OFS1P3DX (input D, input SP, input SCLK, input CD, output reg Q = 1'b0);
    always @(posedge SCLK or posedge CD)
        if (CD) Q <= 1'b0;
        else if (SP) Q <= D;
endmodule

// D0 and D1 taken on a rising edge, two more pipeline stages, then D0 in the high
// phase and D1 in the low phase of the clock.
module ODDRX1F (input D0, input D1, input SCLK, input RST, output Q);
    reg a0 = 1'b0, a1 = 1'b0, b0 = 1'b0, b1 = 1'b0, c0 = 1'b0, c1 = 1'b0;
    always @(posedge SCLK) begin
        a0 <= D0; a1 <= D1;
        b0 <= a0; b1 <= a1;
        c0 <= b0; c1 <= b1;
    end
    // as the yosys iCE40 model: the clock is delayed by two delta cycles so that the
    // multiplexer selects after the registers have settled
    reg ck1, ck2;
    always @* ck1 <= SCLK;
    always @* ck2 <= ck1;
    assign Q = ck2 ? c0 : c1;
endmodule

// Q0 = sample of a rising edge, Q1 = sample of the falling edge that follows, both
// presented on the next rising edge.
module IDDRX1F (input D, input SCLK, input RST, output reg Q0 = 1'b0, output reg Q1 = 1'b0);
    reg p = 1'b0, n = 1'b0;
    always @(posedge SCLK) begin
        p  <= D;
        Q0 <= p;
        Q1 <= n;
    end
    always @(negedge SCLK) n <= D;
endmodule

// FMC_CLK through the second PLL (cells.v): zero delay, the clock as it comes.
module pll_fmc (input REFERENCECLK, output CLK, output reg LOCK = 1'b0);
    initial #1000 LOCK = 1'b1;
    assign CLK = REFERENCECLK;
endmodule

// Second PLL (cells.v): 100 MHz.
module pll_100 (input REFERENCECLK, output reg CLK = 1'b0, output reg LOCK = 1'b0);
    initial #1000 LOCK = 1'b1;
    always #5 CLK = ~CLK;
endmodule

// The four clocks of the EHXPLLL (cells.v), from a free-running 550 MHz VCO, rising
// edges aligned; LOCK is a register that the test benches may force.
module pll_clocks (
    input  REFERENCECLK,
    output reg CLK_E = 1'b0,
    output reg CLK_SYS = 1'b0,
    output reg CLK_S = 1'b0,
    output reg CLK_R = 1'b0,
    output reg LOCK = 1'b0
);
    integer h = 0;                       // half periods of the VCO, modulo 2 x 88
    initial #1000 LOCK = 1'b1;
    always #0.909091 begin
        CLK_S   = h % 8 < 4;
        CLK_R   = h % 16 < 8;
        CLK_E   = h % 22 < 11;
        CLK_SYS = h % 44 < 22;
        h = (h + 1) % 176;
    end
endmodule
