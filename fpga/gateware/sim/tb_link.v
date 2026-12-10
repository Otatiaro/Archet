// Test bench of the MCU link: OCTOSPI model -> SB_IO DDR cells -> qspi_slave, with
// register accesses (CDC handshake), a downlink stream (async FIFO) and the uplink
// block former fed by four FIFOs (three SPRAM, one EBR).
//
// iverilog -g2012 -P tb_link.T=20.0 -o tb_link.vvp tb_link.v octospi_model.v
//     ../rtl/{lib,qspi_slave,spram_fifo,uplink}.v $YOSYS/share/ice40/cells_sim.v
`timescale 1ns/1ps
module tb_link;
    parameter real T = 20.0;       // QSPI clock period
    parameter real TSYS = 40.0;    // system clock period
    parameter integer SEED = 1;
    parameter integer DUMMY = 13;
    integer seed = SEED;
    integer errors = 0;

    // --- Clocks ----------------------------------------------------------------------
    reg sclk = 1'b0;
    initial begin
        #($urandom(seed) % 20);
        forever #(TSYS / 2) sclk = ~sclk;
    end
    wire mclk, ncs;
    wire [3:0] io;
    octospi_model #(.T(T), .TSAMPLE(4.0 + T / 4 + 1.0), .DUMMY(DUMMY), .TCSH(300.0)) mcu (.clk(mclk), .ncs(ncs), .io(io));
    wire qclk;
    assign #4 qclk = mclk;        // fabric routing of the clock to its global buffer

    // --- QSPI pins -------------------------------------------------------------------
    wire [3:0] din_r, din_f, dout_r, dout_f;
    wire       oe;
    genvar g;
    generate for (g = 0; g < 4; g = g + 1) begin : g_io
        SB_IO #(.PIN_TYPE(6'b1000_00)) iob (
            .PACKAGE_PIN(io[g]), .INPUT_CLK(qclk), .OUTPUT_CLK(qclk), .CLOCK_ENABLE(1'b1),
            .OUTPUT_ENABLE(oe), .D_OUT_0(dout_r[g]), .D_OUT_1(dout_f[g]),
            .D_IN_0(din_r[g]), .D_IN_1(din_f[g]));
    end endgenerate

    wire        ds_we;
    wire [1:0]  ds_id;
    wire [7:0]  ds_data;
    wire [10:0] bb_raddr;
    wire [7:0]  bb_rdata;
    wire [1:0]  blk_wgray, blk_rgray, blk_rgray_s;
    wire        ncs_s, rw_stb, rr_stb;
    wire [7:0]  rw_addr, rr_addr;
    wire [31:0] rw_data;
    reg         rr_valid = 1'b0;
    reg  [31:0] rr_data;
    qspi_slave #(.DUMMY(DUMMY)) dut (
        .qclk(qclk), .ncs(ncs), .din_r(din_r), .din_f(din_f), .dout_r(dout_r),
        .dout_f(dout_f), .oe(oe), .ds_we(ds_we), .ds_id(ds_id), .ds_data(ds_data),
        .bb_raddr(bb_raddr), .bb_rdata(bb_rdata), .blk_wgray(blk_wgray),
        .blk_rgray(blk_rgray), .sclk(sclk), .ncs_s(ncs_s), .rw_stb(rw_stb),
        .rw_addr(rw_addr), .rw_data(rw_data), .rr_stb(rr_stb), .rr_addr(rr_addr),
        .rr_valid(rr_valid), .rr_data(rr_data), .blk_rgray_s(blk_rgray_s));

    // --- Register file stub (sys) ------------------------------------------------------
    reg [31:0] regs [0:255];
    integer i;
    initial for (i = 0; i < 256; i = i + 1) regs[i] = 32'h0;
    always @(posedge sclk) begin
        if (rw_stb) regs[rw_addr] <= rw_data;
        rr_valid <= rr_stb;
        rr_data  <= rr_addr == 8'hFF ? 32'h41524348 : regs[rr_addr];
    end

    // --- Downlink stream 0 -----------------------------------------------------------
    wire       d_empty;
    wire [7:0] d_rd;
    reg        d_re = 1'b0, d_v = 1'b0;
    afifo #(.DW(8), .AW(11)) dfifo (
        .wclk(qclk), .we(ds_we && ds_id == 0), .wd(ds_data), .wfull(), .wovf(),
        .rclk(sclk), .re(d_re), .rd(d_rd), .rempty(d_empty), .rlevel(), .rfree(),
        .rflush(1'b0));
    reg [7:0] dexp [0:65535];
    integer dn_sent = 0, dn_got = 0;
    always @(posedge sclk) begin
        d_re <= !d_empty && !d_re && ($urandom(seed) % 4 != 0);
        d_v  <= d_re;
        if (d_v) begin
            if (d_rd !== dexp[dn_got]) begin
                if (errors < 10) $display("DOWN byte %0d: got %02x want %02x", dn_got, d_rd, dexp[dn_got]);
                errors = errors + 1;
            end
            dn_got = dn_got + 1;
        end
    end

    // --- Uplink sources --------------------------------------------------------------
    reg         rst = 1'b1;
    reg  [3:0]  src_we = 0;
    reg  [15:0] src_wd [0:3];
    wire [3:0]  src_rdy;
    wire [63:0] level;
    wire [3:0]  pop, rvalid;
    wire [63:0] rdata;
    reg  [3:0]  flush = 0;
    reg  [15:0] timeout_us = 16'd20;
    reg  [5:0]  us_cnt = 0;
    wire        tick_us = us_cnt == 0;
    always @(posedge sclk) us_cnt <= us_cnt == 49 ? 0 : us_cnt + 1;

    generate for (g = 0; g < 3; g = g + 1) begin : g_sp
        wire [15:0] lvl;
        spram_fifo #(.NB(g == 1 ? 2 : 1)) f (
            .clk(sclk), .rst(rst), .we(src_we[g]), .wslot_we(1'b0), .wslot(2'd0),
            .wd(src_wd[g]), .wready(src_rdy[g]), .wreserve(1'b0), .wcommit(src_we[g]),
            .wfree(), .pop(pop[g]), .rvalid(rvalid[g]), .rd(rdata[16*g +: 16]), .level(lvl));
        assign level[16*g +: 16] = lvl;
    end endgenerate
    wire [8:0] l3;
    reg        rv3 = 1'b0;
    sfifo #(.DW(16), .AW(8)) f3 (
        .clk(sclk), .rst(rst), .we(src_we[3]), .wd(src_wd[3]), .full(), .ovf(),
        .re(pop[3]), .rd(rdata[63:48]), .empty(), .level(l3));
    assign src_rdy[3] = 1'b1;
    assign level[63:48] = {7'd0, l3};
    always @(posedge sclk) rv3 <= pop[3];
    assign rvalid[3] = rv3;

    wire [9:0]  bb_waddr;
    wire [15:0] bb_wd;
    wire        bb_we, irq;
    uplink up (
        .clk(sclk), .rst(rst), .tick_us(tick_us), .timeout_us(timeout_us), .level(level),
        .pop(pop), .rvalid(rvalid), .rdata(rdata), .flush(flush), .flags(8'h5A),
        .info_a(16'h1234), .info_b(16'h5678), .bb_we(bb_we), .bb_waddr(bb_waddr),
        .bb_wd(bb_wd), .blk_wgray(blk_wgray), .blk_rgray_s(blk_rgray_s), .irq(irq));
    block_buf bb (.wclk(sclk), .we(bb_we), .waddr(bb_waddr), .wd(bb_wd), .rclk(qclk),
        .raddr(bb_raddr), .rd(bb_rdata));

    // Writers: word = stream << 13 | counter (13 bits), pushed at random.
    integer pushed [0:3];
    integer quota [0:3];
    integer s;
    initial for (s = 0; s < 4; s = s + 1) begin pushed[s] = 0; quota[s] = 0; src_wd[s] = 0; end
    always @(posedge sclk) begin
        for (s = 0; s < 4; s = s + 1) begin
            if (src_we[s] && src_rdy[s]) pushed[s] = pushed[s] + 1;
            if (!src_we[s] || src_rdy[s]) begin
                src_we[s] <= pushed[s] < quota[s] && ($urandom(seed) % 3 == 0);
                src_wd[s] <= (s << 13) | (pushed[s] & 13'h1FFF);
            end
        end
    end

    // --- MCU side: check blocks ----------------------------------------------------------
    integer got [0:3];
    integer seqn [0:3];
    integer nblk = 0;
    task automatic check_block;
        integer k, st, len;
        reg [15:0] w;
        begin
            mcu.read_block(528);
            if (mcu.rbuf[0] !== 8'hA5) begin
                $display("BLOCK: bad sync %02x", mcu.rbuf[0]); errors = errors + 1;
            end else begin
                st  = mcu.rbuf[1];
                len = {mcu.rbuf[3], mcu.rbuf[2]};
                if (mcu.rbuf[4] !== seqn[st][7:0] || mcu.rbuf[5] !== 8'h5A ||
                    {mcu.rbuf[7], mcu.rbuf[6]} !== 16'h1234 || {mcu.rbuf[15], mcu.rbuf[14]} !== 16'h5678) begin
                    $display("BLOCK %0d: bad header seq %0d (want %0d) flags %02x", nblk,
                             mcu.rbuf[4], seqn[st] & 255, mcu.rbuf[5]);
                    errors = errors + 1;
                end
                seqn[st] = seqn[st] + 1;
                if (len == 0 || len > 512 || len % 2) begin
                    $display("BLOCK: bad length %0d", len); errors = errors + 1;
                end
                for (k = 0; k < len / 2; k = k + 1) begin
                    w = {mcu.rbuf[17 + 2 * k], mcu.rbuf[16 + 2 * k]};
                    if (w !== ((st << 13) | (got[st] & 13'h1FFF))) begin
                        if (errors < 10) $display("BLOCK stream %0d word %0d: got %04x want %04x",
                                                  st, got[st], w, (st << 13) | (got[st] & 13'h1FFF));
                        errors = errors + 1;
                    end
                    got[st] = got[st] + 1;
                end
                nblk = nblk + 1;
            end
        end
    endtask

    // --- Scenario ----------------------------------------------------------------------
    reg [31:0] v, r;
    integer n, k, a, t0;
    initial begin
        for (s = 0; s < 4; s = s + 1) begin got[s] = 0; seqn[s] = 0; end
        repeat (10) @(posedge sclk);
        rst = 1'b0;
        #1000;

        // 0. First contact: READ_ID_SDR at 25 and 10 MHz, without DTR or delay block
        mcu.read_id_sdr(40.0, r);
        if (r !== 32'h4843_5241 || mcu.sdr_err) begin
            $display("SDR ID at 25 MHz: %08x, %0d unstable nibbles", r, mcu.sdr_err); errors = errors + 1;
        end
        mcu.read_id_sdr(100.0, r);
        if (r !== 32'h4843_5241 || mcu.sdr_err) begin
            $display("SDR ID at 10 MHz: %08x, %0d unstable nibbles", r, mcu.sdr_err); errors = errors + 1;
        end
        $display("SDR ID: %08x at 25 and 10 MHz, errors %0d", r, errors);

        // 1. Registers
        mcu.read_reg(8'hFF, r);
        if (r !== 32'h41524348) begin $display("ID: %08x", r); errors = errors + 1; end
        for (k = 0; k < 200; k = k + 1) begin
            a = $urandom(seed) % 16;
            v = $urandom(seed);
            mcu.write_reg(a, v);
            mcu.read_reg(a, r);
            if (r !== v) begin
                if (errors < 10) $display("REG %0d: wrote %08x read %08x", a, v, r);
                errors = errors + 1;
            end
        end
        $display("registers: 200 write/read pairs, errors %0d", errors);

        // 2. Downlink stream
        for (k = 0; k < 20; k = k + 1) begin
            n = 1 + $urandom(seed) % 700;
            for (a = 0; a < n; a = a + 1) begin
                mcu.wbuf[a] = $urandom(seed);
                dexp[dn_sent + a] = mcu.wbuf[a];
            end
            dn_sent = dn_sent + n;
            mcu.write_stream(0, n);
            #(1000 + n * 120);      // the reader drains ~3/8 byte per cycle
        end
        #20000;
        if (dn_got != dn_sent) begin
            $display("DOWN: sent %0d got %0d", dn_sent, dn_got); errors = errors + 1;
        end
        $display("downlink: %0d bytes in 20 transactions, errors %0d", dn_sent, errors);

        // 3. No block ready: zeros
        mcu.read_block(16);
        if (mcu.rbuf[0] !== 8'h00) begin $display("empty read: %02x", mcu.rbuf[0]); errors = errors + 1; end

        // 4. Uplink: random traffic on all streams, blocks read on IRQ
        quota[0] = 3000; quota[1] = 20000; quota[2] = 5000; quota[3] = 200;
        t0 = $time;
        while ((got[0] < 3000 || got[1] < 20000 || got[2] < 5000 || got[3] < 200)
               && $time - t0 < 5000000) begin
            if (irq) check_block;
            else #200;
        end
        $display("uplink: %0d blocks, words %0d %0d %0d %0d, errors %0d", nblk,
                 got[0], got[1], got[2], got[3], errors);
        if (got[0] != 3000 || got[1] != 20000 || got[2] != 5000 || got[3] != 200) errors = errors + 1;

        // 5. Flush: 3 words on stream 0, timeout set long, flush gives them at once
        timeout_us = 16'hFFFF;
        quota[0] = 3003;
        #2000;
        if (irq) begin $display("flush: block before the flush"); errors = errors + 1; end
        @(posedge sclk) flush[0] <= 1'b1;
        @(posedge sclk) flush[0] <= 1'b0;
        #1000;
        if (!irq) begin $display("flush: no block"); errors = errors + 1; end
        else check_block;
        if (got[0] != 3003) begin $display("flush: got %0d", got[0]); errors = errors + 1; end

        $display("tb_link T=%0.1f: %0d errors", T, errors);
        if (errors) $display("FAIL"); else $display("PASS");
        $finish;
    end
endmodule
