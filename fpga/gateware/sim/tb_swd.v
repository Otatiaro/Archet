// Test bench of the SWD / JTAG / cJTAG engine against target models, through the IO
// cells (yosys models), level translators and cable delays.
//
//   TGT = 0: SWD target (DP + MEM-AP); 1: JTAG TAP, TDO on its own pin, DDR input
//   register on the engine clock; 2: the same TAP behind a cJTAG OScan1 adapter.
//   DIV: SWCLK divider (50 MHz / DIV). SDLY: sample delay (half cycles, 10 ns).
//   TPD: one-way delay probe pin -> target pin (translator + cable), TCO: target.
`timescale 1ns/1ps
module tb_swd;
`ifdef TGT_JTAG
    localparam integer TGT = 1;
`elsif TGT_CJTAG
    localparam integer TGT = 2;
`else
    localparam integer TGT = 0;
`endif
    parameter integer DIV = 1;
    parameter integer SDLY = 4;
    parameter real    TPD = 5.0;
    parameter real    TCO = 5.0;
    parameter integer SWEEP = 0;        // 1: short functional run (delay window search)
    parameter integer TRN = 0;          // SWD turnaround cycles - 1 (engine and target)
    parameter integer IDLE = 0;         // idle cycles after each transfer
    parameter integer DATAPH = 0;       // data phase after WAIT / FAULT (target: ORUNDETECT)
    // Back-pressure on the block read, with an 8-word result FIFO: 1 the bench stops
    // reading until the FIFO is full, waits, then drains it; 2 it reads one word every
    // 58 to 80 cycles, slower than the engine, so that the FIFO fills then hovers at full
    // and the engine waits for room at varying points of a transfer.
    parameter integer STALL = 0;
    localparam integer RAW = STALL ? 3 : 8;     // result FIFO: 2^RAW words
    integer errors = 0;

    reg sclk = 1'b0;
    always #10 sclk = ~sclk;
    reg clk_s = 1'b0;                   // SWO sampling clock, 137.5 MHz
    initial begin #1.3; forever #3.6364 clk_s = ~clk_s; end
    reg rst = 1'b1;
    reg [5:0] us = 0;
    always @(posedge sclk) us <= us == 49 ? 0 : us + 1;

    // --- Engine --------------------------------------------------------------------------
    reg  [15:0] cfg_div = DIV;
`ifdef ECP5
    // ECP5 IO cells (port/ecp5/cells.v): outputs 3 cycles later, inputs one cycle
    // later than on the iCE40, so the same sample point is 8 half-cycles further
    localparam integer SDLY_IO = 8;
`else
    localparam integer SDLY_IO = 0;
`endif
    reg  [5:0]  cfg_sdly = SDLY + SDLY_IO;
    reg  [1:0]  cfg_mode = 0;
    reg  [7:0]  cfg_retry = 8;
    wire [1:0]  cfg_trn = TRN;
    wire [5:0]  cfg_idle = IDLE;
    reg         clear_err = 1'b0, abort = 1'b0;
    wire        c_empty, c_re;
    wire [7:0]  c_rd;
    reg         t_we = 1'b0;
    reg  [7:0]  t_wd;
    wire        r_we, r_mark, r_full, pin_we, idle, err;
    wire [31:0] r_wd;
    reg         r_flush = 1'b0;
    always @(posedge sclk) r_flush <= r_we && r_mark;
    wire [3:0]  pin_wd;
    wire        o_clk0, o_clk1, o_dio, o_oe, o_tdi;
    wire        i_dio0, i_dio1, i_tdo0, i_tdo1;
    afifo #(.DW(8), .AW(11)) cf (
        .wclk(sclk), .we(t_we), .wd(t_wd), .wfull(), .wovf(),
        .rclk(sclk), .re(c_re), .rd(c_rd), .rempty(c_empty), .rlevel(), .rfree(), .rflush(abort));
    swd_engine eng (
        .clk(sclk), .rst(rst), .cfg_div(cfg_div), .cfg_sdly(cfg_sdly), .cfg_trn(cfg_trn),
        .cfg_mode(cfg_mode), .cfg_dataph(DATAPH != 0), .cfg_retry(cfg_retry), .cfg_idle(cfg_idle),
        .tick_us(us == 0), .clear_err(clear_err), .abort(abort),
        .c_empty(c_empty), .c_re(c_re), .c_rd(c_rd),
        .r_we(r_we), .r_wd(r_wd), .r_mark(r_mark), .r_full(r_full),
        .o_clk0(o_clk0), .o_clk1(o_clk1), .o_dio(o_dio), .o_oe(o_oe), .o_tdi(o_tdi),
        .i_dio0(i_dio0), .i_dio1(i_dio1), .i_tdo0(i_tdo0), .i_tdo1(i_tdo1), .pin_we(pin_we), .pin_wd(pin_wd),
        .idle(idle), .err(err));
    reg         r_pop = 1'b0;
    wire [31:0] r_rd;
    wire [RAW:0] r_level;
    wire        r_ovf;
    sfifo #(.DW(32), .AW(RAW)) rf (
        .clk(sclk), .rst(rst), .we(r_we), .wd(r_wd), .full(r_full), .ovf(r_ovf),
        .re(r_pop), .rd(r_rd), .empty(), .level(r_level));
    // the engine must never push into a full result FIFO (the word would be lost)
    integer n_full = 0;
    always @(posedge sclk) begin
        if (r_ovf) begin $display("%0t: result FIFO overflow", $time); errors = errors + 1; end
        if (r_full) n_full = n_full + 1;
    end

    // --- Pins (FPGA side) ------------------------------------------------------------------
    wire p_swclk, p_swdio, p_dir, p_tdi, p_tdo;
    SB_IO #(.PIN_TYPE(6'b0100_01)) io_clk (.PACKAGE_PIN(p_swclk), .OUTPUT_CLK(sclk),
        .CLOCK_ENABLE(1'b1), .D_OUT_0(o_clk0), .D_OUT_1(o_clk1));
    SB_IO #(.PIN_TYPE(6'b1101_00)) io_dio (.PACKAGE_PIN(p_swdio), .INPUT_CLK(sclk),
        .OUTPUT_CLK(sclk), .CLOCK_ENABLE(1'b1), .OUTPUT_ENABLE(o_oe), .D_OUT_0(o_dio),
        .D_IN_0(i_dio0), .D_IN_1(i_dio1));
    SB_IO #(.PIN_TYPE(6'b0101_01)) io_dir (.PACKAGE_PIN(p_dir), .OUTPUT_CLK(sclk),
        .CLOCK_ENABLE(1'b1), .D_OUT_0(o_oe));
    SB_IO #(.PIN_TYPE(6'b0101_01)) io_tdi (.PACKAGE_PIN(p_tdi), .OUTPUT_CLK(sclk),
        .CLOCK_ENABLE(1'b1), .D_OUT_0(o_tdi));
    // TDO: its own pin, DDR input register on the engine clock (as SWDIO).
    SB_IO #(.PIN_TYPE(6'b0000_00)) io_tdo (.PACKAGE_PIN(p_tdo), .INPUT_CLK(sclk),
        .CLOCK_ENABLE(1'b1), .D_IN_0(i_tdo0), .D_IN_1(i_tdo1));

    // --- Translators and cable -------------------------------------------------------------
    wire t_swclk, t_swdio, t_tdi, t_tdo;
    wire dir_t;
    assign #(TPD) t_swclk = p_swclk;
    assign #(TPD) t_tdi = p_tdi;
    assign #(TPD) dir_t = p_dir;
    wire fwd, back;
    assign #(TPD) fwd = p_swdio;
    assign t_swdio = dir_t ? fwd : 1'bz;
    assign #(TPD) back = t_swdio;
    assign p_swdio = p_dir ? 1'bz : back;   // the translator drives the FPGA side when DIR = 0
    assign #(TPD) p_tdo = t_tdo;

    generate
    if (TGT == 0) begin : g_swd
        swd_target #(.TCO(TCO), .TRN(TRN + 1)) tgt (.swclk(t_swclk), .swdio(t_swdio));
        assign t_tdo = 1'b0;
    end else if (TGT == 1) begin : g_jtag
        jtag_target #(.TCO(TCO), .CJTAG(0)) tgt (.tck_in(t_swclk), .tms_in(t_swdio),
            .tdi_in(t_tdi), .tdo_out(t_tdo), .tmsc());
        pullup (t_swdio);
    end else begin : g_cjtag
        jtag_target #(.TCO(TCO), .CJTAG(1)) tgt (.tck_in(t_swclk), .tms_in(1'b0),
            .tdi_in(1'b0), .tdo_out(), .tmsc(t_swdio));
        assign t_tdo = 1'b0;
    end
    endgenerate

    // Bus contention on the target side (probe and target both driving).
    // (zero-width overlaps at the OScan1 TDO -> nTDI handover are ignored)
    always @(t_swdio) if (t_swdio === 1'bx && !rst) #0.5 if (t_swdio === 1'bx) begin
        if (errors < 10) $display("%0t: SWDIO contention", $time);
        errors = errors + 1;
    end

    // SWCLK must not stop (more than 1.5 bit) during an SWD transfer between the start bit
    // of the request and the sampling of the third ACK bit: target model in REQ, in the
    // turnaround before the ACK, or in ACK (it leaves ACK on the edge where the host
    // samples the third bit). Stops elsewhere (between transfers, after the
    // ACK while the engine decides) are expected. Sequences are not checked: the target
    // model takes the ones of a line reset for a request; nor is a "request" whose start
    // bit the probe did not drive (the pull-up level read after a missing answer).
    integer n_bad_stop = 0;
`ifndef TGT_JTAG
`ifndef TGT_CJTAG
    real    swclk_t = 0;
    integer swclk_st = 0, swclk_cnt = 0;
    reg     swclk_dir = 1'b0;       // the probe drove SWDIO at the last edge
    reg     req_driven = 1'b0;      // ... and at the start bit of the current request
    reg     idle_due = 0;           // a transaction ended, fewer than 8 idle cycles since
    integer idle_seen = 0, n_no_idle = 0;
    always @(posedge t_swclk) begin
        if (swclk_t > 0 && $realtime - swclk_t > 1.5 * 20.0 * DIV && eng.op == 8'h01 &&
            ((swclk_st == 1 && req_driven) || swclk_st == 2 || swclk_st == 3)) begin
            if (n_bad_stop < 5)
                $display("%0t: SWCLK stopped %0.0f ns inside a transfer (target state %0d, count %0d)",
                         $time, $realtime - swclk_t, swclk_st, swclk_cnt);
            n_bad_stop = n_bad_stop + 1;
            errors = errors + 1;
        end
        swclk_t = $realtime;
        swclk_dir = dir_t;
        // idle cycles after a transaction: SWDIO driven low by the probe, target waiting
        if (idle_due && swclk_st == 0 && dir_t === 1'b1 && t_swdio === 1'b0) begin
            idle_seen = idle_seen + 1;
            if (idle_seen >= 8) idle_due = 0;
        end
        #1;
        // the target finished a transaction (read turnaround, write data, data phase)
        if (g_swd.tgt.st == 0 && (swclk_st == 7 || swclk_st == 6 || swclk_st == 9)) begin
            idle_due = 1; idle_seen = 0;
        end
        if (g_swd.tgt.st != 0) idle_due = 0;    // a new request started
        // a request whose start bit the probe drove (not the pull-up read after no answer)
        if (g_swd.tgt.st == 1 && swclk_st == 0) req_driven = swclk_dir;
        swclk_st = g_swd.tgt.st;
        swclk_cnt = g_swd.tgt.cnt;
    end
    // ADIv5 B4.1.1 / B4.1.4: after a transaction the probe starts a new request or clocks
    // at least 8 idle cycles before stopping SWCLK. Error when the engine has nothing more
    // to do (idle, or in a DELAY) with SWCLK stopped and fewer idle cycles than that.
    always @(posedge sclk)
        if (idle_due && (idle || eng.st == 5'd2) && $realtime - swclk_t > 20.0 * DIV * 4 + 100) begin
            if (n_no_idle < 5)
                $display("%0t: SWCLK stopped after a transaction with %0d idle cycles", $time, idle_seen);
            n_no_idle = n_no_idle + 1;
            errors = errors + 1;
            idle_due = 0;
        end
`endif
`endif

    // --- Command and result helpers ----------------------------------------------------------
    task push_byte(input [7:0] b);
        begin @(posedge sclk) begin t_we <= 1'b1; t_wd <= b; end end
    endtask
    task cmd(input [31:0] w);
        begin
            push_byte(w[7:0]); push_byte(w[15:8]); push_byte(w[23:16]); push_byte(w[31:24]);
            @(posedge sclk) t_we <= 1'b0;
        end
    endtask
    task wait_idle;
        begin
            repeat (8) @(posedge sclk);
            while (!idle) @(posedge sclk);
            repeat (4) @(posedge sclk);
        end
    endtask
    // pop one 32-bit result (waits for it)
    task get(output [31:0] w);
        integer k;
        begin
            k = 0;
            while (r_level < 1 && k < 200000) begin @(posedge sclk); k = k + 1; end
            if (k == 200000) begin $display("%0t: result timeout", $time); errors = errors + 1; w = 32'hxxxxxxxx; end
            else begin
                @(posedge sclk) r_pop <= 1'b1;
                @(posedge sclk) r_pop <= 1'b0;
                @(posedge sclk) w = r_rd;
            end
        end
    endtask
    // block read under back-pressure (STALL = 2): one word every 58 to 80 cycles, slower
    // than the engine (50 cycles per word at DIV = 1; 58 through the ECP5 cells, whose
    // latency adds 8 cycles to the round trip of each transfer)
    integer slow_k = 0;
    task get_slow(output [31:0] w);
        begin
            if (STALL == 2) begin
                repeat (55 + SDLY_IO + (slow_k * 7) % 23) @(posedge sclk);
                slow_k = slow_k + 1;
            end
            get(w);
        end
    endtask
    task chk(input [31:0] got, input [31:0] want, input [8*24:1] what);
        if (got !== want) begin
            if (errors < 20) $display("%0t: %0s: got %08x want %08x", $time, what, got, want);
            errors = errors + 1;
        end
    endtask

    // SWD helpers: req = {A3, A2, RnW, APnDP}
    function [31:0] xfer(input ap, input rnw, input [1:0] a, input [15:0] n);
        xfer = {n, 4'd0, a, rnw, ap, 8'h01};
    endfunction
    task swd_write(input ap, input [1:0] a, input [31:0] v);
        reg [31:0] s;
        begin
            cmd(xfer(ap, 1'b0, a, 1)); cmd(v);
            get(s); chk(s, 32'h0001_0001, "write status");
        end
    endtask
    task swd_read(input ap, input [1:0] a, output [31:0] v);
        reg [31:0] s;
        begin
            cmd(xfer(ap, 1'b1, a, 1));
            get(v); get(s); chk(s, 32'h0001_0001, "read status");
        end
    endtask
    task line_reset;
        begin
            cmd({16'd51, 8'd0, 8'h02}); cmd(32'hFFFF_FFFF); cmd(32'hFFFF_FFFF);
            cmd({16'd16, 8'd0, 8'h02}); cmd(32'h0000_E79E);
            cmd({16'd51, 8'd0, 8'h02}); cmd(32'hFFFF_FFFF); cmd(32'hFFFF_FFFF);
            cmd({16'd8, 8'd0, 8'h02});  cmd(32'h0);
        end
    endtask

    // JTAG helpers
    task jtag_reset;      // 5 x TMS 1, then TMS 0: Run-Test/Idle
        begin
            cmd({16'd5, 8'h04, 8'h10}); cmd(32'h0);
            cmd({16'd1, 8'h00, 8'h10}); cmd(32'h0);
        end
    endtask
    task jtag_ir(input [4:0] v);
        begin cmd({16'd5, 8'h02, 8'h11}); cmd({27'd0, v}); end
    endtask

    // --- Scenario --------------------------------------------------------------------------
    reg [31:0] v, s, w, t0, t1;
    integer k, n;
    initial begin
        repeat (5) @(posedge sclk);
        rst = 1'b0;
        repeat (5) @(posedge sclk);
        if (TGT == 0) begin
            line_reset;
            swd_read(0, 2'd0, v);
            chk(v, 32'h6BA0_2477, "IDCODE");
            if (DATAPH) swd_write(0, 2'd1, 32'h0000_0001);     // CTRL/STAT.ORUNDETECT
            if (SWEEP) begin
                // short check for the delay window search
                swd_write(0, 2'd2, 32'h0);
                swd_write(1, 2'd0, 32'h2300_0012);
                swd_write(1, 2'd1, 32'h0000_0040);
                cmd(xfer(1, 1'b0, 2'd3, 4));
                for (k = 0; k < 4; k = k + 1) cmd(32'h1234_0000 + k * 32'h0101_0101);
                get(s); chk(s, 32'h0004_0001, "block write status");
                swd_write(1, 2'd1, 32'h0000_0040);
                cmd(xfer(1, 1'b1, 2'd3, 4));
                cmd(xfer(0, 1'b1, 2'd3, 1));
                get(v);
                for (k = 0; k < 3; k = k + 1) begin get(v); chk(v, 32'h1234_0000 + k * 32'h0101_0101, "block read"); end
                get(s); get(v); chk(v, 32'h1234_0000 + 3 * 32'h0101_0101, "RDBUFF"); get(s);
            end else begin
                // memory access through the MEM-AP
                swd_write(0, 2'd2, 32'h0);                  // SELECT
                swd_write(1, 2'd0, 32'h2300_0012);          // CSW: word, auto-increment
                swd_write(1, 2'd1, 32'h0000_0100);          // TAR
                n = 64;
                cmd(xfer(1, 1'b0, 2'd3, n));
                for (k = 0; k < n; k = k + 1) cmd(32'hA5000000 ^ (k * 32'h01010101));
                get(s); chk(s, {16'(n), 16'h0001}, "block write status");
                for (k = 0; k < n; k = k + 1)
                    chk(tgt_mem(64 + k), 32'hA5000000 ^ (k * 32'h01010101), "target memory");
                // block read: posted, first word stale, last one from RDBUFF
                swd_write(1, 2'd1, 32'h0000_0100);
                t0 = $time;
                cmd(xfer(1, 1'b1, 2'd3, n));
                cmd(xfer(0, 1'b1, 2'd3, 1));
                if (STALL == 1) begin
                    // the result FIFO fills up and stays full: the engine must wait
                    while (!r_full) @(posedge sclk);
                    repeat (2000) @(posedge sclk);
                end
                get_slow(v);
                for (k = 0; k < n - 1; k = k + 1) begin
                    get_slow(v); chk(v, 32'hA5000000 ^ (k * 32'h01010101), "block read");
                end
                get(s); chk(s, {16'(n), 16'h0001}, "block read status");
                get(v); chk(v, 32'hA5000000 ^ ((n - 1) * 32'h01010101), "RDBUFF");
                get(s);
                t1 = $time;
                $display("block read of %0d words: %0d ns per word (%0.2f MB/s)", n,
                         (t1 - t0) / (n + 1), 4000.0 * (n + 1) / (t1 - t0));

                // WAIT then success within the retry limit
                tgt_wait(3);
                swd_read(0, 2'd0, v); chk(v, 32'h6BA0_2477, "IDCODE after WAIT");
                // WAIT beyond the limit: error, the next command is skipped
                tgt_wait(20);
                cmd(xfer(0, 1'b1, 2'd0, 1));
                get(v); get(s); chk(s, 32'h0000_0012, "WAIT exhausted status");
                cmd(xfer(0, 1'b1, 2'd0, 2));
                get(v); chk(v, 0, "skipped read 0"); get(v); chk(v, 0, "skipped read 1");
                get(s); chk(s, 32'h0000_0020, "skipped status");
                cmd({16'hBEEF, 8'h00, 8'h3F});
                get(v); chk(v, 32'hBEEF_013F, "mark in error");
                wait_idle;
                @(posedge sclk) clear_err <= 1'b1;
                @(posedge sclk) clear_err <= 1'b0;
                tgt_wait(0);
                line_reset;
                swd_read(0, 2'd0, v); chk(v, 32'h6BA0_2477, "IDCODE after clear");
                // FAULT
                tgt_fault;
                cmd(xfer(0, 1'b1, 2'd1, 1));
                get(v); get(s); chk(s, 32'h0000_0014, "FAULT status");
                @(posedge sclk) clear_err <= 1'b1;
                @(posedge sclk) clear_err <= 1'b0;
                // writes answered WAIT (then OK) and FAULT
                tgt_wait(2);
                swd_write(1, 2'd1, 32'h0000_0204);
                chk(tgt_tar(0), 32'h0000_0204, "TAR after write WAIT");
                tgt_fault;
                cmd(xfer(1, 1'b0, 2'd1, 1)); cmd(32'h0000_0300);
                get(s); chk(s, 32'h0000_0014, "write FAULT status");
                chk(tgt_tar(0), 32'h0000_0204, "TAR kept after write FAULT");
                @(posedge sclk) clear_err <= 1'b1;
                @(posedge sclk) clear_err <= 1'b0;
                // parity error on read data
                tgt_badpar;
                cmd(xfer(0, 1'b1, 2'd0, 1));
                get(v); get(s); chk(s, 32'h0000_0019, "parity error status");
                @(posedge sclk) clear_err <= 1'b1;
                @(posedge sclk) clear_err <= 1'b0;
                // no answer (protocol error)
                tgt_mute;
                cmd(xfer(0, 1'b1, 2'd0, 1));
                get(v); get(s); chk(s, 32'h0000_0017, "no answer status");
                @(posedge sclk) clear_err <= 1'b1;
                @(posedge sclk) clear_err <= 1'b0;
                line_reset;
                swd_read(0, 2'd0, v); chk(v, 32'h6BA0_2477, "IDCODE after errors");
                // pins, delay, mark
                cmd({16'd0, 8'h05, 8'h20});
                @(posedge pin_we);
                if (pin_wd !== 4'h5) begin $display("PINS: %h", pin_wd); errors = errors + 1; end
                wait_idle;
                t0 = $time;
                cmd({16'd20, 8'h00, 8'h21});
                cmd({16'h1234, 8'h00, 8'h3F});
                @(posedge r_flush);
                t1 = $time;
                if (t1 - t0 < 20000 || t1 - t0 > 22000) begin
                    $display("DELAY 20 us took %0d ns", t1 - t0); errors = errors + 1;
                end
                get(v); chk(v, 32'h1234_003F, "mark");
                if (tgt_errs(0) != 0) begin
                    $display("target saw %0d parity errors", tgt_errs(0)); errors = errors + 1;
                end
                // data phases after WAIT / FAULT: present with ORUNDETECT only, line left alone
                $display("target data phases after WAIT / FAULT: %0d, line driven during them: %0d",
                         tgt_dph(0), tgt_dph_err(0));
                if ((DATAPH != 0) != (tgt_dph(0) != 0) || tgt_dph_err(0) != 0) errors = errors + 1;
                if (STALL) begin
                    $display("result FIFO full during %0d cycles", n_full);
                    if (n_full < 100) errors = errors + 1;
                end
            end
        end else begin
            if (TGT == 2) begin
                // cJTAG: selection escape, activation packet, then OScan1
                cmd({16'd2, 8'd0, 8'h02}); cmd(32'h3);      // two clocks, TMSC high
                cmd({16'd7, 8'd0, 8'h04});                  // 7 TMSC edges, TCKC high
                cmd({16'd12, 8'd0, 8'h02}); cmd(32'h013);   // OAC, EC, CP
                wait_idle;
                cfg_mode = 2;
            end else cfg_mode = 1;
            jtag_reset;
            jtag_ir(5'h01);
            cmd({16'd32, 8'h01, 8'h11}); cmd(32'h0);
            get(v); chk(v, 32'h1000_0E31, "JTAG IDCODE");
            if (!SWEEP) begin
                // test register: write, read back
                jtag_ir(5'h08);
                cmd({16'd32, 8'h01, 8'h11}); cmd(32'hCAFE_F00D);
                get(v);
                cmd({16'd32, 8'h01, 8'h11}); cmd(32'h1357_9BDF);
                get(v); chk(v, 32'hCAFE_F00D, "JTAG test register");
                // 41-bit DMI-shaped scan: two result words
                jtag_ir(5'h11);
                cmd({16'd41, 8'h01, 8'h11}); cmd(32'h89AB_CDEF); cmd(32'h0000_0123);
                get(v); get(w);
                cmd({16'd41, 8'h01, 8'h11}); cmd(32'h0); cmd(32'h0);
                get(v); get(w);
                chk(v, 32'h89AB_CDEF ^ 32'h5555_5555, "DMI low");
                chk(w, 32'h0000_0123 ^ 32'h0000_0155, "DMI high");
                // per-bit TMS sequence: Select-DR, Capture, Shift 8 bits, Exit1, Update, RTI
                jtag_ir(5'h08);
                cmd({16'd32, 8'h01, 8'h11}); cmd(32'h0000_00A5); get(v);
                cmd({16'd13, 8'h03, 8'h10}); cmd(32'b0_0110_0000_0001); cmd(32'h0);
                get(v); chk((v >> 3) & 32'h7F, 32'h25, "JTAG sequence capture");    // TDO of bits 3..9
                $display("TAP clocks: %0d", tgt_tck(0));
            end
        end
        wait_idle;
        $display("tb_swd TGT=%0d DIV=%0d SDLY=%0d TPD=%0.1f TCO=%0.1f: %0d errors", TGT, DIV, SDLY,
                 TPD, TCO, errors);
        if (errors) $display("FAIL"); else $display("PASS");
        $finish;
    end
    initial begin #20000000; $display("timeout"); $display("FAIL"); $finish; end

    // Access to the target model.
`ifdef TGT_JTAG
    function [31:0] tgt_mem(input integer i); tgt_mem = 0; endfunction
    function integer tgt_errs(input integer d); tgt_errs = 0; endfunction
    function integer tgt_tck(input integer d); tgt_tck = g_jtag.tgt.n_tck; endfunction
    function [31:0] tgt_tar(input integer d); tgt_tar = 0; endfunction
    function integer tgt_dph(input integer d); tgt_dph = 0; endfunction
    function integer tgt_dph_err(input integer d); tgt_dph_err = 0; endfunction
    task tgt_wait(input integer n); ; endtask
    task tgt_fault; ; endtask
    task tgt_badpar; ; endtask
    task tgt_mute; ; endtask
`elsif TGT_CJTAG
    function [31:0] tgt_mem(input integer i); tgt_mem = 0; endfunction
    function integer tgt_errs(input integer d); tgt_errs = 0; endfunction
    function integer tgt_tck(input integer d); tgt_tck = g_cjtag.tgt.n_tck; endfunction
    function [31:0] tgt_tar(input integer d); tgt_tar = 0; endfunction
    function integer tgt_dph(input integer d); tgt_dph = 0; endfunction
    function integer tgt_dph_err(input integer d); tgt_dph_err = 0; endfunction
    task tgt_wait(input integer n); ; endtask
    task tgt_fault; ; endtask
    task tgt_badpar; ; endtask
    task tgt_mute; ; endtask
`else
    function [31:0] tgt_mem(input integer i); tgt_mem = g_swd.tgt.mem[i]; endfunction
    function integer tgt_errs(input integer d); tgt_errs = g_swd.tgt.n_err; endfunction
    function integer tgt_tck(input integer d); tgt_tck = 0; endfunction
    function [31:0] tgt_tar(input integer d); tgt_tar = g_swd.tgt.tar; endfunction
    function integer tgt_dph(input integer d); tgt_dph = g_swd.tgt.n_dph; endfunction
    function integer tgt_dph_err(input integer d); tgt_dph_err = g_swd.tgt.n_dph_err; endfunction
    task tgt_wait(input integer n); g_swd.tgt.wait_n = n; endtask
    task tgt_fault; g_swd.tgt.fault_next = 1'b1; endtask
    task tgt_badpar; g_swd.tgt.bad_par = 1'b1; endtask
    task tgt_mute; g_swd.tgt.mute_next = 1'b1; endtask
`endif
endmodule