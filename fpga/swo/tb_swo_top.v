// Test bench of the whole receive path (swo_top compiled with -DSWO_SIM, with the yosys
// cell models): the SWO pin is driven in continuous time, sampled by the SB_IO DDR
// registers on a PLL clock model (duty cycle and divided clock), deserialised,
// received, and the bytes are checked at the output of the clock-domain-crossing FIFO.
//
// Plusargs: +stim +n +baud +eps +jit +asym +seed as tb_swo_rx, and
//   +f=<MHz>       sampling clock F (2 F samples/s)
//   +duty=<x>      high time of the sampling clock, fraction (0.4 to 0.6)
// Prints one result line: RESULT sent received errors first_error.
`timescale 1ns / 1ps

module swo_sim_pll (
    input  wire REFERENCECLK,
    output reg  PLLOUTGLOBALA = 1'b0,
    output reg  PLLOUTGLOBALB = 1'b0,
    output reg  LOCK = 1'b0
);
    real f, duty;
    initial begin
        if (!$value$plusargs("f=%f", f)) f = 137.5;
        if (!$value$plusargs("duty=%f", duty)) duty = 0.5;
        #200;
        LOCK = 1'b1;
    end
    always begin
        #(duty * 1000.0 / f) PLLOUTGLOBALA = 1'b0;
        #((1.0 - duty) * 1000.0 / f) PLLOUTGLOBALA = 1'b1;
        PLLOUTGLOBALB = ~PLLOUTGLOBALB;   // GENCLK_HALF: rises with every other rising edge
    end
endmodule

module tb_swo_top;
    localparam MAXN = 6000000;
    localparam FB = 6, S = 4, OB = FB + 2, PW = 7 + OB;

    reg [7:0] stim [0:MAXN-1];
    reg [1023:0] stim_file;
    integer n, seed, i;
    real f, baud, eps, jit, asym, t0, tb_bit;
    integer gmax;
    `include "tb_line.vh"

    reg refclk = 1'b0, tgt_swo = 1'b1, qspi_clk = 1'b0, qspi_ncs = 1'b1, cfg_in = 1'b0;
    wire [2:0] obs;
    wire irq;
    swo_top dut (.refclk(refclk), .tgt_swo(tgt_swo), .qspi_clk(qspi_clk), .qspi_ncs(qspi_ncs),
                 .cfg_in(cfg_in), .obs(obs), .fpga_irq(irq));
    always #10 refclk = ~refclk;   // 50 MHz system clock

    // Check at the FIFO output, in the system clock domain.
    integer received = 0, errors = 0, first_error = -1;
    always @(posedge refclk) if (dut.f_read) begin
        if (received >= n || dut.f_data !== stim[received]) begin
            errors = errors + 1;
            if (first_error < 0) first_error = received;
        end
        received = received + 1;
    end

    reg [PW-1:0] period;
    initial begin
        if (!$value$plusargs("stim=%s", stim_file)) begin $display("missing +stim"); $finish; end
        $readmemh(stim_file, stim);
        if (!$value$plusargs("n=%d", n)) n = MAXN;
        if (!$value$plusargs("f=%f", f)) f = 137.5;
        if (!$value$plusargs("baud=%f", baud)) baud = 50.0;
        if (!$value$plusargs("eps=%f", eps)) eps = 0.0;
        if (!$value$plusargs("jit=%f", jit)) jit = 0.0;
        if (!$value$plusargs("asym=%f", asym)) asym = 0.0;
        if (!$value$plusargs("seed=%d", seed)) seed = 1;
        for (i = 0; i < n && i < MAXN && stim[i] !== 8'bx; i = i + 1) ;
        n = i;
        gmax = 10 * n;
        period = $rtoi(2.0 * f / baud * (1 << FB) + 0.5);
        tb_bit = 1000.0 / (baud * (1.0 + eps));

        // Configuration: period shifted in MSB first, receiver held in reset meanwhile.
        #300;
        qspi_ncs = 1'b0;
        for (i = PW - 1; i >= 0; i = i - 1) begin
            cfg_in = period[i];
            #10 qspi_clk = 1'b1;
            #10 qspi_clk = 1'b0;
        end
        #10 qspi_ncs = 1'b1;
        #500;

        // Line: edges in continuous time, random start phase against the sampling clock.
        // 20 ns of margin: jitter and asymmetry may advance the first edge.
        t0 = $realtime + 20.0 + $dist_uniform(seed, 0, 9999) / 1000.0;
        g = -1;
        advance;
        while (next_edge < 1.0e29) begin
            if (next_edge > $realtime) #(next_edge - $realtime);
            tgt_swo = next_level;
            advance;
        end
        #(40 * tb_bit + 2000);
        $display("RESULT %0d %0d %0d %0d", n, received, errors + (n - received), first_error);
        $finish;
    end
endmodule
