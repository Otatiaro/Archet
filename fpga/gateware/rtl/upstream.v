// Uplink to the FMC (protocol: docs/protocol.md, "FMC link"): the blocks of the uplink
// former (uplink.v, block_buf) are read in turn, compressed or not, cut into segments and
// written into a ring in block RAM, which the MCU reads through the FMC.
//
// Chunks: the blocks are grouped into chunks of at most 16 KB, each compressed on its own
// (lzss_enc.v, heatshrink format, its dictionary restarted at each chunk), or passed raw
// when compression is off (sampled at the start of each chunk). A chunk ends before it
// would exceed 16 KB, or when no block comes for IDLE cycles after the last one (so that
// a slow stream is not held back), and its data is then flushed.
//
// Ring (2^RAW half-words): a sequence of segments, each a header half-word then its data,
// low byte first:
//   header [15] raw (not compressed), [14] last segment of its chunk, [10:0] data bytes
//   (at most SEG bytes; an odd count is padded to a half-word)
// A segment is published (WR_PTR moves past it) once complete; it closes when it holds
// SEG bytes, or at the end of its chunk. The MCU reads from RD_PTR to WR_PTR, then
// writes RD_PTR; IRQ is high while the ring holds a published segment.
//
// Clocks: uclk (the compressor), sclk (block_buf write side, its Gray counts), fclk
// (FMC). WR_PTR and RD_PTR cross by snapshots (they move by more than one at a time).
module upstream #(
    parameter RAW = 13,                     // ring: 2^RAW half-words
    parameter SEG = 1024,                   // segment data, bytes
    parameter CHUNK = 16384,                // chunk input, bytes
    parameter IDLE = 1375                   // uclk cycles without a block before a chunk ends
) (
    input  wire         uclk,
    input  wire         rst,                // uclk domain
    input  wire         compress,           // configuration, quasi-static
    // block buffers (uplink.v): read port on uclk
    output reg  [10:0]  bb_raddr = 0,
    input  wire [7:0]   bb_rdata,
    input  wire [1:0]   blk_wgray,          // sclk domain
    output reg  [1:0]   blk_rgray = 2'b00,  // to the sclk domain (synchronise there)
    // ring read side (FMC clock)
    input  wire         fclk,
    input  wire [RAW-1:0] ring_ra,
    output reg  [15:0]  ring_rd = 0,
    output wire [RAW:0] wr_ptr_f,
    input  wire [RAW:0] rd_ptr_f,
    // status (uclk)
    output wire         irq,
    output reg  [31:0]  bytes_in = 0,       // block bytes read (statistics)
    output reg  [31:0]  bytes_out = 0       // ring data bytes written
);
    // =====================================================================================
    // Block reader: bytes of the blocks, in order, then the end of the chunk
    // =====================================================================================
    wire [1:0] wgray;
    sync2 #(2) s_wg (.clk(uclk), .d(blk_wgray), .q(wgray));
    wire       avail = wgray != blk_rgray;
    wire [1:0] rbin = {blk_rgray[1], blk_rgray[1] ^ blk_rgray[0]};
    wire [1:0] rbin_n = rbin + 1'b1;

    localparam R_IDLE = 2'd0, R_READ = 2'd1, R_WAIT = 2'd2, R_END = 2'd3;
    reg  [1:0]  rs = R_IDLE;
    reg  [9:0]  ra = 0;                     // byte within the block
    reg  [9:0]  rlen = 10'd16;              // bytes of the block (header + payload)
    reg  [7:0]  plen_lo = 0;
    reg  [15:0] ccount = 0;                 // bytes of the chunk so far
    reg  [10:0] idle = 0;
    reg         cmode = 1'b1;               // compression of the current chunk
    reg         copen = 1'b0;               // a chunk has started
    // byte FIFO (2 entries) towards the compressor or the raw path
    reg  [8:0]  bq0 = 0, bq1 = 0;           // {end, byte}
    reg  [1:0]  bqn = 0;
    reg         rv = 1'b0;                  // a read issued last cycle
    reg         rv_end = 1'b0;              // the end item issued last cycle
    wire        b_valid = bqn != 0;
    wire        b_ready;
    wire        b_take = b_valid && b_ready;
    // room for what is in flight
    wire        b_room = bqn + rv + rv_end - b_take < 2'd2;
    reg         issue, issue_end;
    always @* begin
        issue = 1'b0; issue_end = 1'b0;
        if (b_room) begin
            if (rs == R_READ) issue = 1'b1;
            if (rs == R_END) issue_end = 1'b1;
        end
    end
    always @(posedge uclk) begin
        rv <= issue;
        rv_end <= issue_end;
        case (rs)
        R_IDLE: if (avail) begin
                    // a chunk ends before it would exceed CHUNK bytes
                    if (copen && ccount > CHUNK - 528) rs <= R_END;
                    else begin
                        rs <= R_READ; ra <= 0; rlen <= 10'd16; bb_raddr <= {rbin[0], 10'd0};
                        if (!copen) begin copen <= 1'b1; cmode <= compress; ccount <= 0; end
                    end
                end else if (copen) begin
                    if (idle == IDLE) rs <= R_END; else idle <= idle + 1'b1;
                end
        R_READ: if (issue) begin
                    ra <= ra + 1'b1;
                    bb_raddr <= {rbin[0], ra + 1'b1};
                    ccount <= ccount + 1'b1;
                    if (ra + 1'b1 == rlen) begin
                        rs <= R_WAIT;
                    end
                end
        R_WAIT: if (!rv) begin               // the last byte is out: release the block
                    blk_rgray <= rbin_n ^ (rbin_n >> 1);
                    rs <= R_IDLE; idle <= 0;
                end
        R_END:  if (issue_end) begin rs <= R_IDLE; copen <= 1'b0; idle <= 0; end
        endcase
        // block length from its header, as its bytes come out (a byte is out the cycle
        // after its read, ra already past it): bytes 2 and 3 = payload bytes
        if (rv && ra == 10'd3) plen_lo <= bb_rdata;
        if (rv && ra == 10'd4) rlen <= {bb_rdata[1:0], plen_lo} + 10'd16;
        if (rv) bytes_in <= bytes_in + 1'b1;
        if (rst) begin rs <= R_IDLE; copen <= 1'b0; idle <= 0; end
    end
    // the byte FIFO: a read gives its byte on the next cycle
    wire       b_push = rv || rv_end;
    wire [8:0] b_in = rv_end ? 9'h100 : {1'b0, bb_rdata};
    always @(posedge uclk) begin
        case ({b_push, b_take})
        2'b10: begin if (bqn == 0) bq0 <= b_in; else bq1 <= b_in; bqn <= bqn + 1'b1; end
        2'b01: begin bq0 <= bq1; bqn <= bqn - 1'b1; end
        2'b11: begin if (bqn == 2'd1) bq0 <= b_in; else begin bq0 <= bq1; bq1 <= b_in; end end
        default: ;
        endcase
        if (rst) bqn <= 0;
    end

    // =====================================================================================
    // Compressor or raw path: 16-bit words, nb bytes, last word of the chunk
    // =====================================================================================
    wire        c_valid, c_last, c_ready;
    wire [15:0] c_data;
    wire [1:0]  c_nb;
    wire        e_ready;
    lzss_enc enc (.clk(uclk), .rst(rst), .i_valid(b_valid && cmode), .i_end(bq0[8]),
        .i_data(bq0[7:0]), .i_ready(e_ready), .o_valid(c_valid), .o_data(c_data), .o_nb(c_nb),
        .o_last(c_last), .o_ready(c_ready));
    // raw: pairs of bytes (blocks have an even length)
    reg         r_half = 1'b0;
    reg  [7:0]  r_lo = 0;
    wire        r_valid = !cmode && b_valid && (bq0[8] || r_half);
    wire        r_ready;
    assign b_ready = cmode ? e_ready : (!(bq0[8] || r_half) || r_ready);
    always @(posedge uclk) begin
        if (!cmode && b_take) begin
            if (bq0[8]) r_half <= 1'b0;
            else begin r_half <= ~r_half; r_lo <= bq0[7:0]; end
        end
        if (rst) r_half <= 1'b0;
    end
    wire        w_valid = cmode ? c_valid : r_valid;
    wire [15:0] w_data  = cmode ? c_data : {bq0[7:0], r_lo};
    wire [1:0]  w_nb    = cmode ? c_nb : (bq0[8] ? 2'd0 : 2'd2);
    wire        w_last  = cmode ? c_last : bq0[8];
    wire        w_ready;
    assign c_ready = w_ready;
    assign r_ready = w_ready;

    // =====================================================================================
    // Segments into the ring
    // =====================================================================================
    (* no_rw_check *) reg [15:0] ring [0:(1 << RAW) - 1];
    reg  [RAW:0] wp = 0;                    // next half-word to write
    reg  [RAW:0] hp = 0;                    // header of the open segment
    reg  [RAW:0] pub = 0;                   // published: the MCU may read up to here
    reg          sopen = 1'b0;
    reg  [10:0]  slen = 0;
    reg          sraw = 1'b0;
    reg          hdr_w = 1'b0;              // header to write this cycle (closing)
    reg  [15:0]  hdr_d = 0;
    wire [RAW:0] rdp;                       // MCU read pointer, uclk
    wire [RAW:0] used = wp - rdp;
    // a data word may need a header slot before it: two free half-words
    wire         space = used <= (1 << RAW) - 3;
    assign w_ready = !hdr_w && space;
    wire         w_take = w_valid && w_ready;
    wire [10:0]  slen_n = slen + w_nb;
    wire         close = w_take && (w_last || slen_n >= SEG - 1);
    reg          we;
    reg  [RAW-1:0] wa;
    reg  [15:0]  wd;
    always @* begin
        we = 1'b0; wa = wp[RAW-1:0] + (sopen ? 1'b0 : 1'b1); wd = w_data;
        if (hdr_w) begin we = 1'b1; wa = hp[RAW-1:0]; wd = hdr_d; end
        else if (w_take && w_nb != 0) we = 1'b1;
    end
    always @(posedge uclk) begin
        if (we) ring[wa] <= wd;
        hdr_w <= 1'b0;
        if (hdr_w) pub <= wp;
        if (w_take) begin
            if (!sopen) begin                // reserve the header
                hp <= wp;
                sraw <= !cmode;
            end
            wp <= wp + (sopen ? 1'b0 : 1'b1) + (w_nb != 0);
            sopen <= !close;
            slen  <= close ? 11'd0 : slen_n;
            if (close) begin
                hdr_w <= 1'b1;
                hdr_d <= {sopen ? sraw : !cmode, w_last, 3'd0, slen_n};
            end
            bytes_out <= bytes_out + w_nb;
        end
        if (rst) begin
            sopen <= 1'b0; slen <= 0; hdr_w <= 1'b0;
            wp <= rdp; pub <= rdp;
        end
    end
    assign irq = pub != rdp;

    // read side
    always @(posedge fclk) ring_rd <= ring[ring_ra];

    // pointers across: published pointer to the FMC clock, read pointer back
    snapshot #(RAW + 1) s_wp (.sclk(uclk), .d(pub), .dclk(fclk), .q(wr_ptr_f));
    snapshot #(RAW + 1) s_rp (.sclk(fclk), .d(rd_ptr_f), .dclk(uclk), .q(rdp));
endmodule
