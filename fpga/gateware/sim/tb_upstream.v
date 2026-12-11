// Test bench of the uplink to the FMC (upstream.v) with the block former (uplink.v) and
// the compressor: two streams fed with structured data (timestamped records, as the SWO
// and event streams), back to back then slowly; a reader in the FMC clock that plays the
// MCU (WR_PTR, ring words, RD_PTR) with random pauses, so that the ring fills up.
// The bench writes the block bytes taken by upstream (up_in.hex, 200 = end of a chunk) and
// the ring words read (up_ring.hex); run.py then checks them with lzss_model.py
// --check-ring: segments, chunk ends, every chunk decoded (independent heatshrink decoder)
// equal to its blocks. Here: the ring is never overrun, the stream FIFOs never lose data.
// +raw: compression off.
`timescale 1ns/1ps
module tb_upstream;
    integer errors = 0, seed = 5, i;
    reg [8*200-1:0] dir;

    reg sclk = 1'b0, uclk = 1'b0, fclk = 1'b0;
    always #20 sclk = ~sclk;                   // 25 MHz
    always #7.27 uclk = ~uclk;                 // 68.75 MHz
    always #7.5 fclk = ~fclk;                  // 66.7 MHz
    reg  rst = 1'b1, rst_u = 1'b1;
    reg  [5:0] us_cnt = 0;
    wire tick_us = us_cnt == 0;
    always @(posedge sclk) us_cnt <= us_cnt == 24 ? 0 : us_cnt + 1;

    // --- Sources: streams 1 and 2 ---------------------------------------------------------
    reg  [1:0]  src_we = 0;
    reg  [15:0] src_wd [0:1];
    wire [1:0]  src_rdy;
    wire [15:0] lv1, lv2, rd1, rd2, fr1, fr2;
    wire [3:0]  pop, rvalid;
    spram_fifo #(.NB(1), .BW(12)) f1 (.clk(sclk), .rst(rst), .we(src_we[0]), .wslot_we(1'b0),
        .wslot(2'd0), .wd(src_wd[0]), .wready(src_rdy[0]), .wreserve(1'b0), .wcommit(src_we[0]),
        .wfree(fr1), .pop(pop[1]), .rvalid(rvalid[1]), .rd(rd1), .level(lv1));
    spram_fifo #(.NB(1), .BW(12)) f2 (.clk(sclk), .rst(rst), .we(src_we[1]), .wslot_we(1'b0),
        .wslot(2'd0), .wd(src_wd[1]), .wready(src_rdy[1]), .wreserve(1'b0), .wcommit(src_we[1]),
        .wfree(fr2), .pop(pop[2]), .rvalid(rvalid[2]), .rd(rd2), .level(lv2));
    assign rvalid[0] = 1'b0;
    assign rvalid[3] = 1'b0;
    wire [9:0]  bb_waddr;
    wire [15:0] bb_wd;
    wire        bb_we, irq_s;
    wire [1:0]  blk_wgray, blk_rgray_u, blk_rgray_s;
    uplink #(.NS(4)) up (.clk(sclk), .rst(rst), .tick_us(tick_us), .timeout_us(16'd20),
        .level({16'd0, lv2, lv1, 16'd0}), .pop(pop), .rvalid(rvalid),
        .rdata({16'd0, rd2, rd1, 16'd0}), .flush(4'd0), .flags(8'h00), .info_a(16'd0),
        .info_b(16'd0), .bb_we(bb_we), .bb_waddr(bb_waddr), .bb_wd(bb_wd), .blk_wgray(blk_wgray),
        .blk_rgray_s(blk_rgray_s), .irq(irq_s));
    wire [10:0] bb_raddr;
    wire [7:0]  bb_rdata;
    block_buf bb (.wclk(sclk), .we(bb_we), .waddr(bb_waddr), .wd(bb_wd), .rclk(uclk),
        .raddr(bb_raddr), .rd(bb_rdata));
    sync2 #(2) s_brg (.clk(sclk), .d(blk_rgray_u), .q(blk_rgray_s));

    localparam RAW = 13;
    reg  [RAW-1:0] ring_ra = 0;
    wire [15:0]    ring_rd;
    wire [RAW:0]   wr_ptr;
    reg  [RAW:0]   rd_ptr = 0;
    wire           irq;
    wire [31:0]    n_in, n_out;
    upstream #(.RAW(RAW)) dut (.uclk(uclk), .rst(rst_u), .compress(!$test$plusargs("raw")),
        .bb_raddr(bb_raddr), .bb_rdata(bb_rdata), .blk_wgray(blk_wgray), .blk_rgray(blk_rgray_u),
        .fclk(fclk), .ring_ra(ring_ra), .ring_rd(ring_rd), .wr_ptr_f(wr_ptr), .rd_ptr_f(rd_ptr),
        .irq(irq), .bytes_in(n_in), .bytes_out(n_out));

    // --- Data: two kinds of records -------------------------------------------------------
    integer t1 = 0, t2 = 0, phase = 0, n_words = 0;
    reg [15:0] lvl = 0;
    reg [7:0]  ca, cb;
    reg [12:0] dt;
    always @(posedge sclk) begin
        src_we <= 0;
        if (!rst && phase != 0 && (phase == 1 || $urandom(seed) % 40 == 0)) begin
            // stream 1: SWO-like records {time, count/type} + bytes of a slowly varying text
            if (fr1 > 16 && src_rdy[0] && $urandom(seed) % 2) begin
                t1 = t1 + 1;
                ca = 8'h61 + t1 % 7; cb = 8'h30 + t1 % 3;
                src_we[0] <= 1'b1;
                src_wd[0] <= (t1 % 9 == 0) ? t1[15:0] : {ca, cb};
                n_words = n_words + 1;
            end
            // stream 2: event records {levels, type/dt}
            if (fr2 > 16 && src_rdy[1]) begin
                t2 = t2 + 1;
                dt = 13'd25 + $urandom(seed) % 4;
                if (t2 % 2) begin lvl = lvl ^ (16'h1 << ($urandom(seed) % 3)); src_wd[1] <= lvl; end
                else src_wd[1] <= {3'b000, dt};
                src_we[1] <= 1'b1;
                n_words = n_words + 1;
            end
        end
    end

    // --- Reader (the MCU): WR_PTR, words, RD_PTR, with pauses ------------------------------
    integer fr, fi, n_ring = 0, pause = 0, max_used = 0;
    reg [RAW:0] rd_n;
    reg drain = 1'b0;                           // end: no more pauses
    wire [RAW:0] used = wr_ptr - rd_ptr;
    always @(posedge fclk) begin
        if (used > max_used) max_used = used;
        if (drain && pause > 2) pause = 2;
        if (pause) pause = pause - 1;
        else if (wr_ptr != rd_ptr) begin
            // a lot as the firmware would read: up to 64 words, then RD_PTR
            rd_n = rd_ptr;
            while (rd_n != wr_ptr && rd_n - rd_ptr < 64) begin
                ring_ra <= rd_n[RAW-1:0];
                @(posedge fclk); @(negedge fclk);
                $fwrite(fr, "%04x\n", ring_rd);
                n_ring = n_ring + 1;
                rd_n = rd_n + 1;
            end
            rd_ptr <= rd_n;
            // now and then a long pause (up to 1.5 ms): the ring fills up
            pause = $urandom(seed) % 50 == 0 ? $urandom(seed) % 100000 :
                    $urandom(seed) % 3 == 0 ? $urandom(seed) % 2000 : 2;
        end
    end
    // block bytes taken by upstream, chunk ends
    always @(posedge uclk) if (dut.b_take) begin
        if (dut.bq0[8]) $fwrite(fi, "200\n"); else $fwrite(fi, "1%02x\n", dut.bq0[7:0]);
    end

    initial begin
        if (!$value$plusargs("vec=%s", dir)) dir = "build/vectors";
        fr = $fopen($sformatf("%0s/up_ring.hex", dir), "w");
        fi = $fopen($sformatf("%0s/up_in.hex", dir), "w");
        #200 rst = 1'b0;
        #100 rst_u = 1'b0;
        phase = 1;                              // back to back
        #1500000;
        phase = 2;                              // slowly: chunks end on idle
        #600000;
        phase = 0;
        #400000;
        drain = 1'b1;
        // until the sources, the block buffers and the ring are empty for 100 us (5 ms at most)
        i = 0;
        while (i < 100 && $time < 7600000) begin
            #1000;
            if (lv1 == 0 && lv2 == 0 && blk_wgray == blk_rgray_u && wr_ptr == rd_ptr) i = i + 1;
            else i = 0;
        end
        if (wr_ptr != rd_ptr || lv1 || lv2) begin $display("not drained"); errors = errors + 1; end
        $fclose(fr); $fclose(fi);
        if (max_used > (1 << RAW)) begin $display("ring overrun: %0d words", max_used); errors = errors + 1; end
        $display("tb_upstream%0s: %0d words written, %0d block bytes in, %0d ring bytes out, %0d ring words read, ring use up to %0d",
                 $test$plusargs("raw") ? " +raw" : "", n_words, n_in, n_out, n_ring, max_used);
        $display("tb_upstream: %0d errors (the ring content is checked by lzss_model.py)", errors);
        if (errors) $display("FAIL"); else $display("PASS");
        $finish;
    end
endmodule
