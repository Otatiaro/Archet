// LZSS compressor, heatshrink format (window 2^10, lookahead 2^5): each chunk decodes
// with the standard heatshrink decoder. One input byte per cycle, plus one bubble after
// each back-reference that a mismatch ends. Reference model, bit for bit:
// sim/lzss_model.py (Encoder, N = 4, HB = 9).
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
// Two parts, joined by a FIFO of positions with their candidates:
//   search  front (bytes to positions with their key b, b+1, b+2), S1 (bucket address,
//           table read), S2 (bucket, forwarded from the write of the previous position;
//           candidates; insertion written back), S3 (distance bounds), then the FIFO.
//           It advances whenever the FIFO has room for the positions in flight, whatever
//           the matcher decides; positions enter the window from S1.
//   matcher M compares the byte of its position with the window, starts, extends or ends
//           a match and emits tokens. The window reads of the next position (FIFO head)
//           are issued in the cycle before, from its candidates or the match in progress.
//           A mismatch ends a match on the byte M holds: M keeps it one more cycle
//           (bubble) to issue its own window reads, then searches from it.
// The decision depends on the window data through one late signal, `hit`; both outcomes
// are worked out from registers beside the window read, `hit` selects.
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
    localparam QW = 1 + 8 + 11 + N + N * 11;   // FIFO item: end, byte, position, candidates
    integer j;
    genvar g;

    // ===================================================================================
    // Search
    // ===================================================================================
    reg  [3:0]  qn = 0;                        // FIFO count
    wire        sadv = qn <= 4'd4;             // room for the three positions in flight + 1

    // input buffer, two items
    reg  [8:0]  ib0 = 0, ib1 = 0;              // {end, byte}
    reg  [1:0]  ibn = 0;
    assign i_ready = ibn != 2'd2;
    wire        h_v = ibn != 0;
    wire        h_end = ib0[8];
    wire [7:0]  h_data = ib0[7:0];

    // front: bytes to positions
    reg  [1:0]  pc = 0;                        // pending bytes (no key yet)
    reg  [7:0]  pb0 = 0, pb1 = 0;
    reg         flushing = 1'b0;
    reg  [10:0] pos = 0, rel = 0;              // absolute position mod 2^11, position in the chunk
    wire        take = h_v && sadv && !flushing;
    reg         f_v, f_end, f_key;
    always @* begin
        f_v = 1'b0; f_end = 1'b0; f_key = 1'b0;
        if (flushing) begin
            f_v = 1'b1;
            f_end = pc == 0;
        end else if (take && !h_end && pc == 2'd2) begin
            f_v = 1'b1;
            f_key = 1'b1;
        end
    end
    wire f_pos = sadv && f_v && !f_end;        // a position leaves the front

    function [7:0] rotl8(input [7:0] x, input integer k);
        rotl8 = (x << k) | (x >> (8 - k));
    endfunction
    wire [7:0]    h8 = h_data ^ rotl8(pb1, 3) ^ rotl8(pb0, 5);
    wire [7:0]    hx = (pb0 >> 6) ^ pb1;
    wire [HB-1:0] f_h;
    generate if (HB > 8) begin : g_hb
        assign f_h = {hx[HB-9:0], h8};         // as hash3 of the model
    end else begin : g_h8
        assign f_h = h8[HB-1:0];
    end endgenerate

    reg           s1_v = 0, s1_end = 0, s1_key = 0, s1_wr = 0;
    reg  [7:0]    s1_b = 0, s1_k1 = 0;
    reg  [10:0]   s1_pos = 0, s1_rel = 0;
    reg  [HB-1:0] s1_h = 0;
    reg           s2_v = 0, s2_end = 0, s2_key = 0;
    reg  [7:0]    s2_b = 0, s2_k1 = 0;
    reg  [10:0]   s2_pos = 0, s2_rel = 0;
    reg  [HB-1:0] s2_h = 0;
    reg           s3_v = 0, s3_end = 0;
    reg  [7:0]    s3_b = 0;
    reg  [10:0]   s3_pos = 0, s3_rel = 0;
    reg  [N-1:0]  s3_ck = 0;
    reg  [10:0]   s3_cd [0:N-1];
    initial for (j = 0; j < N; j = j + 1) s3_cd[j] = 0;

    // hash table: bucket read for the item of S2 after the edge, written back on advance
    // (a read meeting the write of the same edge is resolved by lw_*)
    (* no_rw_check *) reg [N*EW-1:0] tab [0:(1 << HB) - 1];
    reg  [N*EW-1:0] tq = 0;
    integer z;
    initial for (z = 0; z < (1 << HB); z = z + 1) tab[z] = 0;
    reg             lw_v = 1'b0;               // last edge wrote lw_d at lw_a
    reg  [HB-1:0]   lw_a = 0;
    reg  [N*EW-1:0] lw_d = 0;
    wire [N*EW-1:0] bkt = lw_v && lw_a == s2_h ? lw_d : tq;
    wire [N*EW-1:0] nbkt = {bkt[(N-1)*EW-1:0], s2_pos, s2_b, s2_k1};
    wire            tw = sadv && s2_v && s2_key;
    always @(posedge clk) begin
        tq <= tab[sadv ? s1_h : s2_h];
        if (tw) tab[s2_h] <= nbkt;
        lw_v <= tw;
        lw_a <= s2_h;
        lw_d <= nbkt;
    end
    // candidates of S2: key and distance; the bounds of the distance in S3
    reg  [N-1:0] c_k;
    reg  [10:0]  c_d [0:N-1];
    always @* for (j = 0; j < N; j = j + 1) begin
        c_d[j] = s2_pos - bkt[j*EW+16 +: 11];
        c_k[j] = s2_v && s2_key && bkt[j*EW+8 +: 8] == s2_b && bkt[j*EW +: 8] == s2_k1;
    end
    reg  [N-1:0] s3_cv;
    always @* for (j = 0; j < N; j = j + 1)
        s3_cv[j] = s3_ck[j] && s3_cd[j] != 0 && s3_cd[j] <= 11'd1024 && s3_cd[j] <= s3_rel;

    always @(posedge clk) begin
        s1_wr <= f_pos;
        if (sadv) begin
            // front
            if (flushing) begin
                if (pc != 0) begin pb0 <= pb1; pc <= pc - 1'b1; end
                else flushing <= 1'b0;
            end else if (take) begin
                if (h_end) flushing <= 1'b1;
                else if (pc == 2'd2) begin pb0 <= pb1; pb1 <= h_data; end
                else begin
                    if (pc == 0) pb0 <= h_data; else pb1 <= h_data;
                    pc <= pc + 1'b1;
                end
            end
            if (f_pos) begin pos <= pos + 1'b1; rel <= rel == 11'h7FF ? rel : rel + 1'b1; end
            if (f_v && f_end) rel <= 0;
            // stages
            s1_v <= f_v; s1_end <= f_end; s1_key <= f_key; s1_b <= pb0; s1_k1 <= pb1;
            s1_pos <= pos; s1_rel <= rel; s1_h <= f_h;
            s2_v <= s1_v; s2_end <= s1_end; s2_key <= s1_key; s2_b <= s1_b; s2_k1 <= s1_k1;
            s2_pos <= s1_pos; s2_rel <= s1_rel; s2_h <= s1_h;
            s3_v <= s2_v; s3_end <= s2_end; s3_b <= s2_b; s3_pos <= s2_pos; s3_ck <= c_k;
            s3_rel <= s2_rel;
            for (j = 0; j < N; j = j + 1) s3_cd[j] <= c_d[j];
        end
        // input buffer: the head leaves when the front takes it
        begin : ibuf
            reg [8:0] nin;
            nin = {i_end, i_data};
            case ({i_valid && i_ready, take})
            2'b10: begin if (ibn == 0) ib0 <= nin; else ib1 <= nin; ibn <= ibn + 1'b1; end
            2'b01: begin ib0 <= ib1; ibn <= ibn - 1'b1; end
            2'b11: begin if (ibn == 2'd1) ib0 <= nin; else begin ib0 <= ib1; ib1 <= nin; end end
            default: ;
            endcase
        end
        if (rst) begin
            ibn <= 0; pc <= 0; flushing <= 1'b0; rel <= 0;
            s1_v <= 1'b0; s2_v <= 1'b0; s3_v <= 1'b0;
        end
    end

    // window: four copies, one per candidate. A position is written on the edge after it
    // enters S1, well before the matcher reads it (from the FIFO head at the earliest);
    // reads stay within 1024 + a few positions behind the writes: no collision logic.
    reg  [10:0] wa [0:N-1];                    // read addresses (matcher, below)
    wire [7:0]  wq [0:N-1];
    generate for (g = 0; g < N; g = g + 1) begin : g_win
        (* no_rw_check *) reg [7:0] win [0:2047];
        reg [7:0] q = 0;
        integer z;
        initial for (z = 0; z < 2048; z = z + 1) win[z] = 0;
        always @(posedge clk) begin
            if (s1_wr) win[s1_pos] <= s1_b;
            q <= win[wa[g]];
        end
        assign wq[g] = q;
    end endgenerate

    // ===================================================================================
    // FIFO of positions (8 items, distributed RAM)
    // ===================================================================================
    reg  [QW-1:0] qm [0:7];
    reg  [2:0]    qw = 0, qr = 0;
    wire          qpush = sadv && s3_v;
    wire [QW-1:0] qin;
    assign qin[0] = s3_end;
    assign qin[8:1] = s3_b;
    assign qin[19:9] = s3_pos;
    assign qin[19+N:20] = s3_cv;
    generate for (g = 0; g < N; g = g + 1) begin : g_qin
        assign qin[20+N+11*g +: 11] = s3_cd[g];
    end endgenerate
    wire [QW-1:0] qh = qm[qr];                 // FIFO head
    // Two-entry buffer between the FIFO and the matcher: the FIFO is read on registered
    // state only (room in the buffer); the matcher decision, which comes late, only
    // selects what the head register of the buffer takes.
    reg  [QW-1:0] sk0 = 0, sk1 = 0;
    reg  [1:0]    skn = 0;
    wire          fpop = qn != 0 && skn != 2'd2;
    wire          cons;                        // the matcher takes the head (n_adv)
    wire          q_v = skn != 0;
    wire [7:0]    q_b = sk0[8:1];
    wire [10:0]   q_pos = sk0[19:9];
    wire [N-1:0]  q_cv = sk0[19+N:20];
    wire [10:0]   q_cd [0:N-1];
    generate for (g = 0; g < N; g = g + 1) begin : g_qcd
        assign q_cd[g] = sk0[20+N+11*g +: 11];
    end endgenerate
    // what the buffer becomes, taken or not
    wire [QW-1:0] sk0_t = skn == 2'd2 ? sk1 : qh, sk0_n = skn == 2'd0 ? qh : sk0;
    wire [1:0]    skn_t = skn + fpop - 1'b1, skn_n = skn + fpop;
    always @(posedge clk) begin
        if (qpush) begin qm[qw] <= qin; qw <= qw + 1'b1; end
        if (fpop) qr <= qr + 1'b1;
        qn <= qn + qpush - fpop;
        sk0 <= cons ? sk0_t : sk0_n;
        if (fpop && (cons ? skn == 2'd2 : skn == 2'd1)) sk1 <= qh;
        skn <= cons ? skn_t : skn_n;
        if (rst) begin qn <= 0; qw <= 0; qr <= 0; skn <= 0; end
    end

    // ===================================================================================
    // Matcher (stage M)
    // ===================================================================================
    reg         m_v = 0, m_end = 0;
    reg  [7:0]  m_b = 0;
    reg  [10:0] m_pos = 0;
    reg  [N-1:0] m_cv = 0;
    reg  [10:0] m_cd [0:N-1];
    reg         on = 1'b0;                     // match in progress
    reg  [N-1:0] alive = 0;
    reg  [10:0] md [0:N-1];
    reg  [5:0]  mlen = 0;
    reg  [7:0]  mb0 = 0, mb1 = 0;              // first bytes of the match (stale entry)
    reg         pend = 1'b0;                   // second literal of a failed start
    reg  [7:0]  pend_b = 0;
    initial for (j = 0; j < N; j = j + 1) begin m_cd[j] = 0; md[j] = 0; end

    // token FIFO: 0 literal, 1 back-reference, 2 end of chunk
    reg  [1:0]  tf_t [0:3];
    reg  [15:0] tf_d [0:3];
    reg  [2:0]  tf_n = 0;
    reg  [1:0]  tf_w = 0, tf_r = 0;
    wire        tf_pop;
    // a token is registered (tk_*) and written into the FIFO on the next cycle
    reg         tk_v = 1'b0;
    reg  [1:0]  tk_t = 0;
    reg  [N-1:0] tk_mask = 0;                  // candidates of a back-reference: the first wins
    reg  [4:0]  tk_len = 0;                    // length - 1
    reg  [7:0]  tk_lit = 0;
    wire        room = tf_n < (tk_v ? 3'd3 : 3'd4);

    // first index set in a mask (the first of the bucket)
    function [1:0] first(input [N-1:0] m);
        first = m[0] ? 2'd0 : m[1] ? 2'd1 : m[2] ? 2'd2 : 2'd3;
    endfunction

    reg  [N-1:0] eq;
    always @* for (j = 0; j < N; j = j + 1) eq[j] = wq[j] == m_b;

    // dec: {adv, on, tok, pend, start, cont}, for an outcome `hit`. Every input is an
    // argument: a continuous assignment is evaluated again only when its operands change.
    function [5:0] decide(input hit, input pend, input m_v, input m_end, input on,
                          input [5:0] mlen, input room);
        reg a, o, t, p, s, c;
        begin
            a = 1'b1; o = on; t = 1'b0; p = pend; s = 1'b0; c = 1'b0;
            if (pend) begin
                a = 1'b0; t = 1'b1; p = 1'b0;
            end else if (!m_v) begin
                a = 1'b1;
            end else if (m_end) begin
                t = 1'b1;
                if (on) begin                       // the chunk ends the match
                    a = 1'b0; o = 1'b0; p = mlen == 6'd2;
                end
            end else if (on) begin
                if (hit) begin
                    if (mlen == 6'd31) begin o = 1'b0; t = 1'b1; end   // 32 bytes: the end
                    else c = 1'b1;
                end else begin                      // mismatch: M searches from its byte next
                    a = 1'b0; o = 1'b0; t = 1'b1; p = mlen == 6'd2;
                end
            end else begin
                if (hit) begin o = 1'b1; s = 1'b1; end
                else t = 1'b1;
            end
            // a token needs room in the FIFO, otherwise everything holds
            if (t && !room) begin
                a = 1'b0; o = on; t = 1'b0; p = pend; s = 1'b0; c = 1'b0;
            end
            decide = {a, o, t, p, s, c};
        end
    endfunction
    wire [5:0]   dec0 = decide(1'b0, pend, m_v, m_end, on, mlen, room);
    wire [5:0]   dec1 = decide(1'b1, pend, m_v, m_end, on, mlen, room);
    wire [N-1:0] mask = on ? alive : m_cv;
    wire [N-1:0] heq = mask & eq;
    wire         hit = |heq;
    wire         n_adv, n_on, n_tok, n_pend, n_start, n_cont;
    assign {n_adv, n_on, n_tok, n_pend, n_start, n_cont} = hit ? dec1 : dec0;
    wire [N-1:0] n_alive = n_start || n_cont ? heq : alive;
    assign cons = n_adv && q_v;

    // token: back-reference at the end of a match (32 bytes reached, a mismatch, the end
    // of the chunk), literal (none, or a failed start), end of chunk
    reg  [1:0]  n_tt;
    reg  [4:0]  n_len;
    reg  [7:0]  n_lit;
    always @* begin
        n_tt = 2'd0; n_len = mlen[4:0] - 1'b1; n_lit = mb0;
        if (pend)
            n_lit = pend_b;
        else if (!on && m_end)
            n_tt = 2'd2;
        else if (!on)
            n_lit = m_b;
        else if (hit && !m_end) begin
            n_tt = 2'd1; n_len = 5'd31;
        end else if (mlen >= 3)
            n_tt = 2'd1;
    end
    // its distance, on the next cycle (md holds until a new match starts, which cannot be
    // decided before that cycle ends)
    wire [10:0] tk_d = md[first(tk_mask)];
    wire [15:0] tk_data = tk_t == 2'd1 ? {1'b0, tk_d[9:0] - 1'b1, tk_len} : {8'd0, tk_lit};

    // window read addresses for the item M holds after the edge (M's own when it stays,
    // the FIFO head when it advances): the differences come from registers, each outcome
    // selects one, `hit` selects the outcome
    reg  [10:0] wa_mm [0:N-1], wa_mc [0:N-1], wa_sc [0:N-1], wa_sm [0:N-1], wa_ss [0:N-1];
    reg  [10:0] wa0 [0:N-1], wa1 [0:N-1];
    function [10:0] pick(input [5:0] d, input [10:0] mm, mc, sc, sm, ss);
        pick = !d[5] ? (d[4] ? mm : mc) : d[1] ? sc : d[4] ? sm : ss;
    endfunction
    always @* for (j = 0; j < N; j = j + 1) begin
        wa_mm[j] = m_pos - md[j];
        wa_mc[j] = m_pos - m_cd[j];
        wa_sc[j] = q_pos - m_cd[j];
        wa_sm[j] = q_pos - md[j];
        wa_ss[j] = q_pos - q_cd[j];
        wa0[j] = pick(dec0, wa_mm[j], wa_mc[j], wa_sc[j], wa_sm[j], wa_ss[j]);
        wa1[j] = pick(dec1, wa_mm[j], wa_mc[j], wa_sc[j], wa_sm[j], wa_ss[j]);
        wa[j] = hit ? wa1[j] : wa0[j];
    end

    always @(posedge clk) begin
        if (n_adv) begin
            m_v <= q_v; m_end <= sk0[0]; m_b <= q_b; m_pos <= q_pos; m_cv <= q_cv;
            for (j = 0; j < N; j = j + 1) m_cd[j] <= q_cd[j];
        end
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
        tk_v <= n_tok;
        if (n_tok) begin
            tk_t    <= n_tt;
            tk_mask <= on && hit && !m_end ? heq : alive;
            tk_len  <= n_len;
            tk_lit  <= n_lit;
        end
        if (tk_v) begin
            tf_t[tf_w] <= tk_t;
            tf_d[tf_w] <= tk_data;
            tf_w <= tf_w + 1'b1;
        end
        if (tf_pop) tf_r <= tf_r + 1'b1;
        tf_n <= tf_n + tk_v - tf_pop;
        if (rst) begin
            m_v <= 1'b0; on <= 1'b0; pend <= 1'b0; tk_v <= 1'b0;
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
