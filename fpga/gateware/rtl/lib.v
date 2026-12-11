// Small building blocks shared by the Archet gateware: synchronisers, Gray code,
// asynchronous FIFO (EBR), synchronous FIFO (EBR).
//
// No reset on the clock-domain-crossing pointers: the iCE40 registers start at zero
// after configuration, and the QSPI clock only runs during transactions. Flushing is
// done from the read side (the read pointer jumps to the write pointer).

module sync2 #(parameter W = 1) (
    input  wire         clk,
    input  wire [W-1:0] d,
    output wire [W-1:0] q
);
    (* ASYNC_REG = "TRUE" *) reg [W-1:0] s1 = 0, s2 = 0;
    always @(posedge clk) begin
        s1 <= d;
        s2 <= s1;
    end
    assign q = s2;
endmodule

// Multi-bit value carried to another clock domain by snapshots: the source copies
// `d` into a holding register on request, the destination takes it after the
// acknowledge, then asks again (one update every few cycles of the slower clock).
module snapshot #(parameter W = 8) (
    input  wire         sclk,
    input  wire [W-1:0] d,
    input  wire         dclk,
    output reg  [W-1:0] q = 0
);
    reg  [W-1:0] hold = 0;
    reg          req = 1'b0, ack = 1'b0;
    wire         req_s, ack_d;
    sync2 #(1) s_req (.clk(sclk), .d(req), .q(req_s));
    sync2 #(1) s_ack (.clk(dclk), .d(ack), .q(ack_d));
    always @(posedge sclk) if (req_s != ack) begin hold <= d; ack <= req_s; end
    always @(posedge dclk) if (ack_d == req) begin q <= hold; req <= ~req; end
endmodule

// Pulse carried to another clock domain by a toggle (pulses must be a few cycles of
// the slower clock apart).
module pulse_cdc (
    input  wire sclk,
    input  wire p,
    input  wire dclk,
    output wire q
);
    reg t = 1'b0, tq = 1'b0;
    wire ts;
    always @(posedge sclk) if (p) t <= ~t;
    sync2 #(1) s_t (.clk(dclk), .d(t), .q(ts));
    always @(posedge dclk) tq <= ts;
    assign q = ts ^ tq;
endmodule

// Binary to Gray and back (combinational).
module bin2gray #(parameter W = 4) (input wire [W-1:0] b, output wire [W-1:0] g);
    assign g = b ^ (b >> 1);
endmodule

module gray2bin #(parameter W = 4) (input wire [W-1:0] g, output reg [W-1:0] b);
    integer i;
    always @* begin
        b[W-1] = g[W-1];
        for (i = W - 2; i >= 0; i = i - 1) b[i] = b[i+1] ^ g[i];
    end
endmodule

// Asynchronous FIFO, 2^AW entries of DW bits, inferred in EBR.
// Write side: no flow control beyond `wfull` (writes while full are dropped and
// counted in `wovf`, sticky until the read side flushes).
// Read side: `re` pops the head; `rd` is valid on the next cycle. `rlevel` is the
// number of entries, registered (one cycle late, conservative for a reader).
// `rfree` is the free space seen from the read side (conservative for a writer that
// learns it through the read side, as the MCU does through the block headers).
// `wafull`: fewer than AF free entries, seen from the write side (AF = 0: not built).
module afifo #(parameter DW = 8, parameter AW = 9, parameter COUNTS = 1, parameter AF = 0) (
    input  wire          wclk,
    input  wire          we,
    input  wire [DW-1:0] wd,
    output wire          wfull,
    output reg           wafull = 1'b0,
    output reg           wovf = 1'b0,
    input  wire          rclk,
    input  wire          re,
    output reg  [DW-1:0] rd,
    output wire          rempty,
    output reg  [AW:0]   rlevel = 0,
    output reg  [AW:0]   rfree = 0,
    input  wire          rflush
);
    reg [DW-1:0] mem [0:(1<<AW)-1];

    reg  [AW:0] rbin = 0, rgray = 0;

    // Write domain
    reg  [AW:0] wbin = 0, wgray = 0;
    wire [AW:0] rgray_w;
    reg         flush_ack_w = 1'b0;
    wire [AW:0] wbin_n = wbin + 1'b1;
    sync2 #(AW + 1) s_rg (.clk(wclk), .d(rgray), .q(rgray_w));
    assign wfull = (wgray == {~rgray_w[AW:AW-1], rgray_w[AW-2:0]});
    generate if (AF > 0) begin : g_af
        // two stages (Gray to binary, then the comparison): the margin AF covers them
        wire [AW:0] rbin_w;
        reg  [AW:0] rbin_wq = 0;
        gray2bin #(AW + 1) g2b_w (.g(rgray_w), .b(rbin_w));
        always @(posedge wclk) rbin_wq <= rbin_w;
        wire [AW:0] wused = wbin - rbin_wq;
        always @(posedge wclk) wafull <= wused > (1 << AW) - AF;
    end endgenerate
    wire flush_w;
    always @(posedge wclk) begin
        if (we && !wfull) begin
            mem[wbin[AW-1:0]] <= wd;
            wbin  <= wbin_n;
            wgray <= wbin_n ^ (wbin_n >> 1);
        end
        if (we && wfull) wovf <= 1'b1;
        else if (flush_w) wovf <= 1'b0;
    end

    // Read domain
    wire [AW:0] wgray_r, wbin_r;
    sync2 #(AW + 1) s_wg (.clk(rclk), .d(wgray), .q(wgray_r));
    gray2bin #(AW + 1) g2b (.g(wgray_r), .b(wbin_r));
    reg  [AW:0] wbin_rq = 0;
    assign rempty = (rgray == wgray_r);
    wire [AW:0] rbin_n = rbin + 1'b1;
    // Flush request toggled towards the write domain (clears its overflow flag).
    reg flush_tog = 1'b0;
    wire flush_w_t;
    sync2 #(1) s_ft (.clk(wclk), .d(flush_tog), .q(flush_w_t));
    reg  flush_w_q = 1'b0;
    always @(posedge wclk) flush_w_q <= flush_w_t;
    assign flush_w = flush_w_t ^ flush_w_q;
    always @(posedge rclk) begin
        wbin_rq <= wbin_r;
        if (COUNTS) begin
            rlevel <= wbin_rq - rbin;
            rfree  <= (1 << AW) - (wbin_rq - rbin);
        end
        if (re && !rempty) begin
            rd    <= mem[rbin[AW-1:0]];
        end
        if (rflush) begin
            rbin  <= wbin_r;
            rgray <= wgray_r;
            flush_tog <= ~flush_tog;
        end else if (re && !rempty) begin
            rbin  <= rbin_n;
            rgray <= rbin_n ^ (rbin_n >> 1);
        end
    end
endmodule

// Bytes out of a FIFO of half-words (FMC downlink): entries {single, data}, low byte
// first, `single` for one byte (the low one). The byte side behaves as the read side of
// afifo: `re` pops, `rd` is valid on the next cycle and holds until the next pop.
module w2b (
    input  wire        clk,
    input  wire        flush,
    output wire        w_re,
    input  wire        w_empty,
    input  wire [16:0] w_rd,
    input  wire        re,
    output wire [7:0]  rd,
    output wire        empty
);
    reg  hv = 1'b0;                  // a half-word was read, its high byte not yet
    reg  show_w = 1'b0;              // rd shows the low byte of that half-word
    reg  [7:0] hb = 0;
    wire hp = hv && !w_rd[16];       // high byte pending (w_rd holds the half-word)
    assign empty = !hp && w_empty;
    assign w_re  = re && !hp && !w_empty;
    assign rd    = show_w ? w_rd[7:0] : hb;
    always @(posedge clk) begin
        if (re && hp) begin hb <= w_rd[15:8]; show_w <= 1'b0; hv <= 1'b0; end
        if (w_re) begin show_w <= 1'b1; hv <= 1'b1; end
        if (flush) begin hv <= 1'b0; show_w <= 1'b0; end
    end
endmodule

// Synchronous FIFO, 2^AW entries of DW bits, inferred in EBR. `re` pops, `rd` valid
// on the next cycle. Writes while full are dropped (`ovf` pulses).
module sfifo #(parameter DW = 16, parameter AW = 8) (
    input  wire          clk,
    input  wire          rst,
    input  wire          we,
    input  wire [DW-1:0] wd,
    output wire          full,
    output wire          ovf,
    input  wire          re,
    output reg  [DW-1:0] rd,
    output wire          empty,
    output reg  [AW:0]   level = 0
);
    reg [DW-1:0] mem [0:(1<<AW)-1];
    reg [AW:0] wp = 0, rp = 0;
    assign empty = (wp == rp);
    assign full  = (wp[AW-1:0] == rp[AW-1:0]) && (wp[AW] != rp[AW]);
    assign ovf   = we && full;
    wire do_w = we && !full;
    wire do_r = re && !empty;
    always @(posedge clk) begin
        if (do_w) mem[wp[AW-1:0]] <= wd;
        if (do_r) rd <= mem[rp[AW-1:0]];
        if (rst) begin
            wp <= 0; rp <= 0; level <= 0;
        end else begin
            if (do_w) wp <= wp + 1'b1;
            if (do_r) rp <= rp + 1'b1;
            level <= level + do_w - do_r;
        end
    end
endmodule
