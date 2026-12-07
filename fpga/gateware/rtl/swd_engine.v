// SWD / JTAG / cJTAG (OScan1) engine, system clock (50 MHz).
//
// Executes a queue of 32-bit command words (docs/protocol.md, "SWD stream") without
// the MCU: SWD transfers with WAIT retries, parity and block repeats, raw sequences,
// JTAG sequences and scans, OScan1 escapes, target pins, delays and markers. Results
// go to the SWD uplink stream as 32-bit words (two 16-bit FIFO words, low first).
//
// Bit timing: one bit (or OScan1 slot) lasts N = cfg_div system cycles. SWCLK/TCK is
// produced by the DDR output register of its pin, so N = 1 gives 50 MHz: low during
// the first N half-cycles of the bit, high during the last N. The host changes its
// data at the start of the bit (falling edge) and the target samples on the rising
// edge. A target bit is sampled cfg_sdly half-cycles (10 ns) after the start of its
// bit, from the DDR input register of SWDIO (SWD, OScan1) or from the resynchronised
// TDO (JTAG): the delay compensates the cable and translator round trip. Between
// operations the clock rests high.
//
// SWD: the target launches a bit on the rising edge that ends the previous bit, so a
// target bit is valid from about the start of its own bit; a delay of the round trip
// plus margin suits every clock divider. JTAG: TDO changes on the falling edge that
// starts the bit; add the TDO resynchronisation (2 to 3 cycles).
module swd_engine (
    input  wire        clk,
    input  wire        rst,
    // configuration
    input  wire [15:0] cfg_div,     // >= 1
    input  wire [5:0]  cfg_sdly,
    input  wire [1:0]  cfg_trn,     // turnaround cycles - 1
    input  wire [1:0]  cfg_mode,    // 0 SWD, 1 JTAG, 2 OScan1
    input  wire        cfg_dataph,  // data phase after WAIT / FAULT
    input  wire [7:0]  cfg_retry,
    input  wire [5:0]  cfg_idle,    // idle cycles after each transfer (0..32)
    input  wire        tick_us,
    input  wire        clear_err,
    input  wire        abort,
    // command bytes (async FIFO read side)
    input  wire        c_empty,
    output wire        c_re,
    input  wire [7:0]  c_rd,
    // results (SPRAM FIFO write side)
    output reg         r_we = 1'b0,
    output reg  [15:0] r_wd,
    output wire        r_commit,
    input  wire        r_ready,
    output reg         r_flush = 1'b0,
    // pins
    output reg         o_clk0 = 1'b1,  // SWCLK during the first half of the next cycle
    output reg         o_clk1 = 1'b1,  // its second half (one cycle later, see below)
    output reg         o_dio = 1'b0,
    output reg         o_oe = 1'b0,
    output reg         o_tdi = 1'b0,
    input  wire        i_dio0,         // SWDIO sampled at the start of a cycle
    input  wire        i_dio1,         // and at its middle (both seen one cycle later)
    input  wire        i_tdo,          // TDO, resynchronised
    output reg         pin_we = 1'b0,  // target pins write (PINS command)
    output reg  [3:0]  pin_wd,         // {set IO0, set nRST, IO0, nRST}
    // status
    output wire        idle,
    output reg         err = 1'b0
);
    // ===================================================================================
    // Command word assembler: bytes, little endian.
    // ===================================================================================
    reg  [31:0] asm_w, word;
    reg  [1:0]  nb = 0;
    reg         rd_pend = 1'b0, w_valid = 1'b0;
    wire        w_take;
    assign c_re = !c_empty && !rd_pend && !abort && !(nb == 2'd3 && w_valid && !w_take);
    always @(posedge clk) begin
        rd_pend <= c_re;
        if (w_take) w_valid <= 1'b0;
        if (rd_pend) begin
            asm_w <= {c_rd, asm_w[31:8]};
            nb    <= nb + 1'b1;
            if (nb == 2'd3) begin
                word    <= {c_rd, asm_w[31:8]};
                w_valid <= 1'b1;
            end
        end
        if (rst || abort) begin
            nb <= 0; w_valid <= 1'b0; rd_pend <= 1'b0;
        end
    end

    // ===================================================================================
    // PHY: one current operation and one pending, issued by the sequencer.
    // ===================================================================================
    localparam K_OUT = 3'd0, K_IN = 3'd1, K_TRN = 3'd2, K_ESC = 3'd3, K_JTAG = 3'd4;
    reg        p_valid = 1'b0;
    reg [2:0]  p_kind;
    reg [4:0]  p_n;                     // bits - 1
    reg [31:0] p_d, p_t;
    reg        p_cap, p_last;
    reg        c_valid = 1'b0;
    reg [2:0]  c_kind;
    reg [4:0]  c_n;                     // bits - 1
    reg [31:0] c_d, c_t;                // SWDIO/TMS data, TDI data
    reg        c_cap, c_last;           // c_last: TMS 1 on the last bit (JTAG scan)
    reg [4:0]  bi = 0;                  // bit index
    reg [1:0]  slot = 0;                // OScan1 slot
    reg [15:0] cc = 0;                  // cycle in the slot
    wire       oscan = cfg_mode == 2'd2;
    wire       jtag4 = cfg_mode == 2'd1;
    wire [1:0] nslot = (c_kind == K_JTAG && oscan) ? 2'd2 : 2'd0;
    reg [15:0] div_m1 = 0;
    always @(posedge clk) div_m1 <= cfg_div - 1'b1;
    wire       last_cyc  = cc == div_m1;
    wire       last_slot = slot == nslot;
    wire       last_bit  = bi == c_n;          // c_n holds bits - 1
    wire       op_end    = c_valid && last_cyc && last_slot && last_bit;
    wire       phy_ready = !p_valid;
    wire       phy_quiet = !c_valid && !p_valid;
    reg        issue = 1'b0;            // the sequencer wrote p_* this cycle

    always @(posedge clk) begin
        if (issue) p_valid <= 1'b1;
        if (!c_valid || op_end) begin
            bi <= 0; slot <= 0; cc <= 0;
            if (p_valid) begin
                c_valid <= 1'b1;
                c_kind <= p_kind; c_n <= p_n; c_d <= p_d; c_t <= p_t; c_cap <= p_cap;
                c_last <= p_last;
                p_valid <= issue;
            end else
                c_valid <= 1'b0;
        end else begin
            cc <= last_cyc ? 16'd0 : cc + 1'b1;
            if (last_cyc) begin
                if (last_slot) begin
                    slot <= 0;
                    bi   <= bi + 1'b1;
                end else
                    slot <= slot + 1'b1;
            end
        end
        if (rst || abort) begin
            p_valid <= 1'b0; c_valid <= 1'b0; bi <= 0; slot <= 0; cc <= 0;
        end
    end

    // Outputs for the next cycle (the IO registers add one cycle to all of them).
    wire [16:0] h0 = {cc, 1'b0}, h1 = {cc, 1'b1};
    wire        esc  = c_kind == K_ESC;
    wire        dbit = c_last ? last_bit : c_d[bi], tbit = c_t[bi];
    wire        starting = c_valid && cc == 0;
    reg         cap_slot = 1'b0;
    // The IO cell takes D_OUT_0 on the next rising edge but D_OUT_1 on the falling
    // edge of the current cycle: the second half goes through one more register.
    reg         ck1 = 1'b1;
    always @(posedge clk) begin
        cap_slot <= 1'b0;
        o_clk1   <= ck1;
        if (c_valid) begin
            o_clk0 <= esc ? 1'b1 : h0 >= cfg_div;
            ck1    <= esc ? 1'b1 : h1 >= cfg_div;
        end else begin
            o_clk0 <= 1'b1;
            ck1    <= 1'b1;
        end
        if (starting) begin
            case (c_kind)
            K_OUT: begin o_oe <= 1'b1; o_dio <= dbit; end
            K_IN, K_TRN: o_oe <= 1'b0;
            K_ESC: begin o_oe <= 1'b1; o_dio <= ~o_dio; end
            default:
                if (oscan) case (slot)
                    2'd0: begin o_oe <= 1'b1; o_dio <= ~tbit; end   // nTDI
                    2'd1: begin o_oe <= 1'b1; o_dio <= dbit; end    // TMS
                    default: o_oe <= 1'b0;                          // TDO
                endcase else begin
                    o_oe <= 1'b1; o_dio <= dbit; o_tdi <= tbit;
                end
            endcase
            cap_slot <= c_cap && (c_kind == K_IN || (c_kind == K_JTAG && (!oscan || slot == 2'd2)));
        end
        if (rst || abort) begin
            o_oe <= 1'b0; o_clk0 <= 1'b1; ck1 <= 1'b1; cap_slot <= 1'b0;
        end
    end

    // Capture tokens: bit k set = take the sample k half-cycles after the start of the
    // pin cycle that follows. Tokens keep the parity of cfg_sdly: one capture per cycle.
    // cap_slot is one cycle after the slot start and the outputs one cycle after
    // that, so a token inserted now at cfg_sdly reaches bit 0 or 1 when the samples of
    // the wanted half-cycle are presented.
    reg  [33:0] tok = 0;
    reg  [31:0] cap = 0, cap_word = 0;
    reg  [15:0] cap_cnt = 0;
    reg         cap_wv = 1'b0;
    reg         cap_clr = 1'b0;
    reg         cap_align = 1'b0;       // shift cap right by one (partial last word)
    wire        s0 = jtag4 ? i_tdo : i_dio0;
    wire        s1 = jtag4 ? i_tdo : i_dio1;
    wire        hit = tok[0] | tok[1];
    wire [31:0] cap_n = {tok[0] ? s0 : s1, cap[31:1]};
    always @(posedge clk) begin
        tok    <= (tok >> 2) | (cap_slot ? (34'd1 << cfg_sdly[4:0]) : 34'd0);
        cap_wv <= 1'b0;
        if (cap_align) cap <= {1'b0, cap[31:1]};
        if (hit) begin
            cap     <= cap_n;
            cap_cnt <= cap_cnt + 1'b1;
            if (cap_cnt[4:0] == 5'd31) begin
                cap_word <= cap_n;
                cap_wv   <= 1'b1;
            end
        end
        if (cap_clr) cap_cnt <= 0;
        if (rst || abort) begin tok <= 0; cap_cnt <= 0; end
    end
    reg  tok_zero = 1'b1;
    always @(posedge clk) tok_zero <= ((tok >> 2) | (cap_slot ? (34'd1 << cfg_sdly[4:0]) : 34'd0)) == 0;
    wire cap_quiet = tok_zero && !cap_slot;

    // ===================================================================================
    // Result words: low half then high half, committed together.
    // ===================================================================================
    reg        res_v = 1'b0, res_hi = 1'b0, res_mark = 1'b0;
    reg [31:0] res_w;
    reg        push = 1'b0, push_mark = 1'b0;
    reg [31:0] push_w;
    wire       res_free = !res_v && !push;
    assign r_commit = res_hi;
    always @(posedge clk) begin
        r_flush <= 1'b0;
        if (push) begin
            res_v <= 1'b1; res_w <= push_w; res_hi <= 1'b0; res_mark <= push_mark;
        end else if (res_v) begin
            if (!r_we) begin
                r_we <= 1'b1;
                r_wd <= res_w[15:0];
            end else if (r_ready) begin
                if (res_hi) begin
                    r_we    <= 1'b0;
                    res_v   <= 1'b0;
                    res_hi  <= 1'b0;
                    r_flush <= res_mark;
                end else begin
                    r_wd   <= res_w[31:16];
                    res_hi <= 1'b1;
                end
            end
        end
        if (rst) begin res_v <= 1'b0; r_we <= 1'b0; res_hi <= 1'b0; end
    end

    // ===================================================================================
    // Sequencer
    // ===================================================================================
    localparam [7:0] OP_NOP = 8'h00, OP_XFER = 8'h01, OP_SEQO = 8'h02, OP_SEQI = 8'h03,
                     OP_ESC = 8'h04, OP_JSEQ = 8'h10, OP_JSCAN = 8'h11, OP_PINS = 8'h20,
                     OP_DELAY = 8'h21, OP_MARK = 8'h3F;
    localparam [4:0] S_FETCH = 0, S_WIDLE = 1, S_DELAY = 2, S_ESC = 3,
                     S_XNEXT = 4, S_XREQ = 5, S_XTRN = 6, S_XACK = 7, S_XACKW = 8,
                     S_XRPAR = 9, S_XRTRN = 10, S_XRDONE = 11, S_XWDATA = 12, S_XWPAR = 13,
                     S_XIDLE = 14, S_XFAIL = 15, S_STATUS = 16,
                     S_SEQ = 17, S_SCANPOST = 18, S_CAPEND = 19;

    reg [4:0]  st = S_FETCH;
    reg [7:0]  op, p8;
    reg [15:0] n16, xi, nok, rem;
    reg [7:0]  retries;
    reg [31:0] wdata;
    reg [2:0]  ack;
    reg        ok, perr, xerr, rnw, skip;
    reg [23:0] dly;
    reg        tms_words, have_tms, cap_on, scan_ir, scan_pre;
    reg [31:0] tmsw;
    reg [15:0] cap_need, pushed_n;
    reg [4:0]  align_n;

    wire [5:0] chunk = rem >= 16'd32 ? 6'd32 : rem[5:0];
    wire [3:0] req = p8[3:0];           // {A3, A2, RnW, APnDP}
    wire [7:0] req_byte = {1'b1, 1'b0, ^req, req, 1'b1};
    reg  [15:0] nwords = 0;
    always @(posedge clk) nwords <= (cap_need + 16'd31) >> 5;

    assign w_take = (st == S_FETCH && w_valid) ||
                    (st == S_XNEXT && w_valid && !rnw && xi != n16) ||
                    (st == S_SEQ && w_valid && phy_ready && !issue && !scan_pre && rem != 0 &&
                     op != OP_SEQI);

    assign idle = st == S_FETCH && !w_valid && phy_quiet && !res_v && !push && c_empty;

    always @(posedge clk) begin
        issue     <= 1'b0;
        push      <= 1'b0;
        push_mark <= 1'b0;
        cap_clr   <= 1'b0;
        cap_align <= 1'b0;
        pin_we    <= 1'b0;
        if (clear_err) err <= 1'b0;

        case (st)
        S_FETCH: if (w_valid) begin
            op   <= word[7:0];
            p8   <= word[15:8];
            n16  <= word[31:16];
            skip <= err;
            case (word[7:0])
            OP_XFER: begin
                xi <= 0; nok <= 0; rnw <= word[9]; xerr <= 1'b0; perr <= 1'b0; ack <= 3'b000;
                retries <= 0;
                st <= S_XNEXT;
            end
            OP_SEQO, OP_SEQI, OP_JSEQ, OP_JSCAN: begin
                rem <= word[31:16];
                cap_clr <= 1'b1;
                cap_on <= word[7:0] == OP_SEQI ||
                          ((word[7:0] == OP_JSEQ || word[7:0] == OP_JSCAN) && word[8]);
                tms_words <= word[7:0] == OP_JSEQ && word[9];
                have_tms  <= 1'b0;
                scan_ir   <= word[9];
                scan_pre  <= word[7:0] == OP_JSCAN;
                cap_need  <= 0;
                pushed_n  <= 0;
                align_n   <= 5'd0 - word[20:16];      // 32 - n mod 32
                st <= S_SEQ;
            end
            OP_ESC: begin
                rem <= word[31:16];
                if (!err) st <= S_ESC;
            end
            OP_PINS: begin
                pin_we <= !err;
                pin_wd <= word[11:8];
            end
            OP_DELAY: if (!err) begin
                dly <= {word[15:8], word[31:16]};
                st  <= S_DELAY;
            end
            OP_MARK: begin
                push <= 1'b1; push_mark <= 1'b1;
                push_w <= {word[31:16], 7'd0, err, 8'h3F};
                st <= S_WIDLE;
            end
            default: ;
            endcase
        end

        // Wait until the result has been written before the next command.
        S_WIDLE: if (res_free) st <= S_FETCH;

        S_DELAY: if (phy_quiet && tick_us) begin
            if (dly == 0) st <= S_FETCH;
            else dly <= dly - 1'b1;
        end

        S_ESC: if (phy_ready && !issue) begin
            if (rem == 0) st <= S_FETCH;
            else begin
                issue <= 1'b1; p_last <= 1'b0; p_kind <= K_ESC; p_n <= chunk - 1'b1; p_cap <= 1'b0;
                rem <= rem - chunk;
            end
        end

        // ---------------- SWD transfer --------------------------------------------------
        S_XNEXT:
            if (xi == n16) st <= S_STATUS;
            else if (skip || xerr) begin
                // skipped or after an error: zeros for reads, data dropped for writes
                if (rnw) begin
                    if (res_free) begin push <= 1'b1; push_w <= 0; xi <= xi + 1'b1; end
                end else if (w_valid) xi <= xi + 1'b1;
            end else if (rnw) st <= S_XREQ;
            else if (w_valid) begin
                wdata <= word;
                st <= S_XREQ;
            end
        S_XREQ: if (phy_ready && !issue && cap_quiet && !c_valid) begin
            cap_clr <= 1'b1;
            issue <= 1'b1; p_last <= 1'b0; p_kind <= K_OUT; p_n <= 5'd7; p_d <= {24'd0, req_byte}; p_cap <= 1'b0;
            st <= S_XTRN;
        end
        S_XTRN: if (phy_ready && !issue) begin
            issue <= 1'b1; p_last <= 1'b0; p_kind <= K_TRN; p_n <= {3'd0, cfg_trn}; p_cap <= 1'b0;
            st <= S_XACK;
        end
        S_XACK: if (phy_ready && !issue) begin
            issue <= 1'b1; p_last <= 1'b0; p_kind <= K_IN; p_n <= 5'd2; p_cap <= 1'b1;
            st <= S_XACKW;
        end
        S_XACKW: if (cap_cnt == 3 && phy_quiet && !issue) begin
            ack <= cap[31:29];
            ok  <= cap[31:29] == 3'b001;
            cap_clr <= 1'b1;            // data bits count from 0
            if (cap[31:29] == 3'b001 && rnw) begin
                issue <= 1'b1; p_last <= 1'b0; p_kind <= K_IN; p_n <= 5'd31; p_cap <= 1'b1;
                st <= S_XRPAR;
            end else if (cap[31:29] == 3'b001) begin
                issue <= 1'b1; p_last <= 1'b0; p_kind <= K_TRN; p_n <= {3'd0, cfg_trn}; p_cap <= 1'b0;
                st <= S_XWDATA;
            end else if (cfg_dataph && (cap[31:29] == 3'b010 || cap[31:29] == 3'b100)) begin
                // data phase anyway (sticky overrun detection)
                if (rnw) begin
                    issue <= 1'b1; p_last <= 1'b0; p_kind <= K_IN; p_n <= 5'd31; p_cap <= 1'b0;
                    st <= S_XRPAR;
                end else begin
                    issue <= 1'b1; p_last <= 1'b0; p_kind <= K_TRN; p_n <= {3'd0, cfg_trn}; p_cap <= 1'b0;
                    st <= S_XWDATA;
                end
            end else begin
                issue <= 1'b1; p_last <= 1'b0; p_kind <= K_TRN; p_n <= {3'd0, cfg_trn}; p_cap <= 1'b0;
                st <= S_XFAIL;
            end
        end
        S_XRPAR: if (phy_ready && !issue) begin
            issue <= 1'b1; p_last <= 1'b0; p_kind <= K_IN; p_n <= 5'd0; p_cap <= ok;
            st <= S_XRTRN;
        end
        S_XRTRN: if (phy_ready && !issue) begin
            issue <= 1'b1; p_last <= 1'b0; p_kind <= K_TRN; p_n <= {3'd0, cfg_trn}; p_cap <= 1'b0;
            st <= ok ? S_XRDONE : S_XFAIL;
        end
        S_XRDONE: if (cap_cnt == 33 && res_free) begin
            // data in cap_word, parity in the top bit of cap
            push <= 1'b1; push_w <= cap_word;
            if (cap[31] != ^cap_word) begin
                perr <= 1'b1; xerr <= 1'b1; err <= 1'b1;
                xi <= xi + 1'b1;
                st <= S_XNEXT;
            end else
                st <= S_XIDLE;
        end
        S_XWDATA: if (phy_ready && !issue) begin
            issue <= 1'b1; p_last <= 1'b0; p_kind <= K_OUT; p_n <= 5'd31; p_d <= ok ? wdata : 32'd0; p_cap <= 1'b0;
            st <= S_XWPAR;
        end
        S_XWPAR: if (phy_ready && !issue) begin
            issue <= 1'b1; p_last <= 1'b0; p_kind <= K_OUT; p_n <= 5'd0; p_d <= {31'd0, ok & ^wdata}; p_cap <= 1'b0;
            st <= ok ? S_XIDLE : S_XFAIL;
        end
        S_XIDLE: if (phy_ready && !issue) begin
            if (cfg_idle != 0) begin
                issue <= 1'b1; p_last <= 1'b0; p_kind <= K_OUT; p_n <= cfg_idle - 1'b1; p_d <= 0; p_cap <= 1'b0;
            end
            xi <= xi + 1'b1;
            nok <= nok + 1'b1;
            retries <= 0;
            st <= S_XNEXT;
        end
        S_XFAIL: if (ack == 3'b010 && retries != cfg_retry) begin
            retries <= retries + 1'b1;
            st <= S_XREQ;
        end else if (!rnw || res_free) begin
            // the failed transfer is consumed: a zero word stands for its read data
            if (rnw) begin push <= 1'b1; push_w <= 0; end
            xi   <= xi + 1'b1;
            xerr <= 1'b1;
            err  <= 1'b1;
            st   <= S_XNEXT;
        end
        S_STATUS: if (res_free && phy_quiet && !issue) begin
            push <= 1'b1;
            push_w <= {nok, 10'd0, skip, xerr, perr, ack};
            st <= S_WIDLE;
        end

        // ---------------- Sequences -------------------------------------------------------
        S_SEQ: begin
            if (scan_pre) begin
                // JTAG scan preamble from Run-Test/Idle: Select-DR [Select-IR] Capture Shift
                if (phy_ready && !issue) begin
                    if (!skip) begin
                        issue <= 1'b1; p_last <= 1'b0; p_kind <= K_JTAG; p_cap <= 1'b0; p_t <= 0;
                        p_n <= scan_ir ? 5'd3 : 5'd2;
                        p_d <= scan_ir ? 32'b0011 : 32'b001;
                    end
                    scan_pre <= 1'b0;
                end
            end else if (rem == 0) begin
                st <= (op == OP_JSCAN && !skip) ? S_SCANPOST : S_CAPEND;
            end else if (op == OP_SEQI) begin
                if (phy_ready && !issue) begin
                    rem <= rem - chunk;
                    cap_need <= cap_need + chunk;
                    if (!skip) begin
                        issue <= 1'b1; p_last <= 1'b0; p_kind <= K_IN; p_n <= chunk - 1'b1; p_cap <= 1'b1;
                    end
                end
            end else if (w_valid && phy_ready && !issue) begin
                if (tms_words && !have_tms) begin
                    tmsw <= word; have_tms <= 1'b1;
                end else begin
                    have_tms <= 1'b0;
                    rem <= rem - chunk;
                    if (cap_on) cap_need <= cap_need + chunk;
                    if (!skip) begin
                        issue  <= 1'b1;
                        p_last <= op == OP_JSCAN && rem <= 32;
                        p_n    <= chunk - 1'b1;
                        p_cap  <= cap_on;
                        case (op)
                        OP_SEQO: begin p_kind <= K_OUT; p_d <= word; end
                        OP_JSEQ: begin
                            p_kind <= K_JTAG; p_t <= word;
                            p_d <= tms_words ? tmsw : {32{p8[2]}};
                        end
                        default: begin              // JTAG_SCAN: TMS 1 on the last bit
                            p_kind <= K_JTAG; p_t <= word; p_d <= 32'd0;
                        end
                        endcase
                    end
                end
            end
            // captured words, pushed as they complete
            if (cap_on && !skip && cap_wv && res_free) begin
                push <= 1'b1; push_w <= cap_word; pushed_n <= pushed_n + 1'b1;
            end
        end
        S_SCANPOST: if (phy_ready && !issue) begin
            // Exit1 -> Update -> Run-Test/Idle
            issue <= 1'b1; p_last <= 1'b0; p_kind <= K_JTAG; p_n <= 5'd1; p_d <= 32'b01; p_t <= 0; p_cap <= 1'b0;
            st <= S_CAPEND;
            if (cap_on && cap_wv && res_free) begin
                push <= 1'b1; push_w <= cap_word; pushed_n <= pushed_n + 1'b1;
            end
        end
        S_CAPEND: begin
            if (!cap_on) begin
                if (phy_quiet && !issue) st <= S_FETCH;
            end else if (skip) begin
                if (pushed_n == nwords) st <= S_WIDLE;
                else if (res_free) begin
                    push <= 1'b1; push_w <= 0; pushed_n <= pushed_n + 1'b1;
                end
            end else if (cap_wv && res_free) begin
                push <= 1'b1; push_w <= cap_word; pushed_n <= pushed_n + 1'b1;
            end else if (cap_cnt == cap_need && !cap_wv && phy_quiet && !issue && cap_quiet) begin
                if (pushed_n == nwords) st <= S_WIDLE;
                else if (align_n != 0) begin
                    // partial last word: right align it, one bit per cycle
                    cap_align <= 1'b1;
                    align_n   <= align_n - 1'b1;
                end else if (res_free && !cap_align) begin
                    push <= 1'b1; push_w <= cap;
                    pushed_n <= pushed_n + 1'b1;
                end
            end
        end
        default: st <= S_FETCH;
        endcase

        if (rst || abort) begin
            st <= S_FETCH; err <= 1'b0;
        end
    end
endmodule
