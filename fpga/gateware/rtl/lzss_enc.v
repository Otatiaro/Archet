// LZSS compressor, heatshrink format (window 2^10, lookahead 2^5): each chunk decodes
// with the standard heatshrink decoder. One input byte per cycle, plus one bubble after
// each back-reference that a mismatch ends. Reference model, bit for bit:
// scripts/hwlz_model.py of the work repository (Encoder, N = 4, HB = 9).
//
// Search: a hash table of 2^HB buckets of 4 entries (block RAM, 108 bits), read and
// written once per position, every position inserted (most recent first). An entry holds
// the position modulo 2^11 and the first two bytes of its key; the third is implied by
// the bucket. A candidate has the same key and a distance 1 <= d <= min(1024, position
// in the chunk). The four candidates are then verified against the history from their
// first byte, one byte per cycle, each in its own copy of the window (block RAM, 2 KB:
// the bytes are written a few positions ahead of the comparisons); the longest wins, the
// first of the bucket on a tie; minimum 3, maximum 32 bytes. Below 3 bytes (an entry
// older than 2^11 positions names a wrong distance) the bytes passed become literals, so
// a stale entry costs ratio, never correctness. The table is not cleared between chunks:
// the distance bound keeps every reference inside its chunk.
//
// Pipeline, one position per stage, all stages advance together (`adv`):
//   front  bytes -> positions with their key (b, b+1, b+2); window write
//   S1     bucket address -> table read
//   S2     bucket (forwarded from the write of the previous position), candidates,
//          insertion written back
//   S3     candidates registered: the window reads of the next position are issued from
//          here, or from the match in progress
//   M      comparison with the window: start, extend, end of a match; tokens
// A mismatch ends a match on the byte M holds: M keeps it one more cycle (bubble) to
// issue its own window reads, then searches from it.
//
// Input: items, a byte or the end of a chunk (i_end). Output: 16-bit words of the
// heatshrink stream, first byte in [7:0]; o_nb bytes valid (2, or 0 to 2 on the last
// word of a chunk, o_last).
module lzss_enc #(
    parameter HB = 9
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        i_valid,
    input  wire        i_end,
    input  wire [7:0]  i_data,
    output wire        i_ready,
    output reg         o_valid = 1'b0,
    output reg  [15:0] o_data = 0,
    output reg  [1:0]  o_nb = 0,
    output reg         o_last = 1'b0,
    input  wire        o_ready
);
    localparam N = 4, EW = 27;                 // entry: position 11, b0 8, b1 8
    integer j;
    genvar g;

    wire adv;

    // ===================================================================================
    // Front: bytes to positions
    // ===================================================================================
    reg  [1:0]  pc = 0;                        // pending bytes (no key yet)
    reg  [7:0]  pb0 = 0, pb1 = 0;
    reg         flushing = 1'b0;
    reg  [10:0] pos = 0, rel = 0;              // absolute position mod 2^11, position in the chunk
    assign i_ready = adv && !flushing;
    wire        take = i_valid && i_ready;
    // item for S1
    reg         f_v, f_end, f_key;
    reg  [7:0]  f_b, f_k1, f_k2;
    always @* begin
        f_v = 1'b0; f_end = 1'b0; f_key = 1'b0; f_b = pb0; f_k1 = pb1; f_k2 = i_data;
        if (flushing) begin
            f_v = 1'b1;
            f_end = pc == 0;
        end else if (take && !i_end && pc == 2'd2) begin
            f_v = 1'b1;
            f_key = 1'b1;
        end
    end
    wire f_pos = f_v && !f_end;                // a position leaves the front

    // ===================================================================================
    // Pipeline registers
    // ===================================================================================
    reg         s1_v = 0, s1_end = 0, s1_key = 0;
    reg  [7:0]  s1_b = 0, s1_k1 = 0, s1_k2 = 0;
    reg  [10:0] s1_pos = 0, s1_rel = 0;
    reg         s2_v = 0, s2_end = 0, s2_key = 0;
    reg  [7:0]  s2_b = 0, s2_k1 = 0;
    reg  [10:0] s2_pos = 0, s2_rel = 0;
    reg  [HB-1:0] s1_h = 0, s2_h = 0;
    reg         s3_v = 0, s3_end = 0;
    reg  [7:0]  s3_b = 0;
    reg  [10:0] s3_pos = 0;
    reg  [N-1:0] s3_cv = 0;
    reg  [10:0] s3_cd [0:N-1];
    reg         m_v = 0, m_end = 0;
    reg  [7:0]  m_b = 0;
    reg  [10:0] m_pos = 0;
    reg  [N-1:0] m_cv = 0;
    reg  [10:0] m_cd [0:N-1];
    initial for (j = 0; j < N; j = j + 1) begin s3_cd[j] = 0; m_cd[j] = 0; end

    function [7:0] rotl8(input [7:0] x, input integer k);
        rotl8 = (x << k) | (x >> (8 - k));
    endfunction
    wire [7:0]    h8 = f_k2 ^ rotl8(f_k1, 3) ^ rotl8(f_b, 5);
    wire [7:0]    hx = (f_b >> 6) ^ f_k1;
    wire [HB-1:0] f_h;
    generate if (HB > 8) begin : g_hb
        assign f_h = {hx[HB-9:0], h8};         // as hash3 of the model
    end else begin : g_h8
        assign f_h = h8[HB-1:0];
    end endgenerate

    // ===================================================================================
    // Window: four copies, one per candidate
    // ===================================================================================
    reg  [10:0] wa [0:N-1];                    // read addresses (combinational, below)
    wire [7:0]  wq [0:N-1];
    generate for (g = 0; g < N; g = g + 1) begin : g_win
        reg [7:0] win [0:2047];
        reg [7:0] q = 0;
        integer z;
        initial for (z = 0; z < 2048; z = z + 1) win[z] = 0;
        always @(posedge clk) begin
            if (adv && f_pos) win[pos] <= f_b;
            q <= win[wa[g]];
        end
        assign wq[g] = q;
    end endgenerate

    // ===================================================================================
    // Hash table: bucket read for the item of S2 after the edge, written back on advance
    // ===================================================================================
    reg  [N*EW-1:0] tab [0:(1 << HB) - 1];
    reg  [N*EW-1:0] tq = 0;
    integer z;
    initial for (z = 0; z < (1 << HB); z = z + 1) tab[z] = 0;
    reg             lw_v = 1'b0;               // last edge wrote lw_d at lw_a
    reg  [HB-1:0]   lw_a = 0;
    reg  [N*EW-1:0] lw_d = 0;
    wire [N*EW-1:0] bkt = lw_v && lw_a == s2_h ? lw_d : tq;
    wire [N*EW-1:0] nbkt = {bkt[(N-1)*EW-1:0], s2_pos, s2_b, s2_k1};
    wire            tw = adv && s2_v && s2_key;
    always @(posedge clk) begin
        tq <= tab[adv ? s1_h : s2_h];
        if (tw) tab[s2_h] <= nbkt;
        lw_v <= tw;
        lw_a <= s2_h;
        lw_d <= nbkt;
    end
    // candidates of S2
    reg  [N-1:0] c_v;
    reg  [10:0]  c_d [0:N-1];
    always @* for (j = 0; j < N; j = j + 1) begin
        c_d[j] = s2_pos - bkt[j*EW+16 +: 11];
        c_v[j] = s2_v && s2_key && bkt[j*EW+8 +: 8] == s2_b && bkt[j*EW +: 8] == s2_k1 &&
                 c_d[j] != 0 && c_d[j] <= 11'd1024 && c_d[j] <= s2_rel;
    end

    // ===================================================================================
    // Matcher (stage M)
    // ===================================================================================
    reg         on = 1'b0;                     // match in progress
    reg  [N-1:0] alive = 0;
    reg  [10:0] md [0:N-1];
    reg  [5:0]  mlen = 0;
    reg  [7:0]  mb0 = 0, mb1 = 0;              // first bytes of the match (stale entry)
    reg         pend = 1'b0;                   // second literal of a failed start
    reg  [7:0]  pend_b = 0;
    initial for (j = 0; j < N; j = j + 1) md[j] = 0;

    // token FIFO: 0 literal, 1 back-reference, 2 end of chunk
    reg  [1:0]  tf_t [0:3];
    reg  [15:0] tf_d [0:3];
    reg  [2:0]  tf_n = 0;
    reg  [1:0]  tf_w = 0, tf_r = 0;
    wire        room = tf_n < 3'd4;
    wire        tf_pop;

    // first index set in a mask (the first of the bucket)
    function [1:0] first(input [N-1:0] m);
        first = m[0] ? 2'd0 : m[1] ? 2'd1 : m[2] ? 2'd2 : 2'd3;
    endfunction

    reg  [N-1:0] eq;
    always @* for (j = 0; j < N; j = j + 1) eq[j] = wq[j] == m_b;

    // decision
    reg         n_adv, n_on, n_tok, n_pend, n_start, n_cont;
    reg  [1:0]  n_tt;
    reg  [15:0] n_td;
    reg  [N-1:0] n_alive;
    reg  [10:0] dsel;
    always @* begin
        n_adv = 1'b1; n_on = on; n_tok = 1'b0; n_tt = 2'd0; n_td = 16'd0; n_pend = pend;
        n_start = 1'b0; n_cont = 1'b0; n_alive = alive; dsel = 11'd0;
        if (pend) begin
            n_adv = 1'b0; n_tok = 1'b1; n_tt = 2'd0; n_td = {8'd0, pend_b}; n_pend = 1'b0;
        end else if (!m_v) begin
            n_adv = 1'b1;
        end else if (m_end) begin
            n_tok = 1'b1;
            if (on) begin                           // the chunk ends the match
                n_adv = 1'b0; n_on = 1'b0;
                if (mlen >= 3) begin
                    dsel = md[first(alive)];
                    n_tt = 2'd1; n_td = {dsel[9:0] - 1'b1, mlen[4:0] - 1'b1};
                end else begin
                    n_td = {8'd0, mb0}; n_pend = mlen == 6'd2;
                end
            end else
                n_tt = 2'd2;
        end else if (on) begin
            if (|(alive & eq)) begin
                n_alive = alive & eq;
                if (mlen == 6'd31) begin            // 32 bytes: end of the match
                    n_on = 1'b0; n_tok = 1'b1; n_tt = 2'd1;
                    dsel = md[first(alive & eq)];
                    n_td = {dsel[9:0] - 1'b1, 5'd31};
                end else
                    n_cont = 1'b1;
            end else begin                          // mismatch: M searches from its byte next
                n_adv = 1'b0; n_on = 1'b0; n_tok = 1'b1;
                if (mlen >= 3) begin
                    dsel = md[first(alive)];
                    n_tt = 2'd1; n_td = {dsel[9:0] - 1'b1, mlen[4:0] - 1'b1};
                end else begin
                    n_td = {8'd0, mb0}; n_pend = mlen == 6'd2;
                end
            end
        end else begin
            if (|(m_cv & eq)) begin
                n_on = 1'b1; n_start = 1'b1; n_alive = m_cv & eq;
            end else begin
                n_tok = 1'b1; n_td = {8'd0, m_b};
            end
        end
        // a token needs room in the FIFO, otherwise everything holds
        if (n_tok && !room) begin
            n_adv = 1'b0; n_on = on; n_tok = 1'b0; n_pend = pend; n_start = 1'b0; n_cont = 1'b0;
            n_alive = alive;
        end
    end
    assign adv = n_adv;

    // window read addresses for the item M holds after the edge
    always @* for (j = 0; j < N; j = j + 1) begin
        if (!n_adv)
            wa[j] = m_pos - (n_on ? md[j] : m_cd[j]);
        else if (n_start)
            wa[j] = s3_pos - m_cd[j];
        else if (n_on)
            wa[j] = s3_pos - md[j];
        else
            wa[j] = s3_pos - s3_cd[j];
    end

    always @(posedge clk) begin
        // front
        if (adv) begin
            if (flushing) begin
                if (pc != 0) begin pb0 <= pb1; pc <= pc - 1'b1; end
                else flushing <= 1'b0;
            end else if (take) begin
                if (i_end) flushing <= 1'b1;
                else if (pc == 2'd2) begin pb0 <= pb1; pb1 <= i_data; end
                else begin
                    if (pc == 0) pb0 <= i_data; else pb1 <= i_data;
                    pc <= pc + 1'b1;
                end
            end
            if (f_pos) begin pos <= pos + 1'b1; rel <= rel == 11'h7FF ? rel : rel + 1'b1; end
            if (f_v && f_end) rel <= 0;
        end
        // stages
        if (adv) begin
            s1_v <= f_v; s1_end <= f_end; s1_key <= f_key; s1_b <= f_b; s1_k1 <= f_k1;
            s1_k2 <= f_k2; s1_pos <= pos; s1_rel <= rel; s1_h <= f_h;
            s2_v <= s1_v; s2_end <= s1_end; s2_key <= s1_key; s2_b <= s1_b; s2_k1 <= s1_k1;
            s2_pos <= s1_pos; s2_rel <= s1_rel; s2_h <= s1_h;
            s3_v <= s2_v; s3_end <= s2_end; s3_b <= s2_b; s3_pos <= s2_pos; s3_cv <= c_v;
            for (j = 0; j < N; j = j + 1) s3_cd[j] <= c_d[j];
            m_v <= s3_v; m_end <= s3_end; m_b <= s3_b; m_pos <= s3_pos; m_cv <= s3_cv;
            for (j = 0; j < N; j = j + 1) m_cd[j] <= s3_cd[j];
        end
        // matcher state
        on <= n_on;
        alive <= n_alive;
        pend <= n_pend;
        if (n_start) begin
            for (j = 0; j < N; j = j + 1) md[j] <= m_cd[j];
            mlen <= 6'd1;
            mb0 <= m_b;
        end
        if (n_cont) begin
            mlen <= mlen + 1'b1;
            if (mlen == 6'd1) mb1 <= m_b;
        end
        if (n_tok && !pend && n_pend) pend_b <= mb1;
        // token FIFO
        if (n_tok) begin
            tf_t[tf_w] <= n_tt;
            tf_d[tf_w] <= n_td;
            tf_w <= tf_w + 1'b1;
        end
        if (tf_pop) tf_r <= tf_r + 1'b1;
        tf_n <= tf_n + n_tok - tf_pop;
        if (rst) begin
            pc <= 0; flushing <= 1'b0; rel <= 0;
            s1_v <= 1'b0; s2_v <= 1'b0; s3_v <= 1'b0; m_v <= 1'b0;
            on <= 1'b0; pend <= 1'b0;
            tf_n <= 0; tf_w <= 0; tf_r <= 0;
        end
    end

    // ===================================================================================
    // Bit packer: tokens to 16-bit words, most significant bit first
    // ===================================================================================
    reg  [30:0] acc = 0;
    reg  [4:0]  nb = 0;
    wire        oslot = !o_valid || o_ready;
    wire        emit = nb >= 5'd16 && oslot;
    wire [4:0]  nb1 = emit ? nb - 5'd16 : nb;
    wire        t_any = tf_n != 0;
    wire [1:0]  t_t = tf_t[tf_r];
    wire [15:0] t_d = tf_d[tf_r];
    wire        t_end = t_any && t_t == 2'd2;
    // tokens: up to 16 bits (nb1 < 16 leaves room in 31 bits); the end needs the slot
    assign tf_pop = t_any && nb1 < 5'd16 && (!t_end || (!emit && oslot));
    wire [4:0]  tb = t_t == 2'd0 ? 5'd9 : 5'd16;
    wire [15:0] tv = t_t == 2'd0 ? {7'd0, 1'b1, t_d[7:0]} : {1'b0, t_d[14:0]};
    wire [30:0] w_full = acc >> (nb - 5'd16);
    wire [30:0] w_last = acc << (5'd16 - nb1);
    always @(posedge clk) begin
        if (o_valid && o_ready) o_valid <= 1'b0;
        if (emit) begin
            o_valid <= 1'b1;
            o_data  <= {w_full[7:0], w_full[15:8]};
            o_nb    <= 2'd2;
            o_last  <= 1'b0;
        end
        nb <= nb1;
        if (tf_pop) begin
            if (t_end) begin
                o_valid <= 1'b1;
                o_data  <= {w_last[7:0], w_last[15:8]};
                o_nb    <= nb1 == 0 ? 2'd0 : nb1 <= 5'd8 ? 2'd1 : 2'd2;
                o_last  <= 1'b1;
                nb      <= 0;
            end else begin
                acc <= (acc << tb) | tv;
                nb  <= nb1 + tb;
            end
        end
        if (rst) begin nb <= 0; o_valid <= 1'b0; end
    end
endmodule
