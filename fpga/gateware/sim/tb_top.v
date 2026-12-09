// Test bench of the integrated gateware (archet_top, -DSIM): the OCTOSPI model drives
// the board as the firmware will, with every stream running at once:
//   - configuration registers, arming with the watchdog;
//   - an SWD queue (line reset, IDCODE, 256-word block write and read back through
//     the MEM-AP) against the SWD target model, through translators and cable;
//   - an SWO trace (UART, 50 MBd, frames back to back) on the SWO pin;
//   - edges on four raw IOs (event capture) and a rule (IO0 rising -> IO8 high);
//   - a UART echo on the target UART;
//   - blocks read on IRQ, each stream parsed and checked; at the end the watchdog
//     expires and the shield drivers must be released.
`timescale 1ns/1ps
module sim_pll (input wire REFERENCECLK, output reg PLLOUTGLOBAL = 1'b0, output reg LOCK = 1'b0);
    initial begin
        #1000 LOCK = 1'b1;
    end
    always #3.63636 PLLOUTGLOBAL = ~PLLOUTGLOBAL;       // 137.5 MHz
endmodule

module tb_top;
    integer errors = 0, seed = 5, i, k;

    // --- Clocks and pins ---------------------------------------------------------------
    reg refclk = 1'b0;
    always #10 refclk = ~refclk;
    wire mclk, ncs;
    wire [3:0] qio;
    octospi_model #(.T(20.0), .TSAMPLE(4.0 + 5.0 + 1.0), .TCSH(200.0), .DUMMY(13)) mcu (.clk(mclk), .ncs(ncs), .io(qio));
    wire qclk;
    assign #4 qclk = mclk;
    wire irq, sync_out, shield_oe_n, led_link, led_spare;
    wire [15:0] sio;
    reg  [15:0] sio_drv = 0, sio_en = 16'h000F;          // the bench drives IO0..3
    genvar g;
    generate for (g = 0; g < 16; g = g + 1) begin : g_s
        assign sio[g] = sio_en[g] ? sio_drv[g] : 1'bz;
    end endgenerate
    pullup (shield_oe_n);
    reg pps = 1'b0, sync_in = 1'b0;
    wire u_tx, u_rx, io0, nrst, tdi, dir, swclk, swdio;
    reg  swo = 1'b1;
    assign #30 u_rx = u_tx;                               // target UART echo

    archet_top dut (
        .qspi_clk(qclk), .qspi_ncs(ncs), .qspi_io(qio), .fpga_irq(irq), .pps(pps), .refclk(refclk),
        .sync_out(sync_out), .sync_in(sync_in), .shield_io(sio), .shield_oe_n(shield_oe_n),
        .tgt_uart_rx(u_rx), .tgt_uart_tx(u_tx), .tgt_io0(io0), .tgt_nrst(nrst), .tgt_swo(swo),
        .tgt_tdi(tdi), .tgt_swdio_dir(dir), .tgt_swclk(swclk), .tgt_swdio(swdio),
        .led_link(led_link), .led_spare(led_spare));

    // SWD target behind the translators (5 ns each way)
    wire t_swclk, t_swdio, dir_t, fwd, back;
    assign #5 t_swclk = swclk;
    assign #5 dir_t = dir;
    assign #5 fwd = swdio;
    assign t_swdio = dir_t ? fwd : 1'bz;
    assign #5 back = t_swdio;
    assign swdio = dir ? 1'bz : back;
    swd_target #(.TCO(5.0)) tgt (.swclk(t_swclk), .swdio(t_swdio));

    // --- SWO trace: UART 50 MBd, bytes 0, 1, 2 ... back to back ---------------------------
    integer swo_sent = 0;
    reg swo_run = 1'b0;
    always begin : swo_gen
        integer b;
        wait (swo_run);
        b = swo_sent & 8'hFF;
        swo = 1'b0; #20;
        for (k = 0; k < 8; k = k + 1) begin swo = b[k]; #20; end
        swo = 1'b1; #20;
        swo_sent = swo_sent + 1;
    end

    // --- Firmware helpers -----------------------------------------------------------------
    task wreg(input [7:0] a, input [31:0] v); mcu.write_reg(a, v); endtask
    task rreg(input [7:0] a, output [31:0] v); mcu.read_reg(a, v); endtask
    // SWD command words, queued then sent in one stream write
    integer nq = 0;
    task q(input [31:0] w);
        begin
            mcu.wbuf[nq] = w[7:0]; mcu.wbuf[nq + 1] = w[15:8];
            mcu.wbuf[nq + 2] = w[23:16]; mcu.wbuf[nq + 3] = w[31:24];
            nq = nq + 4;
        end
    endtask
    task send_q; begin mcu.write_stream(0, nq); nq = 0; end endtask
    function [31:0] xfer(input ap, input rnw, input [1:0] a, input [15:0] n);
        xfer = {n, 4'd0, a, rnw, ap, 8'h01};
    endfunction

    // --- Uplink parser -----------------------------------------------------------------------
    reg [31:0] swd_res [0:4095];
    integer n_swd = 0;                  // 32-bit result words
    reg [15:0] half_swd;
    reg        have_half = 1'b0;
    integer n_swo_b = 0, n_swo_rec = 0, swo_bad = 0, n_evt = 0, n_evt_ev = 0, n_urx = 0, urx_bad = 0;
    reg [15:0] swo_w [0:65535];
    integer n_swo_w = 0;
    reg [15:0] evt_w [0:65535];
    integer n_evt_w = 0;
    integer nblk = 0, seqs [0:3];
    integer blk_bytes = 0, n_empty = 0, n0 = 0;
    reg [7:0] flags_seen = 0;
    task read_blocks;
        integer st, len, j;
        reg [15:0] w;
        begin
            while (irq) begin
                mcu.read_block(528);
                if (mcu.rbuf[0] === 8'h00) n_empty = n_empty + 1;   // no block ready
                else if (mcu.rbuf[0] !== 8'hA5) begin
                    $display("%0t: bad block sync %02x", $time, mcu.rbuf[0]); errors = errors + 1;
                end else begin
                    st  = mcu.rbuf[1];
                    len = {mcu.rbuf[3], mcu.rbuf[2]};
                    if (mcu.rbuf[4] != (seqs[st] & 255)) begin
                        $display("stream %0d: sequence %0d, want %0d", st, mcu.rbuf[4], seqs[st] & 255);
                        errors = errors + 1;
                    end
                    seqs[st] = seqs[st] + 1;
                    flags_seen = flags_seen | mcu.rbuf[5];
                    nblk = nblk + 1;
                    blk_bytes = blk_bytes + len;
                    for (j = 0; j < len / 2; j = j + 1) begin
                        w = {mcu.rbuf[17 + 2 * j], mcu.rbuf[16 + 2 * j]};
                        case (st)
                        0: if (have_half) begin
                               swd_res[n_swd] = {w, half_swd}; n_swd = n_swd + 1; have_half = 1'b0;
                           end else begin half_swd = w; have_half = 1'b1; end
                        1: begin swo_w[n_swo_w] = w; n_swo_w = n_swo_w + 1; end
                        2: begin evt_w[n_evt_w] = w; n_evt_w = n_evt_w + 1; end
                        default: begin
                            if (w[7:0] !== (n_urx & 8'hFF) || w[15:8] != 0) urx_bad = urx_bad + 1;
                            n_urx = n_urx + 1;
                        end
                        endcase
                    end
                end
            end
        end
    endtask

    // MCU main loop for a while: read blocks on IRQ, kick the watchdog
    task run_for(input integer ns);
        integer t0;
        begin
            t0 = $time;
            while ($time - t0 < ns) begin
                if (irq) read_blocks;
                else #500;
                if (($time / 50000) % 2 == 0) wreg(8'h0C, 0);          // kick
            end
        end
    endtask

    // --- Scenario ---------------------------------------------------------------------------
    reg [31:0] v, t_pps, t_sync;
    integer p, typ, cnt, b, t_rule, nev;
    real tt, lat;
    initial begin
        for (i = 0; i < 4; i = i + 1) seqs[i] = 0;
        #3000;
        // safe state at power-up: shield drivers off, raw IOs released, LEDs off
        if (shield_oe_n !== 1'b1 || sio[15:4] !== 12'hzzz || led_link !== 1'bz) begin
            $display("power-up: OE_N %b IO %b LED %b", shield_oe_n, sio, led_link); errors = errors + 1;
        end
        rreg(8'h00, v); if (v !== 32'h4843_5241) begin $display("ID %08x", v); errors = errors + 1; end
        rreg(8'h02, v); if (!v[8]) begin $display("PLL not locked: status %08x", v); errors = errors + 1; end
        // configuration
        wreg(8'h0D, 50);                                   // block timeout 50 us
        wreg(8'h10, 1);                                    // SWCLK 50 MHz
        wreg(8'h11, {2'd0, 6'd0, 8'd8, 5'd0, 1'b0, 2'd0, 2'd0, 6'd2});
        wreg(8'h19, 15'd352);                              // SWO 50 MBd: 5.5 samples/bit
        wreg(8'h18, {8'd0, 8'd200, 8'd50, 5'd0, 1'b0, 2'd1});  // UART mode, gap 50 cycles
        wreg(8'h1C, 20'd80);                               // target UART 5 Mbaud (40 ns cycles)
        wreg(8'h40 + 8'h02, {15'd0, 1'b1, 16'h000F});      // events on IO0..3
        // a rule enabled before arming stays off
        wreg(8'h40 + 8'h20, {15'd0, 2'd2, 5'd8, 1'b1, 1'b1, 2'b01, 5'd0});
        rreg(8'h40 + 8'h22, v); if (v[25]) begin $display("rule enabled while disarmed"); errors = errors + 1; end
        wreg(8'h0A, 200);                                  // watchdog 200 us
        wreg(8'h0B, 32'h2131_4D41);                        // arm
        rreg(8'h0B, v); if (v[0] !== 1'b1) begin $display("not armed"); errors = errors + 1; end
        wreg(8'h40 + 8'h21, 32'd10);                       // rule 0: 11 x 40 ns
        wreg(8'h40 + 8'h20, {15'd0, 2'd2, 5'd8, 1'b1, 1'b1, 2'b01, 5'd0}); // IO0 rising -> IO8 toggles
        #100;
        if (shield_oe_n !== 1'b0) begin $display("OE_N not driven low when armed"); errors = errors + 1; end
        wreg(8'h0F, 2'b01);                                // LED_LINK on
        #100;
        if (led_link !== 1'b0 || led_spare !== 1'bz) begin $display("LEDs %b %b", led_link, led_spare); errors = errors + 1; end
        wreg(8'h0E, 1);                                    // SYNC_OUT by register
        #100;
        if (sync_out !== 1'b1) begin $display("SYNC_OUT %b", sync_out); errors = errors + 1; end
        wreg(8'h0E, 0);
        // PPS and SYNC_IN: three pulses 5 us apart, SYNC_IN 3 ns after PPS (20 ns units)
        tt = $realtime;
        for (i = 0; i < 3; i = i + 1) begin
            #(tt + 5000.0 * (i + 1) - $realtime) pps = 1'b1; #3 sync_in = 1'b1; #200 pps = 1'b0; sync_in = 1'b0;
            if (i == 1) begin rreg(8'h06, v); t_pps = v; rreg(8'h08, v); t_sync = v; end
        end
        rreg(8'h07, v); if (v != 3) begin $display("PPS count %0d", v); errors = errors + 1; end
        rreg(8'h09, v); if (v != 3) begin $display("SYNC_IN count %0d", v); errors = errors + 1; end
        rreg(8'h06, v); if (v - t_pps < 249 || v - t_pps > 251) begin $display("PPS period %0d x 20 ns", v - t_pps); errors = errors + 1; end
        if (t_sync - t_pps > 1) begin $display("PPS to SYNC_IN %0d x 20 ns for 3 ns", t_sync - t_pps); errors = errors + 1; end

        // everything at once
        swo_run = 1'b1;
        mcu.wbuf[0] = 0;
        // SWD queue: line reset, IDCODE, memory block write then read, marker
        q({16'd51, 8'd0, 8'h02}); q(32'hFFFF_FFFF); q(32'hFFFF_FFFF);
        q({16'd16, 8'd0, 8'h02}); q(32'h0000_E79E);
        q({16'd51, 8'd0, 8'h02}); q(32'hFFFF_FFFF); q(32'hFFFF_FFFF);
        q({16'd8, 8'd0, 8'h02});  q(32'h0);
        q(xfer(0, 1, 2'd0, 1));                            // IDCODE
        q(xfer(0, 0, 2'd2, 1)); q(32'h0);                  // SELECT
        q(xfer(1, 0, 2'd0, 1)); q(32'h2300_0012);          // CSW
        q(xfer(1, 0, 2'd1, 1)); q(32'h0000_0000);          // TAR
        q(xfer(1, 0, 2'd3, 200));
        for (i = 0; i < 200; i = i + 1) q(32'h5A00_0000 + i * 32'h0001_0003);
        send_q;
        q(xfer(1, 0, 2'd1, 1)); q(32'h0000_0000);          // TAR
        q(xfer(1, 1, 2'd3, 200));                          // block read (posted)
        q(xfer(0, 1, 2'd3, 1));                            // RDBUFF
        q({16'hCAFE, 8'd0, 8'h3F});                        // marker
        send_q;
        for (i = 0; i < 100; i = i + 1) mcu.wbuf[i] = i;
        mcu.write_stream(1, 100);                          // UART, echoed by the target

        // raw IO edges and the UART, while the MCU reads blocks
        fork
            begin
                for (i = 0; i < 60; i = i + 1) begin : edges
                    #(500 + $urandom(seed) % 1500);
                    sio_drv[i % 4] = ~sio_drv[i % 4];
                    if (i % 4 == 0 && sio_drv[0]) begin
                        tt = $realtime;
                        @(sio[8]);
                        lat = $realtime - tt;
                        if (lat < 500 || lat > 700) begin
                            $display("rule latency %0.1f ns", lat); errors = errors + 1;
                        end
                    end
                end
            end
            run_for(400000);
        join
        // the SWD queue (about 0.5 ms at 50 MHz) and the last blocks
        while (n_swd < 211 && $time < 2500000) run_for(10000);
        swo_run = 1'b0;
        run_for(120000);                                   // beyond the 50 us block timeout

        // --- checks ---------------------------------------------------------------------------
        // SWD results: IDCODE + status, 3 write statuses, block write status, TAR status,
        // 200 read words + status, RDBUFF + status, marker
        if (n_swd != 2 + 3 + 1 + 1 + 201 + 2 + 1) begin
            $display("SWD results: %0d words", n_swd); errors = errors + 1;
        end else begin
            if (swd_res[0] !== 32'h6BA0_2477) begin $display("IDCODE %08x", swd_res[0]); errors = errors + 1; end
            if (swd_res[5] !== 32'h00C8_0001) begin $display("block write status %08x", swd_res[5]); errors = errors + 1; end
            for (i = 1; i < 200; i = i + 1)
                if (swd_res[7 + i] !== 32'h5A00_0000 + (i - 1) * 32'h0001_0003) begin
                    if (errors < 10) $display("read word %0d: %08x", i - 1, swd_res[7 + i]);
                    errors = errors + 1;
                end
            if (swd_res[208] !== 32'h5A00_0000 + 199 * 32'h0001_0003) begin
                $display("RDBUFF %08x", swd_res[208]); errors = errors + 1;
            end
            if (swd_res[210] !== 32'hCAFE_003F) begin $display("marker %08x", swd_res[210]); errors = errors + 1; end
        end
        // SWO: records of bytes 0, 1, 2 ...
        p = 0;
        while (p + 1 < n_swo_w) begin
            typ = swo_w[p + 1][15:14]; cnt = swo_w[p + 1][13:9] + 1; p = p + 2;
            n_swo_rec = n_swo_rec + 1;
            if (typ != 0) begin swo_bad = swo_bad + 1; cnt = 0; end
            for (k = 0; k < cnt; k = k + 1) begin
                b = k % 2 ? swo_w[p + k / 2][15:8] : swo_w[p + k / 2][7:0];
                if (b != (n_swo_b & 255)) swo_bad = swo_bad + 1;
                n_swo_b = n_swo_b + 1;
            end
            p = p + (cnt + 1) / 2;
        end
        if (swo_bad || n_swo_b != swo_sent) begin
            $display("SWO: %0d bytes received of %0d, %0d bad", n_swo_b, swo_sent, swo_bad); errors = errors + 1;
        end
        // events: one sync record then one record per edge (60 edges on IO0..3)
        p = 0; nev = 0;
        while (p + 1 < n_evt_w) begin
            if (evt_w[p + 1] == 16'h8000) p = p + 6;
            else begin
                if (!evt_w[p + 1][15]) nev = nev + 1;
                p = p + 2;
            end
        end
        if (nev != 60) begin $display("events: %0d records for 60 edges", nev); errors = errors + 1; end
        if (n_urx != 100 || urx_bad) begin $display("UART echo: %0d bytes, %0d bad", n_urx, urx_bad); errors = errors + 1; end
        $display("blocks %0d (%0d payload bytes, %0d empty reads): SWD %0d words, SWO %0d bytes in %0d records, events %0d, UART %0d",
                 nblk, blk_bytes, n_empty, n_swd, n_swo_b, n_swo_rec, nev, n_urx);

        // +stall: the MCU stops reading blocks while SWD results and events pile up beyond
        // the stream FIFOs (run with a small SPRAM_AW). The engine must wait and lose
        // nothing; the event capture must drop records, flag it and resynchronise.
        if ($test$plusargs("stall")) begin
            n0 = n_swd;
            for (i = 0; i < 3; i = i + 1) begin
                q(xfer(1, 0, 2'd1, 1)); q(32'h0000_0000);  // TAR
                q(xfer(1, 1, 2'd3, 200));                  // block read (posted)
                q(xfer(0, 1, 2'd3, 1));                    // RDBUFF
            end
            q({16'hBEEF, 8'd0, 8'h3F});
            send_q;
            for (i = 0; i < 30; i = i + 1) begin           // 1.5 ms, 1,200 edges, no block read
                for (k = 0; k < 40; k = k + 1) begin #1250 sio_drv[k % 4] = ~sio_drv[k % 4]; end
                wreg(8'h0C, 0);
            end
            rreg(8'h02, v);
            if (v[1] !== 1'b1 || v[3] !== 1'b0 || v[4] !== 1'b0) begin
                $display("stall: status %08x (want events lost, engine waiting without error)", v);
                errors = errors + 1;
            end
            while (n_swd < n0 + 613 && $time < 11000000) run_for(10000);
            run_for(120000);
            if (n_swd != n0 + 613) begin
                $display("stall: %0d SWD result words of 613", n_swd - n0); errors = errors + 1;
            end else begin
                for (b = 0; b < 3; b = b + 1) begin
                    for (i = 1; i < 200; i = i + 1)
                        if (swd_res[n0 + 204 * b + 1 + i] !== 32'h5A00_0000 + (i - 1) * 32'h0001_0003) begin
                            if (errors < 10) $display("stall: read %0d word %0d: %08x", b, i - 1, swd_res[n0 + 204 * b + 1 + i]);
                            errors = errors + 1;
                        end
                    if (swd_res[n0 + 204 * b + 202] !== 32'h5A00_0000 + 199 * 32'h0001_0003) errors = errors + 1;
                end
                if (swd_res[n0 + 612] !== 32'hBEEF_003F) begin $display("stall: marker %08x", swd_res[n0 + 612]); errors = errors + 1; end
            end
            p = 0; nev = 0; cnt = 0;
            while (p + 1 < n_evt_w) begin
                if (evt_w[p + 1] == 16'h8000) begin p = p + 6; cnt = cnt + 1; end
                else begin
                    if (!evt_w[p + 1][15]) nev = nev + 1;
                    p = p + 2;
                end
            end
            if (p != n_evt_w || cnt < 2 || nev >= 60 + 1200 || !flags_seen[1]) begin
                $display("stall: events %0d of 1260, %0d sync records, %0d words parsed of %0d, flags %02x",
                         nev, cnt, p, n_evt_w, flags_seen);
                errors = errors + 1;
            end
            $display("stall: 613 SWD words kept, %0d events of 1260 with %0d sync records", nev, cnt);
        end

        // watchdog: stop kicking, the shield drivers must be released
        #300000;
        rreg(8'h0B, v);
        if (v[1:0] !== 2'b10 || shield_oe_n !== 1'b1 || sio[8] !== 1'bz) begin
            $display("watchdog: arm/expired %b, OE_N %b, IO8 %b", v[1:0], shield_oe_n, sio[8]); errors = errors + 1;
        end
        $display("tb_top: %0d errors", errors);
        if (errors) $display("FAIL"); else $display("PASS");
        $finish;
    end
    initial begin #14000000; $display("timeout"); $display("FAIL"); $finish; end
endmodule
