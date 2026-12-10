// Test bench of the raw IO block: 64 sources in four banks through DDR IO cells (yosys
// models), event records (evt_stage) parsed and their times and levels compared with
// the stimulus, several banks changing in one cycle, long gaps (timers), resynchronisation
// after a loss, measurement units, rules (latency and jitter measured at the output
// pins, triggers by nRST and a handler input), input registers, safe state.
// The block runs at 50 MHz here (20 ns cycles, 10 ns half cycles): times below are in
// bench half cycles; in the product a cycle is 40 ns.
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

    reg  [63:0] drv = 0;          // stimulus on the input pins
    wire [47:0] pin;              // shield 0-31, Pmod 32-47 (bidirectional)
    wire [63:0] a0, a1;
    wire [31:0] o_val, o_oe;
    wire [15:0] pm_val, pm_oe;
    wire [3:0]  h_out;
    wire        pmod_en;
    reg  [47:0] oe_q = 0;         // the top registers the enables once, then gates them
    always @(posedge clk) oe_q <= {pm_oe, o_oe};
    wire [47:0] val = {pm_val, o_val};
    genvar g;
    generate for (g = 0; g < 48; g = g + 1) begin : g_io
        assign pin[g] = oe_q[g] ? 1'bz : drv[g];     // the bench drives inputs only
        SB_IO #(.PIN_TYPE(6'b1001_00)) io (.PACKAGE_PIN(pin[g]), .INPUT_CLK(clk),
            .OUTPUT_CLK(clk), .CLOCK_ENABLE(1'b1), .OUTPUT_ENABLE(oe_q[g]), .D_OUT_0(val[g]),
            .D_IN_0(a0[g]), .D_IN_1(a1[g]));
    end
    for (g = 48; g < 60; g = g + 1) begin : g_in
        wire pg = drv[g];
        SB_IO #(.PIN_TYPE(6'b0000_00)) io (.PACKAGE_PIN(pg), .INPUT_CLK(clk),
            .CLOCK_ENABLE(1'b1), .D_IN_0(a0[g]), .D_IN_1(a1[g]));
    end endgenerate
    assign a0[63:60] = 4'd0;
    assign a1[63:60] = 4'd0;

    reg         safe = 1'b0, wr_stb = 1'b0, armed = 1'b1;
    reg  [5:0]  wr_addr, rd_addr = 0;
    reg  [31:0] wr_data;
    wire [31:0] rd_data;
    wire        sync_out, t_we, e_we, e_lost, e_full;
    wire [3:0]  t_wd;
    wire [98:0] e_wd;
    wire [8:0]  e_level;
    // timers every 1 ms of silence here (10.7 s in the product), to exercise them
    rawio #(.TMAX(29'd100000)) dut (.clk(clk), .rst(1'b0), .now(now_q), .tick_us(1'b0), .a0(a0), .a1(a1),
        .safe(safe), .armed(armed),
        .wr_stb(wr_stb), .wr_addr(wr_addr), .wr_data(wr_data), .rd_addr(rd_addr), .rd_data(rd_data),
        .o_val(o_val), .o_oe(o_oe), .pm_val(pm_val), .pm_oe(pm_oe), .pmod_en(pmod_en), .h_out(h_out),
        .sync_out(sync_out), .t_we(t_we), .t_wd(t_wd),
        .e_we(e_we), .e_wd(e_wd), .e_full(e_full), .e_level(e_level), .e_lost(e_lost));
    reg drain = 1'b1;
    wire rv;
    wire [31:0] recw;
    wire take = drain && rv;
    evt_stage st (.clk(clk), .rst(1'b0), .we(e_we), .wd(e_wd), .full(e_full), .level(e_level),
        .rv(rv), .rec(recw), .take(take));
    reg [31:0] rec [0:100000];
    integer nrec = 0, nlost = 0;
    always @(posedge clk) begin
        if (take) begin rec[nrec] = recw; nrec = nrec + 1; end
        if (e_lost) nlost = nlost + 1;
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
    function [31:0] rule(input [5:0] src, input [1:0] ed, input en, input rep, input [5:0] tg,
                         input [1:0] op, input us);
        rule = {13'd0, us, op, tg, rep, en, ed, src};
    endfunction

    // --- Stimulus edges: time (ns), source, levels of its bank after the edge ------------
    real    t_edge [0:10000];
    integer s_edge [0:10000];
    reg [15:0] l_edge [0:10000];
    integer nedge = 0;
    task toggle(input integer s);
        begin
            drv[s] = ~drv[s];
            t_edge[nedge] = $realtime; s_edge[nedge] = s; l_edge[nedge] = drv[16 * (s / 16) +: 16];
            nedge = nedge + 1;
        end
    endtask

    // --- Record parser: every record from the start (times accumulate) ----------------------
    reg [47:0] ev_t [0:100000];
    integer    ev_b [0:100000], ev_raw [0:100000];
    reg [15:0] ev_l [0:100000];
    integer nev, ntim, nsync, nbad, last_sync_raw;
    reg [63:0] sync_lev;
    task parse_all;
        integer p;
        reg [47:0] t;
        reg [31:0] r;
        begin
            p = 0; nev = 0; ntim = 0; nsync = 0; nbad = 0; t = 0;
            while (p < nrec) begin
                r = rec[p];
                case (r[31:29])
                3'b101: begin
                    if (p + 3 >= nrec) p = nrec;
                    else begin
                        if (r[28:16] != 0) nbad = nbad + 1;
                        t = {r[15:0], rec[p + 1]};
                        sync_lev = {rec[p + 3], rec[p + 2]};
                        last_sync_raw = p;
                        nsync = nsync + 1;
                        p = p + 4;
                    end
                end
                3'b100: begin t = t + r[28:0]; ntim = ntim + 1; p = p + 1; end
                3'b110, 3'b111: begin nbad = nbad + 1; p = p + 1; end
                default: begin
                    t = t + r[28:16];
                    ev_t[nev] = t; ev_b[nev] = r[30:29]; ev_l[nev] = r[15:0]; ev_raw[nev] = p;
                    nev = nev + 1;
                    p = p + 1;
                end
                endcase
            end
        end
    endtask
    // Compare events e0.. with edges k0.. one to one: bank, levels, and the time from the
    // edge to its timestamp, which must stay within one half cycle (spread qmin..qmax).
    real qmin, qmax;
    task check_edges(input integer e0, input integer k0, input integer n, input [8*16:1] what);
        integer j;
        real dtv;
        begin
            qmin = 1e9; qmax = -1e9;
            for (j = 0; j < n; j = j + 1) begin
                if (ev_b[e0 + j] != s_edge[k0 + j] / 16 || ev_l[e0 + j] !== l_edge[k0 + j]) begin
                    if (errors < 20) $display("%0s %0d: bank %0d levels %04x, want bank %0d levels %04x", what, j,
                        ev_b[e0 + j], ev_l[e0 + j], s_edge[k0 + j] / 16, l_edge[k0 + j]);
                    errors = errors + 1;
                end
                dtv = ev_t[e0 + j] * 10.0 - t_edge[k0 + j];
                if (dtv < qmin) qmin = dtv;
                if (dtv > qmax) qmax = dtv;
            end
            $display("%0s: %0d edges, timestamp spread %0.2f ns", what, n, qmax - qmin);
            if (qmax - qmin > 10.001) errors = errors + 1;
        end
    endtask

    initial begin #20000000; $display("timeout at %0t", $time); $display("FAIL"); $finish; end
    integer m0, m1, e0, k0, n0;
    reg [31:0] v;
    real lat, lat_min, lat_max, tt, t_a, q_lo, q_hi;
    initial begin
        #200;
        // ---------------------------------------------------------------- events --------
        wr(6'h31, 32'hFFFF_FFFF);
        wr(6'h32, 32'h0FFF_FFFF);                    // the 60 sources
        wr(6'h02, 32'h0001_0000);
        #1000;
        // one edge at a time, more than a cycle apart, on any of the 60 sources
        for (i = 0; i < 400; i = i + 1) begin
            #(41 + $urandom(seed) % 400 + ($urandom(seed) % 1000) / 1000.0);
            toggle($urandom(seed) % 60);
        end
        // long silences: a record whose dt needs a timer (400 us), then timers sent
        // alone before dt overflows (2.5 ms; TMAX 1 ms here)
        #400000;
        toggle(2);
        #100;
        toggle(37);
        #2500000;
        toggle(55);
        #2000;
        parse_all;
        $display("events: %0d records, %0d events, %0d timers, %0d sync", nrec, nev, ntim, nsync);
        if (nev != nedge || nsync != 1 || nbad != 0 || ntim < 4) begin
            $display("events: %0d events for %0d edges, %0d timers (want 4 or more), %0d bad", nev, nedge, ntim, nbad);
            errors = errors + 1;
        end else check_edges(0, 0, nedge, "single edges");
        q_lo = qmin; q_hi = qmax;                    // timestamp minus edge time, in ns
        if (sync_lev !== 64'd0) begin $display("first sync levels %016x", sync_lev); errors = errors + 1; end

        // several banks in one cycle: banks 0, 2, 3 at the same instant
        m0 = nrec; k0 = nedge;
        @(posedge clk) #4;
        toggle(3); toggle(40); toggle(50);
        #200;
        // banks 3 and 1 in the same cycle, bank 3 in its first half, bank 1 in its second
        @(negedge clk) #2 toggle(51);
        @(posedge clk) #2 toggle(20);
        t_a = t_edge[nedge - 2];
        #200;
        parse_all;
        e0 = 0; while (e0 < nev && ev_raw[e0] < m0) e0 = e0 + 1;
        if (nev - e0 != 5) begin
            $display("simultaneous: %0d records, want 5", nev - e0); errors = errors + 1;
        end else begin
            // same time, banks ascending, levels of each bank
            if (ev_b[e0] != 0 || ev_b[e0 + 1] != 2 || ev_b[e0 + 2] != 3 ||
                ev_t[e0 + 1] != ev_t[e0] || ev_t[e0 + 2] != ev_t[e0] ||
                rec[ev_raw[e0 + 1]][28:16] != 0 || rec[ev_raw[e0 + 2]][28:16] != 0 ||
                ev_l[e0] !== l_edge[k0] || ev_l[e0 + 1] !== l_edge[k0 + 1] || ev_l[e0 + 2] !== l_edge[k0 + 2]) begin
                $display("simultaneous banks 0, 2, 3: banks %0d %0d %0d, times %0d %0d %0d", ev_b[e0], ev_b[e0 + 1],
                         ev_b[e0 + 2], ev_t[e0], ev_t[e0 + 1], ev_t[e0 + 2]);
                errors = errors + 1;
            end
            // banks 1 and 3: one cycle, time of its first changed half (bank 3's edge)
            if (ev_b[e0 + 3] != 1 || ev_b[e0 + 4] != 3 || ev_t[e0 + 4] != ev_t[e0 + 3] ||
                ev_l[e0 + 3] !== l_edge[k0 + 4] || ev_l[e0 + 4] !== l_edge[k0 + 3] ||
                ev_t[e0 + 3] * 10.0 - t_a < q_lo - 0.001 || ev_t[e0 + 3] * 10.0 - t_a > q_hi + 0.001) begin
                $display("banks 1 and 3: banks %0d %0d, times %0d %0d, edge of bank 3 at %0.1f ns", ev_b[e0 + 3],
                         ev_b[e0 + 4], ev_t[e0 + 3], ev_t[e0 + 4], t_a);
                errors = errors + 1;
            end
            $display("simultaneous: banks %0d %0d %0d at %0d, banks %0d %0d at %0d", ev_b[e0], ev_b[e0 + 1],
                     ev_b[e0 + 2], ev_t[e0], ev_b[e0 + 3], ev_b[e0 + 4], ev_t[e0 + 3]);
        end

        // ---------------------------------------------------------------- inputs --------
        rd(6'h33, v); if (v !== drv[31:0]) begin $display("IN_LO %08x want %08x", v, drv[31:0]); errors = errors + 1; end
        rd(6'h34, v); if (v !== drv[63:32]) begin $display("IN_HI %08x want %08x", v, drv[63:32]); errors = errors + 1; end
        drv[59] = 1'b1; drv[53] = 1'b0; drv[52] = 1'b1;
        #100;
        rd(6'h37, v); if (v[2:0] !== 3'b101) begin $display("IO_STATUS %b", v[2:0]); errors = errors + 1; end
        drv[59] = 1'b0; drv[53] = 1'b1; drv[52] = 1'b0;
        #100;
        rd(6'h37, v); if (v[2:0] !== 3'b010) begin $display("IO_STATUS %b", v[2:0]); errors = errors + 1; end

        // ---------------------------------------------------------------- units ---------
        wr(6'h02, 0);
        drv[3] = 0;
        #100;
        wr(6'h04, {23'd0, 1'b1, 2'b01, 6'd3});       // unit 0 on IO3, rising
        wr(6'h08, {23'd0, 1'b1, 2'b11, 6'd3});       // unit 1 on IO3, both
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
        wr(6'h20, rule(6'd5, 2'b01, 1, 1, 6'd7, 2'd1, 0));
        wr(6'h25, 32'd0);
        wr(6'h24, rule(6'd61, 2'b01, 1, 1, 6'd32, 2'd2, 0));
        wr(6'h29, 32'd0);
        wr(6'h28, rule(6'd60, 2'b00, 1, 0, 6'd33, 2'd1, 0));
        drv = 0;
        #200;
        lat_min = 1e9; lat_max = 0;
        for (i = 0; i < 40; i = i + 1) begin
            wr(6'h01, 32'h0000_0000);               // all released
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
        // rule 3: target nRST read back (source 52) falling -> shield IO31 high
        wr(6'h01, 32'h0000_0000);
        drv[52] = 1'b1;
        #200;
        wr(6'h2D, 32'd0);
        wr(6'h2C, rule(6'd52, 2'b10, 1, 1, 6'd31, 2'd1, 0));
        #100 drv[52] = 1'b0; tt = $realtime;
        @(posedge pin[31]);
        lat = $realtime - tt;
        $display("rule on target nRST falling -> IO31: %0.1f ns", lat);
        if (lat > 150) errors = errors + 1;
        // rule 3 again: handler input 0 (source 50, active low) falling -> IO30 toggles
        wr(6'h01, 32'h0000_0000);
        drv[50] = 1'b1;
        #200;
        wr(6'h2C, rule(6'd50, 2'b10, 1, 1, 6'd30, 2'd2, 0));
        #100 drv[50] = 1'b0; tt = $realtime;
        @(pin[30]);
        lat = $realtime - tt;
        $display("rule on handler input 0 falling -> IO30: %0.1f ns", lat);
        if (lat > 150) errors = errors + 1;
        rd(6'h2E, v); if (v[7:0] != 1) begin $display("handler rule fired %0d", v[7:0]); errors = errors + 1; end
        // safe state: shield, Pmod and handler outputs off, the Pmod supply kept
        wr(6'h01, 32'hFFFF_FFFF);
        wr(6'h03, 32'hFFFF_0000);
        wr(6'h35, 32'hF);
        wr(6'h36, 32'h1);
        #100;
        if (pm_oe !== 16'hFFFF || h_out !== 4'hF || pmod_en !== 1'b1) begin
            $display("outputs: Pmod oe %h handler %h PMOD_EN %b", pm_oe, h_out, pmod_en); errors = errors + 1;
        end
        @(posedge clk) safe <= 1'b1;
        @(posedge clk) safe <= 1'b0;
        #100;
        if (o_oe !== 0 || pm_oe !== 0 || h_out !== 0) begin
            $display("safe: shield oe %h Pmod oe %h handler %h", o_oe, pm_oe, h_out); errors = errors + 1;
        end
        if (pmod_en !== 1'b1) begin $display("safe: PMOD_EN dropped"); errors = errors + 1; end
        rd(6'h22, v); if (v[25]) begin $display("safe: rule still armed"); errors = errors + 1; end
        // a rule cannot be enabled while the probe is disarmed
        armed = 1'b0;
        wr(6'h20, rule(6'd60, 2'b00, 1, 0, 6'd0, 2'd0, 0));
        rd(6'h22, v); if (v[25]) begin $display("disarmed: rule enabled"); errors = errors + 1; end
        armed = 1'b1;
        wr(6'h20, rule(6'd60, 2'b00, 1, 0, 6'd0, 2'd0, 0));
        rd(6'h22, v); if (!v[25]) begin $display("armed: rule not enabled"); errors = errors + 1; end
        wr(6'h20, 32'h0);

        // ------------------------------------------------- rule edge during a sync record --
        // The capture freezes its previous level while it writes a sync record; a rule must
        // still see one edge once: the edge is swept across the cycles around the start of
        // the capture (sync), each time the rule fires once and misses nothing.
        n0 = 0;
        for (k = 0; k < 16; k = k + 1) begin
            wr(6'h02, 0);
            drv[9] = 1'b0;
            #100;
            wr(6'h21, 32'd0);
            wr(6'h20, rule(6'd9, 2'b01, 1, 1, 6'd12, 2'd2, 0));   // IO9 rising -> IO12 toggles
            @(posedge clk);
            fork
                wr(6'h02, 32'h0001_0000);
                begin #(5.0 * k + 3); drv[9] = 1'b1; end
            join
            #400;
            rd(6'h22, v);
            if (v[7:0] != 1 || v[19:16] != 0) begin
                if (n0 < 5) $display("edge %0d ns after the capture start: rule fired %0d, missed %0d", 5 * k + 3,
                                     v[7:0], v[19:16]);
                n0 = n0 + 1;
            end
        end
        $display("rule edge around a sync record: %0d of 16 positions wrong", n0);
        if (n0) errors = errors + 1;
        wr(6'h20, 32'h0);
        wr(6'h02, 0);
        wr(6'h01, 32'h0);

        // ---------------------------------------------------------------- overflow ------
        // the reader stops: the staging FIFO fills, entries are lost, then a sync record
        // gives the time and levels again and the following edges are timed right
        drain = 1'b0;
        wr(6'h31, 32'h0000_0001);
        wr(6'h32, 32'h0);
        wr(6'h02, 32'h0001_0000);
        #200;
        n0 = nrec;
        for (i = 0; i < 400; i = i + 1) begin toggle(0); #(100); end
        drain = 1'b1;
        while (e_level != 0 || st.busy || rv) #100;
        k0 = nedge;
        for (i = 0; i < 10; i = i + 1) begin #(100 + $urandom(seed) % 50); toggle(0); end
        #1000;
        while (e_level != 0 || st.busy || rv) #100;
        parse_all;
        m1 = 0;
        for (i = n0; i < nrec; i = i + 1) if (rec[i][31:29] == 3'b101) m1 = m1 + 1;
        $display("overflow: %0d records after %0d edges, %0d sync records, %0d losses", nrec - n0, 410, m1, nlost);
        // one sync when capture restarts, one after the loss
        if (m1 != 2 || nlost == 0) errors = errors + 1;
        e0 = nev - 10;
        if (ev_raw[e0] < last_sync_raw) begin $display("overflow: edges before the last sync"); errors = errors + 1; end
        else check_edges(e0, k0, 10, "after resync");

        $display("tb_rawio: %0d errors", errors);
        if (errors) $display("FAIL"); else $display("PASS");
        $finish;
    end
endmodule
