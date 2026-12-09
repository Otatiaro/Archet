// Test bench of the raw IO block: inputs through DDR IO cells (yosys models), event
// records parsed and their times compared with the stimulus, measurement units,
// rules (latency and jitter measured at the output pins), safe state, overflow.
`timescale 1ns/1ps
module tb_rawio;
    integer errors = 0, seed = 11, i, k;
    reg clk = 1'b0;
    initial begin #3; forever #10 clk = ~clk; end
    reg [47:0] now = 0;
    always @(posedge clk) now <= now + 1;
    // the time base seen by the block lags the IO samples by one cycle
    reg [47:0] now_q = 0;
    always @(posedge clk) now_q <= now;

    reg  [17:0] drv = 0;          // stimulus on the input pins
    wire [15:0] pin;
    wire [17:0] a0, a1;
    wire [15:0] o_val, o_oe;
    reg  [15:0] o_oe_eff = 0;
    always @(posedge clk) o_oe_eff <= o_oe;   // registered OE in the IO cell
    genvar g;
    generate for (g = 0; g < 16; g = g + 1) begin : g_io
        assign pin[g] = o_oe_eff[g] ? 1'bz : drv[g];     // the bench drives inputs only
        SB_IO #(.PIN_TYPE(6'b1101_00)) io (.PACKAGE_PIN(pin[g]), .INPUT_CLK(clk),
            .OUTPUT_CLK(clk), .CLOCK_ENABLE(1'b1), .OUTPUT_ENABLE(o_oe[g]), .D_OUT_0(o_val[g]),
            .D_IN_0(a0[g]), .D_IN_1(a1[g]));
    end
    for (g = 16; g < 18; g = g + 1) begin : g_in
        wire pg = drv[g];
        SB_IO #(.PIN_TYPE(6'b0000_00)) io (.PACKAGE_PIN(pg), .INPUT_CLK(clk),
            .CLOCK_ENABLE(1'b1), .D_IN_0(a0[g]), .D_IN_1(a1[g]));
    end endgenerate

    reg         safe = 1'b0, wr_stb = 1'b0, armed = 1'b1;
    reg  [5:0]  wr_addr, rd_addr = 0;
    reg  [31:0] wr_data;
    wire [31:0] rd_data;
    wire        sync_out, t_we, e_we, e_lost, e_full;
    wire [3:0]  t_wd;
    wire [31:0] e_wd;
    wire [8:0]  e_level;
    rawio dut (.clk(clk), .rst(1'b0), .now(now_q), .tick_us(1'b0), .a0(a0), .a1(a1), .safe(safe), .armed(armed),
        .wr_stb(wr_stb), .wr_addr(wr_addr), .wr_data(wr_data), .rd_addr(rd_addr), .rd_data(rd_data),
        .o_val(o_val), .o_oe(o_oe), .sync_out(sync_out), .t_we(t_we), .t_wd(t_wd),
        .e_we(e_we), .e_wd(e_wd), .e_full(e_full), .e_level(e_level), .e_lost(e_lost));
    reg drain = 1'b1, e_re = 1'b0;
    wire [31:0] e_rd;
    wire e_empty;
    sfifo #(.DW(32), .AW(8)) ef (.clk(clk), .rst(1'b0), .we(e_we), .wd(e_wd), .full(e_full),
        .ovf(), .re(e_re), .rd(e_rd), .empty(e_empty), .level(e_level));
    reg [31:0] rec [0:100000];
    integer nrec = 0;
    reg e_v = 1'b0;
    always @(posedge clk) begin
        e_re <= drain && !e_empty && !e_re;
        e_v  <= e_re;
        if (e_v) begin rec[nrec] = e_rd; nrec = nrec + 1; end
    end

    task wr(input [5:0] a, input [31:0] d);
        begin
            @(posedge clk) begin wr_stb <= 1'b1; wr_addr <= a; wr_data <= d; end
            @(posedge clk) wr_stb <= 1'b0;
        end
    endtask
    task rd(input [5:0] a, output [31:0] d);
        begin
            @(posedge clk) rd_addr <= a;
            @(posedge clk); @(posedge clk); #1 d = rd_data;
        end
    endtask

    // --- Event times: stimulus edges logged in ns ---------------------------------------
    real    t_edge [0:10000];
    integer nedge = 0;
    real    t0;                    // time of time-base zero (first rising edge of clk + 1 cycle)
    task toggle(input integer ch);
        begin
            drv[ch] = ~drv[ch];
            t_edge[nedge] = $realtime; nedge = nedge + 1;
        end
    endtask

    initial begin #5000000; $display("timeout at %0t", $time); $display("FAIL"); $finish; end
    integer p, nb, dt, ne, nsync;
    reg [47:0] t;
    real dtv, dmax, qmin, qmax;
    reg [31:0] v;
    real lat, lat_min, lat_max, tt;
    initial begin
        #200;
        // ---------------------------------------------------------------- events --------
        wr(6'h02, {15'd0, 1'b1, 16'hFFFF});
        #1000;
        for (i = 0; i < 300; i = i + 1) begin
            #(37 + $urandom(seed) % 400 + ($urandom(seed) % 1000) / 1000.0);
            toggle($urandom(seed) % 16);
        end
        #400000;                        // long silence: timer records
        toggle(2);
        #100;
        toggle(2);
        #2000;
        // parse: sync, then events and timers
        p = 0; ne = 0; dmax = 0; nsync = 0;
        while (p < nrec) begin
            if (rec[p][31:16] == 16'h8000) begin
                t = {rec[p + 2][15:0], rec[p + 1]};
                p = p + 3; nsync = nsync + 1;
            end else if (rec[p][31]) begin
                t = t + rec[p][30:16];
                p = p + 1;
            end else begin
                t = t + rec[p][30:16];
                // compare with the stimulus edge (ns): time base zero = t0
                // delay from the edge to its timestamp: must stay within one half cycle
                dtv = t * 10.0 - t_edge[ne];
                if (ne == 0) begin qmin = dtv; qmax = dtv; end
                if (dtv < qmin) qmin = dtv;
                if (dtv > qmax) qmax = dtv;
                dmax = qmax - qmin;
                ne = ne + 1;
                p = p + 1;
            end
        end
        $display("events: %0d records, %0d edges, %0d sync, timestamp spread %0.2f ns",
                 nrec, ne, nsync, dmax);
        if (ne != nedge || nsync != 1 || dmax > 10.001) errors = errors + 1;

        // ---------------------------------------------------------------- units ---------
        wr(6'h02, 0);
        wr(6'h04, {24'd0, 1'b1, 2'b01, 5'd3});       // unit 0 on IO3, rising
        wr(6'h08, {24'd0, 1'b1, 2'b11, 5'd3});       // unit 1 on IO3, both
        drv[3] = 0;
        #1000;
        for (i = 0; i < 20; i = i + 1) begin
            drv[3] = 1; #(301.3);
            drv[3] = 0; #(698.7);
        end
        rd(6'h05, v); if (v != 20) begin $display("unit count %0d", v); errors = errors + 1; end
        rd(6'h09, v); if (v != 40) begin $display("unit both %0d", v); errors = errors + 1; end
        rd(6'h06, v); if (v != 100) begin $display("unit period %0d", v); errors = errors + 1; end
        rd(6'h07, v); if (v < 30 || v > 31) begin $display("unit high %0d", v); errors = errors + 1; end
        $display("units: count, period 1000 ns, high 301.3 ns: errors %0d", errors);

        // ---------------------------------------------------------------- rules ---------
        // rule 0: IO5 rising, after 50 cycles (1 us), IO7 high; rule 1 chained: SYNC_OUT
        // toggle; rule 2: software, target nRST asserted
        wr(6'h21, 32'd50);
        wr(6'h20, {16'd0, 2'd1, 5'd7, 1'b1, 1'b1, 2'b01, 5'd5});
        wr(6'h25, 32'd0);
        wr(6'h24, {16'd0, 2'd2, 5'd16, 1'b1, 1'b1, 2'b01, 5'd19});
        wr(6'h29, 32'd0);
        wr(6'h28, {16'd0, 2'd1, 5'd17, 1'b0, 1'b1, 2'b00, 5'd18});
        drv = 0;
        #200;
        lat_min = 1e9; lat_max = 0;
        for (i = 0; i < 40; i = i + 1) begin
            wr(6'h00, 32'h0000_0000);               // IO7 low, released
            #(200 + ($urandom(seed) % 2000) / 100.0);
            drv[5] = 1; tt = $realtime;
            @(posedge pin[7]);
            lat = $realtime - tt;
            if (lat < lat_min) lat_min = lat;
            if (lat > lat_max) lat_max = lat;
            #500 drv[5] = 0;
            #300;
        end
        $display("rule latency (pin to pin, delay 1 us): %0.1f to %0.1f ns, jitter %0.1f ns", lat_min, lat_max,
                 lat_max - lat_min);
        if (lat_max > 1000 + 1000 || lat_max - lat_min > 50) errors = errors + 1;
        rd(6'h26, v); if (v[15:0] != 40) begin $display("chained rule fired %0d", v[15:0]); errors = errors + 1; end
        wr(6'h30, 32'h4);
        @(posedge t_we);
        if (t_wd !== 4'b0101) begin $display("rule nRST: %b", t_wd); errors = errors + 1; end
        // safe state
        wr(6'h00, 32'hFFFF_0000);
        @(posedge clk) safe <= 1'b1;
        @(posedge clk) safe <= 1'b0;
        #100;
        if (o_oe !== 0) begin $display("safe: oe %h", o_oe); errors = errors + 1; end
        rd(6'h22, v); if (v[25]) begin $display("safe: rule still armed"); errors = errors + 1; end
        // a rule cannot be enabled while the probe is disarmed
        armed = 1'b0;
        wr(6'h20, 32'h0000_0092);                      // enable, software trigger
        rd(6'h22, v); if (v[25]) begin $display("disarmed: rule enabled"); errors = errors + 1; end
        armed = 1'b1;
        wr(6'h20, 32'h0000_0092);
        rd(6'h22, v); if (!v[25]) begin $display("armed: rule not enabled"); errors = errors + 1; end
        wr(6'h20, 32'h0);

        // ---------------------------------------------------------------- overflow ------
        drain = 1'b0;
        nrec = 0;
        wr(6'h02, {15'd0, 1'b1, 16'h0001});
        #200;
        for (i = 0; i < 400; i = i + 1) begin drv[0] = ~drv[0]; #(100); end
        drain = 1'b1;
        #10000;
        for (i = 0; i < 10; i = i + 1) begin drv[0] = ~drv[0]; #(100); end
        #1000;
        nsync = 0;
        for (p = 0; p < nrec; p = p + 1) if (rec[p][31:16] == 16'h8000) nsync = nsync + 1;
        $display("overflow: %0d records after %0d edges, %0d sync records", nrec, 410, nsync);
        if (nsync != 2) errors = errors + 1;

        $display("tb_rawio: %0d errors", errors);
        if (errors) $display("FAIL"); else $display("PASS");
        $finish;
    end
endmodule
