// Test bench of swo_rx: replays a byte stream as an NRZ SWO line (8N1, LSB first,
// frames back to back, no idle between them: the worst case), samples it like the
// iCE40 IO cell would, and compares the received bytes one by one.
//
// Plusargs:
//   +stim=<file>   bytes, one hex value per line ($readmemh)
//   +n=<count>     bytes to send (default: the whole file, up to MAXN)
//   +rate=<MS/s>   sampling rate (2 F with the DDR input)
//   +baud=<MBd>    nominal baud rate, the one the receiver is configured for
//   +eps=<x>       transmitter rate offset, fraction (0.03: 3 % fast)
//   +jit=<ns>      peak-to-peak edge jitter, uniform
//   +asym=<ns>     rising edges late by asym / 2, falling edges early by asym / 2
//   +dcd=<x>       falling-edge samples late by x sample interval (PLL duty cycle:
//                  40 to 60 % gives -0.2 to +0.2)
//   +sjit=<ns>     peak-to-peak sampling clock jitter, uniform
//   +seed=<n>      jitter and sampling phase seed
// Prints one result line: RESULT sent received errors first_error.
`timescale 1ns / 1ps
module tb_swo_rx;
    localparam S = 4, FB = 6, CB = 7;
    localparam SB = $clog2(S), OB = FB + SB, PW = CB + OB, TB = 2 * OB + CB + 3;
    localparam MAXN = 6000000;

    reg [7:0] stim [0:MAXN-1];
    reg [1023:0] stim_file;
    integer n, seed;
    real rate, baud, eps, jit, asym, dcd, sjit;

    reg clk = 0;
    reg rst = 1;
    reg [S-1:0] smp = {S{1'b1}};
    reg [PW-1:0] period;
    wire [OB-1:0] plo;
    wire [2*CB+3:0] phi;
    wire [SB:0] sidx;
    wire [TB-1:0] sent;
    wire ready;
    wire [7:0] data;
    wire valid;

    swo_rx_cfg #(.S(S), .FB(FB), .CB(CB)) cfg (
        .clk(clk), .period(period), .plo(plo), .phi(phi), .sidx(sidx), .sent(sent),
        .ready(ready));
    swo_rx #(.S(S), .FB(FB), .CB(CB)) dut (
        .clk(clk), .rst(rst || !ready), .smp(smp), .plo(plo), .phi(phi), .sidx(sidx),
        .sent(sent), .data(data), .valid(valid));

    // --- Line model -------------------------------------------------------------------------
    real    t0, tb_bit, ts, phase;
    integer gmax, k, i;
    reg     level;
    `include "tb_line.vh"

    // --- Check ------------------------------------------------------------------------------
    integer received = 0, errors = 0, first_error = -1;
    always @(posedge clk) if (valid) begin
        if (received >= n || data !== stim[received]) begin
            errors = errors + 1;
            if (first_error < 0) first_error = received;
            if (errors <= 5 && $test$plusargs("verbose"))
                $display("byte %0d: got %02x expected %02x (previous %02x, next %02x)", received, data,
                         stim[received], stim[received - 1], stim[received + 1]);
        end
        received = received + 1;
    end

    initial begin
        if (!$value$plusargs("stim=%s", stim_file)) begin $display("missing +stim"); $finish; end
        $readmemh(stim_file, stim);
        if (!$value$plusargs("n=%d", n)) n = MAXN;
        if (!$value$plusargs("rate=%f", rate)) rate = 250.0;
        if (!$value$plusargs("baud=%f", baud)) baud = 50.0;
        if (!$value$plusargs("eps=%f", eps)) eps = 0.0;
        if (!$value$plusargs("jit=%f", jit)) jit = 0.0;
        if (!$value$plusargs("asym=%f", asym)) asym = 0.0;
        if (!$value$plusargs("dcd=%f", dcd)) dcd = 0.0;
        if (!$value$plusargs("sjit=%f", sjit)) sjit = 0.0;
        if (!$value$plusargs("seed=%d", seed)) seed = 1;
        // Stream length: stop at the first undefined byte of the file.
        for (i = 0; i < n && i < MAXN && stim[i] !== 8'bx; i = i + 1) ;
        n = i;
        gmax = 10 * n;
        period = $rtoi(rate / baud * (1 << FB) + 0.5);
        tb_bit = 1000.0 / (baud * (1.0 + eps));
        phase = $dist_uniform(seed, 0, 999) / 1000.0;   // sampling phase, in samples
        t0 = (40 * S + phase) * 1000.0 / rate;          // idle lead-in
        level = 1'b1;
        g = -1;
        advance;
        repeat (8) @(negedge clk);
        rst = 0;
    end

    // One core cycle = S samples; the sample generator runs on the falling edge.
    always #5 clk = ~clk;
    integer si = 0;
    always @(negedge clk) begin
        for (k = 0; k < S; k = k + 1) begin
            // Odd samples come from the falling edge of the sampling clock.
            ts = (si + phase + ((si % 2) ? dcd : 0.0)) * 1000.0 / rate
               + sjit * $dist_uniform(seed, -500, 500) / 1000.0;
            while (ts >= next_edge) begin
                level = next_level;
                advance;
            end
            smp[k] = level;
            si = si + 1;
        end
        if (next_edge > 1.0e29 && ts > t0 + (gmax + 40) * tb_bit) begin
            $display("RESULT %0d %0d %0d %0d", n, received, errors + (n - received), first_error);
            $finish;
        end
    end
endmodule
