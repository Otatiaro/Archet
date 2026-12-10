// SWD / JTAG / cJTAG (OScan1) engine, on FPGA_REFCLK (50 MHz); the rest of the
// gateware runs at 25 MHz, the engine meets it through clock-domain FIFOs.
//
// Executes a queue of 32-bit command words (docs/protocol.md, "SWD stream") without
// the MCU: SWD transfers with WAIT retries, parity and block repeats, raw sequences,
// JTAG sequences and scans, OScan1 escapes, target pins, delays and markers. Results
// go to the SWD uplink stream as 32-bit words.
//
// Bit timing: one bit (or OScan1 slot) lasts N = cfg_div system cycles. SWCLK/TCK is
// produced by the DDR output register of its pin, so N = 1 gives 50 MHz: low during
// the first N half-cycles of the bit, high during the last N. The host changes its
// data at the start of the bit (falling edge) and the target samples on the rising
// edge. A target bit is sampled cfg_sdly half-cycles (10 ns) after the start of its
// bit, from the DDR input register of SWDIO (SWD, OScan1) or of TDO (JTAG, its own
// pin): the delay compensates the cable and translator round trip. Between operations
// the clock rests high.
//
// SWD: the target launches a bit on the rising edge that ends the previous bit, so a
// target bit is valid from about the start of its own bit; a delay of the round trip
// plus margin suits every clock divider. JTAG: TDO changes on the falling edge that
// starts the bit, so it is valid from the start of the bit plus the round trip.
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
    output wire        r_we,
    output wire [31:0] r_wd,
    output wire        r_mark,
    input  wire        r_full,
    // pins
    output reg         o_clk0 = 1'b1,  // SWCLK during the first half of the next cycle
    output reg         o_clk1 = 1'b1,  // its second half (one cycle later, see below)
    output reg         o_dio = 1'b0,
    output reg         o_oe = 1'b0,
    output reg         o_tdi = 1'b0,
    input  wire        i_dio0,         // SWDIO sampled at the start of a cycle
    input  wire        i_dio1,         // and at its middle (both seen one cycle later)
    input  wire        i_tdo0,         // TDO sampled at the start of a cycle
    input  wire        i_tdo1,         // and at its middle (both seen one cycle later)
    output reg         pin_we = 1'b0,  // target pins write (PINS command)
    output reg  [3:0]  pin_wd,         // {set IO0, set nRST, IO0, nRST}
    // status
    output wire        idle,
    output reg         err = 1'b0
);
    // ===================================================================================
    // Command word assembler: bytes, little endian.
    // ===================================================================================
    reg  [31:0] word;
    reg  [1:0]  nb = 0;
    reg         rd_pend = 1'b0, w_valid = 1'b0;
    wire        w_take;
    assign c_re = !c_empty && !rd_pend && !abort && !w_valid;
    always @(posedge clk) begin
        rd_pend <= c_re;
        if (w_take) w_valid <= 1'b0;
        if (rd_pend) begin
            word <= {c_rd, word[31:8]};
            nb   <= nb + 1'b1;
            if (nb == 2'd3) w_valid <= 1'b1;
        end
        if (rst || abort) begin
            nb <= 0; w_valid <= 1'b0; rd_pend <= 1'b0;
        end
    end

    // ===================================================================================
    // PHY: one current operation and one pending, written by the sequencer.
    //
    // The sequencer may write the pending operation in the cycle where the current one
    // takes it (rdy), so that operations of one bit follow each other without a gap. A
    // pending operation can be held: it starts only once released (rel_now, rel_l), as
    // soon as the target answer that decides it is sampled, or is dropped by the
    // sequencer. Nothing is written behind a held operation.
    // ===================================================================================
    localparam K_OUT = 3'd0, K_IN = 3'd1, K_TRN = 3'd2, K_ESC = 3'd3, K_JTAG = 3'd4;
    reg        p_valid = 1'b0;
    reg [2:0]  p_kind;
    reg [4:0]  p_n;                     // bits - 1
    reg [31:0] p_d, p_t;
    reg        p_cap, p_last;
    reg        p_hold = 1'b0;           // starts only when released
    reg        p_mark = 1'b0;           // ACK: bit p_mi is the first ACK bit
    reg [4:0]  p_mi;
    reg        p_req = 1'b0;            // SWD request (restarts the idle debt)
    reg        p_idl = 1'b0;            // idle cycles (SWDIO low), counted against the debt
    reg        c_valid = 1'b0;
    reg [2:0]  c_kind;
    reg [4:0]  c_n;                     // bits - 1
    reg [31:0] c_d, c_t;                // SWDIO/TMS data, TDI data
    reg        c_cap, c_last;           // c_last: TMS 1 on the last bit (JTAG scan)
    reg        c_mark = 1'b0;
    reg [4:0]  c_mi;
    reg        c_idl = 1'b0;
    reg        c_req = 1'b0;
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
    wire       load      = !c_valid || op_end;  // the current operation takes the pending one
    reg        rel_l = 1'b0;                    // release of the held operation, latched
    wire       rel_now;                         // release decided by the sample of this cycle
    wire       take      = load && p_valid && (!p_hold || rel_now || rel_l);
    wire       rdy       = !p_valid || (load && !p_hold);  // the sequencer may write p_*
    wire       phy_quiet = !c_valid && !p_valid;

    // Idle debt (ADIv5 B4.1.1, B4.1.4): after an SWD transfer, the probe starts the next
    // request at once or clocks at least 8 idle cycles (SWDIO low) before SWCLK stops, so
    // that the last transaction is clocked through the DP. The debt is set to 8 when a
    // request starts in the PHY and counts down with every idle bit (cfg_idle bits
    // included). When the PHY has nothing to do and the sequencer allows it (fill_en:
    // transfer over, no other transfer of the block to come, no command ready or the
    // command waits for the debt), the PHY clocks an idle bit by itself.
    reg  [3:0] idle_owed = 0;
    wire       idle_bit  = c_valid && c_idl && last_cyc && last_slot;   // an idle bit ends
    wire [3:0] owed_left = idle_owed - (idle_bit && idle_owed != 0);
    wire       fill_en;
    wire       fill      = load && !p_valid && owed_left != 0 && fill_en;

    always @(posedge clk) begin
        if (idle_bit && idle_owed != 0) idle_owed <= idle_owed - 1'b1;
        // (on the first cycle of the request, from registers only: a held request is
        // taken by the sample itself, too late for this path)
        if (c_valid && c_req && cc == 0 && bi == 0) idle_owed <= 4'd8;
        if (cfg_mode != 2'd0) idle_owed <= 0;
        if (load) begin
            bi <= 0; slot <= 0; cc <= 0;
            c_valid <= take || fill;
            if (p_valid) begin
                c_kind <= p_kind; c_n <= p_n; c_d <= p_d; c_t <= p_t; c_cap <= p_cap;
                c_last <= p_last; c_mark <= p_mark; c_mi <= p_mi; c_idl <= p_idl;
                c_req <= p_req;
            end else begin
                // idle bit of the debt (fill); harmless when c stays empty
                c_kind <= K_OUT; c_n <= 5'd0; c_d <= 32'd0; c_cap <= 1'b0;
                c_last <= 1'b0; c_mark <= 1'b0; c_idl <= 1'b1; c_req <= 1'b0;
            end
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
            c_valid <= 1'b0; bi <= 0; slot <= 0; cc <= 0; idle_owed <= 0;
        end
    end

    // Outputs for the next cycle (the IO registers add one cycle to all of them).
    wire [16:0] h0 = {cc, 1'b0}, h1 = {cc, 1'b1};
    wire        esc  = c_kind == K_ESC;
    wire        dbit = c_last ? last_bit : c_d[bi], tbit = c_t[bi];
    wire        starting = c_valid && cc == 0;
    reg         cap_slot = 1'b0;
    reg         cap_mk = 1'b0;          // the capture of cap_slot is the first ACK bit
    // The IO cell takes D_OUT_0 on the next rising edge but D_OUT_1 on the falling
    // edge of the current cycle: the second half goes through one more register.
    reg         ck1 = 1'b1;
    always @(posedge clk) begin
        cap_slot <= 1'b0;
        cap_mk   <= 1'b0;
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
            cap_mk   <= c_cap && c_kind == K_IN && c_mark && bi == c_mi;
        end
        if (rst || abort) begin
            o_oe <= 1'b0; o_clk0 <= 1'b1; ck1 <= 1'b1; cap_slot <= 1'b0; cap_mk <= 1'b0;
        end
    end

    // Capture tokens: bit k set = take the sample k half-cycles after the start of the
    // pin cycle that follows. Tokens keep the parity of cfg_sdly: one capture per cycle.
    // cap_slot is one cycle after the slot start and the outputs one cycle after
    // that, so a token inserted now at cfg_sdly reaches bit 0 or 1 when the samples of
    // the wanted half-cycle are presented.
    //
    // SWD transfers: the first ACK bit carries a mark token (tok_m, in step with tok).
    // Its capture restarts the count; the third ACK bit decides the transfer in the cycle
    // where it is sampled (ack_hit): an OK releases the held data phase at once. Read
    // data then count from 0 and the parity bit (count 32) releases the next request
    // in the same way when it matches the parity of the data (rpar).
    reg  [33:0] tok = 0, tok_m = 0;
    reg  [31:0] cap = 0, cap_word = 0;
    reg  [15:0] cap_cnt = 0;
    reg         cap_wv = 1'b0;
    reg         cap_clr = 1'b0;
    reg         cap_align = 1'b0;       // shift cap right by one (partial last word)
    reg         ack_ph = 1'b0;          // capturing ACK bits 1 and 2
    reg         rd_ph = 1'b0;           // capturing read data and parity
    reg         rpar = 1'b0;            // parity of the read data captured so far
    reg         ack_v = 1'b0, par_v = 1'b0, par_bad = 1'b0;
    reg  [2:0]  ack_q = 0;
    reg         ack_clr = 1'b0, par_clr = 1'b0;
    reg         rnw;
    wire        s0 = jtag4 ? i_tdo0 : i_dio0;
    wire        s1 = jtag4 ? i_tdo1 : i_dio1;
    wire        hit = tok[0] | tok[1];
    wire        hit_m = tok_m[0] | tok_m[1];
    wire        s_now = tok[0] ? s0 : s1;
    wire [31:0] cap_n = {s_now, cap[31:1]};
    // Armed by the capture before (registers), so that the sample itself only goes
    // through two LUTs to the release: ack_arm for the third ACK bit, with ack_okpre
    // when the first two read 1 then 0; par_arm for the parity bit.
    reg         ack_arm = 1'b0, ack_okpre = 1'b0, par_arm = 1'b0;
    wire        ack_hit = hit && ack_arm;
    wire        par_hit = hit && par_arm;
    // the result FIFO must take the data word (see S_XRDONE)
    reg         push = 1'b0, push_mark = 1'b0;
    reg  [31:0] push_w;
    wire        res_free = !r_full && !push;
    wire        s_dio = tok[0] ? i_dio0 : i_dio1;      // SWD only: no TDO multiplexer
    wire        rel1 = p_hold && par_arm && rpar && res_free;              // released by a 1
    wire        rel0 = p_hold && (ack_okpre || (par_arm && !rpar && res_free));   // by a 0
    assign rel_now = hit && (s_dio ? rel1 : rel0);
    always @(posedge clk) begin
        tok    <= (tok >> 2) | (cap_slot ? (34'd1 << cfg_sdly[4:0]) : 34'd0);
        tok_m  <= (tok_m >> 2) | (cap_mk ? (34'd1 << cfg_sdly[4:0]) : 34'd0);
        cap_wv <= 1'b0;
        if (ack_clr) ack_v <= 1'b0;
        if (par_clr) par_v <= 1'b0;
        if (cap_align) cap <= {1'b0, cap[31:1]};
        if (hit) begin
            cap     <= cap_n;
            cap_cnt <= cap_cnt + 1'b1;
            rpar    <= rpar ^ s_now;
            if (cap_cnt[4:0] == 5'd31) begin
                cap_word <= cap_n;
                cap_wv   <= 1'b1;
            end
            ack_arm   <= 1'b0;
            ack_okpre <= 1'b0;
            par_arm   <= 1'b0;
            if (hit_m) begin
                cap_cnt <= 1;
                ack_ph  <= 1'b1;
                rd_ph   <= 1'b0;
            end else if (ack_ph && !ack_arm) begin
                // second ACK bit
                ack_arm   <= 1'b1;
                ack_okpre <= cap[31] && !s_now;
            end else if (ack_hit) begin
                cap_cnt <= 0;
                ack_ph  <= 1'b0;
                ack_v   <= 1'b1;
                ack_q   <= {s_now, cap[31:30]};
                rd_ph   <= ack_okpre && !s_now && rnw;   // ACK 001: OK
                rpar    <= 1'b0;
            end else if (par_hit) begin
                rd_ph   <= 1'b0;
                par_v   <= 1'b1;
                par_bad <= s_now != rpar;
            end else if (rd_ph && cap_cnt[4:0] == 5'd31)
                par_arm <= 1'b1;                    // the next bit is the parity
        end
        if (cap_clr) cap_cnt <= 0;
        if (rst || abort) begin
            tok <= 0; tok_m <= 0; cap_cnt <= 0;
            ack_ph <= 1'b0; rd_ph <= 1'b0; ack_v <= 1'b0; par_v <= 1'b0;
            ack_arm <= 1'b0; ack_okpre <= 1'b0; par_arm <= 1'b0;
        end
    end
    reg  tok_zero = 1'b1;
    always @(posedge clk) tok_zero <= ((tok >> 2) | (cap_slot ? (34'd1 << cfg_sdly[4:0]) : 34'd0)) == 0;
    wire cap_quiet = tok_zero && !cap_slot;

    // ===================================================================================
    // Result words: one 32-bit word per push into the clock-domain FIFO (r_mark: MARK).
    // ===================================================================================
    assign r_we   = push;
    assign r_wd   = push_w;
    assign r_mark = push_mark;

    // ===================================================================================
    // Sequencer
    // ===================================================================================
    localparam [7:0] OP_NOP = 8'h00, OP_XFER = 8'h01, OP_SEQO = 8'h02, OP_SEQI = 8'h03,
                     OP_ESC = 8'h04, OP_JSEQ = 8'h10, OP_JSCAN = 8'h11, OP_PINS = 8'h20,
                     OP_DELAY = 8'h21, OP_MARK = 8'h3F;
    localparam [4:0] S_FETCH = 0, S_WIDLE = 1, S_DELAY = 2, S_ESC = 3,
                     S_XNEXT = 4, S_XREQ = 5, S_XACK = 6, S_XDATA = 7, S_XACKW = 8,
                     S_XRPAR = 9, S_XRTRN = 10, S_XRDONE = 11, S_XWDATA = 12, S_XWPAR = 13,
                     S_XIDLE = 14, S_XFAIL = 15, S_STATUS = 16,
                     S_SEQ = 17, S_SCANPOST = 18, S_CAPEND = 19, S_XRHOLD = 20, S_XFTRN = 21;

    reg [4:0]  st = S_FETCH;
    reg [7:0]  op, p8;
    reg [15:0] n16, xi, nok, rem;
    reg [7:0]  retries;
    reg [2:0]  ack;
    reg        ok, perr, xerr, skip;
    reg [31:0] wdata;                   // write data of the current transfer
    reg        hold_iss, hold_req;      // next operation issued held; it is the request
    reg        xfer_open = 1'b0;        // operations of the current transfer still to issue
    reg        more = 1'b0;             // another transfer of the block follows on the wire
    reg [23:0] dly;
    reg        tms_words, have_tms, cap_on, scan_ir, scan_pre;
    reg [15:0] cap_need, pushed_n;
    reg [4:0]  align_n;

    wire [5:0] chunk = rem >= 16'd32 ? 6'd32 : rem[5:0];
    wire [3:0] req = p8[3:0];           // {A3, A2, RnW, APnDP}
    wire [7:0] req_byte = {1'b1, 1'b0, ^req, req, 1'b1};
    reg  [15:0] nwords = 0;
    always @(posedge clk) nwords <= (cap_need + 16'd31) >> 5;

    // Idle debt: only a transfer that puts a request on the wire may start before the debt
    // is paid; any other command waits for the idle cycles (they are clocked meanwhile).
    wire fetch_ok = idle_owed == 0 || (word[7:0] == OP_XFER && !err && word[31:16] != 0);
    wire cmd_wait = st == S_FETCH && w_valid && !fetch_ok;
    wire queue_empty = !w_valid && !rd_pend && c_empty && nb == 0;
    assign fill_en = cfg_mode == 2'd0 && !xfer_open && !more && (queue_empty || cmd_wait);

    // Write data are taken when the transfer starts (kept in wdata for the retries).
    assign w_take = (st == S_FETCH && w_valid && fetch_ok) ||
                    (st == S_XNEXT && w_valid && !rnw && xi != n16) ||
                    (st == S_SEQ && w_valid && rdy && !scan_pre && rem != 0 && op != OP_SEQI);

    assign idle = st == S_FETCH && !w_valid && phy_quiet && !push && c_empty && idle_owed == 0;

    always @(posedge clk) begin
        push      <= 1'b0;
        push_mark <= 1'b0;
        cap_clr   <= 1'b0;
        cap_align <= 1'b0;
        pin_we    <= 1'b0;
        ack_clr   <= 1'b0;
        par_clr   <= 1'b0;
        if (clear_err) err <= 1'b0;
        // pending operation: taken by the PHY, written below (p_valid <= 1)
        if (take) p_valid <= 1'b0;
        rel_l <= p_valid && p_hold && !take && (rel_l || rel_now);
        // flags of a new pending operation (set below for requests and idle cycles)
        if (rdy) begin p_req <= 1'b0; p_idl <= 1'b0; end

        case (st)
        S_FETCH: if (w_valid && fetch_ok) begin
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

        S_ESC: if (rdy) begin
            if (rem == 0) st <= S_FETCH;
            else begin
                p_valid <= 1'b1; p_hold <= 1'b0; p_mark <= 1'b0; p_last <= 1'b0; p_kind <= K_ESC; p_n <= chunk - 1'b1; p_cap <= 1'b0;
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
            else if (w_valid) begin wdata <= word; st <= S_XREQ; end
        S_XREQ: if (rdy) begin
            p_valid <= 1'b1; p_hold <= 1'b0; p_mark <= 1'b0;
            p_last <= 1'b0; p_kind <= K_OUT; p_n <= 5'd7; p_d <= {24'd0, req_byte}; p_cap <= 1'b0;
            p_req <= 1'b1;
            xfer_open <= 1'b1; more <= 1'b0;
            st <= S_XACK;
        end
        // Turnaround, ACK, then one more cycle that the probe never drives: the first data
        // bit of a read, or the turnaround after the ACK (a write, or a read answered WAIT,
        // FAULT or not at all). A write takes its whole turnaround here.
        S_XACK: if (rdy) begin
            p_valid <= 1'b1; p_hold <= 1'b0; p_mark <= 1'b1; p_mi <= {3'd0, cfg_trn} + 5'd1;
            p_last <= 1'b0; p_kind <= K_IN; p_cap <= 1'b1;
            p_n <= rnw ? {3'd0, cfg_trn} + 5'd4 : {2'd0, cfg_trn, 1'b0} + 5'd4;
            st <= S_XDATA;
        end
        // The data phase, held until the ACK is sampled: released at once by an OK
        // (rel_now), dropped otherwise. Read: 31 data bits and the parity.
        S_XDATA: if (rdy) begin
            p_valid <= 1'b1; p_hold <= 1'b1; p_mark <= 1'b0; p_last <= 1'b0; p_n <= 5'd31;
            if (rnw) begin p_kind <= K_IN; p_cap <= 1'b1; end
            else begin p_kind <= K_OUT; p_cap <= 1'b0; p_d <= wdata; end
            st <= S_XACKW;
        end
        S_XACKW: if (ack_v) begin
            ack_clr <= 1'b1;
            ack <= ack_q;
            ok  <= ack_q == 3'b001;
            if (ack_q == 3'b001) begin
                if (p_valid && p_hold && !take) rel_l <= 1'b1;
                st <= rnw ? S_XRTRN : S_XWPAR;
            end else begin
                p_valid <= 1'b0;                    // drop the data phase
                if (cfg_dataph && (ack_q == 3'b010 || ack_q == 3'b100))
                    st <= rnw ? S_XRPAR : S_XWDATA; // data phase anyway (sticky overrun detection)
                else
                    st <= rnw ? S_XFTRN : S_XFAIL;
            end
        end
        // read after WAIT / FAULT with the data phase: 31 more cycles and the parity
        S_XRPAR: if (rdy) begin
            p_valid <= 1'b1; p_hold <= 1'b0; p_mark <= 1'b0;
            p_last <= 1'b0; p_kind <= K_IN; p_n <= 5'd31; p_cap <= 1'b0;
            st <= S_XRTRN;
        end
        // rest of the turnaround of a failed read
        S_XFTRN: if (cfg_trn == 0) st <= S_XFAIL;
        else if (rdy) begin
            p_valid <= 1'b1; p_hold <= 1'b0; p_mark <= 1'b0;
            p_last <= 1'b0; p_kind <= K_TRN; p_n <= {3'd0, cfg_trn} - 5'd1; p_cap <= 1'b0;
            st <= S_XFAIL;
        end
        S_XRTRN: if (rdy) begin
            p_valid <= 1'b1; p_hold <= 1'b0; p_mark <= 1'b0;
            p_last <= 1'b0; p_kind <= K_TRN; p_n <= {3'd0, cfg_trn}; p_cap <= 1'b0;
            hold_iss <= 1'b0;
            if (ok) begin xfer_open <= 1'b0; more <= xi + 1'b1 != n16; end
            st <= ok ? S_XRHOLD : S_XFAIL;
        end
        // Next transfer of the block: its idle cycles or its request, held until the
        // parity is sampled (released at once when it matches, dropped otherwise).
        S_XRHOLD: if (xi + 1'b1 == n16) st <= S_XRDONE;
        else if (rdy) begin
            p_valid <= 1'b1; p_hold <= 1'b1; p_mark <= 1'b0; p_last <= 1'b0; p_cap <= 1'b0;
            p_kind <= K_OUT;
            if (cfg_idle != 0) begin p_n <= cfg_idle - 1'b1; p_d <= 0; p_idl <= 1'b1; end
            else begin p_n <= 5'd7; p_d <= {24'd0, req_byte}; p_req <= 1'b1; end
            hold_iss <= 1'b1;
            hold_req <= cfg_idle == 0;
            st <= S_XRDONE;
        end
        S_XRDONE: if (par_v && res_free) begin
            // data in cap_word
            par_clr <= 1'b1;
            push <= 1'b1; push_w <= cap_word;
            if (par_bad) begin
                if (hold_iss) p_valid <= 1'b0;      // drop the next transfer
                more <= 1'b0;
                perr <= 1'b1; xerr <= 1'b1; err <= 1'b1;
                xi <= xi + 1'b1;
                st <= S_XNEXT;
            end else if (hold_iss) begin
                if (p_valid && p_hold && !take) rel_l <= 1'b1;
                xi <= xi + 1'b1;
                nok <= nok + 1'b1;
                retries <= 0;
                if (hold_req) begin xfer_open <= 1'b1; more <= 1'b0; end
                st <= hold_req ? S_XACK : S_XNEXT;
            end else
                st <= S_XIDLE;
        end
        // write data phase after WAIT / FAULT (zeros), or the parity after the data
        S_XWDATA: if (rdy) begin
            p_valid <= 1'b1; p_hold <= 1'b0; p_mark <= 1'b0;
            p_last <= 1'b0; p_kind <= K_OUT; p_n <= 5'd31; p_d <= 32'd0; p_cap <= 1'b0;
            st <= S_XWPAR;
        end
        S_XWPAR: if (rdy) begin
            p_valid <= 1'b1; p_hold <= 1'b0; p_mark <= 1'b0;
            p_last <= 1'b0; p_kind <= K_OUT; p_n <= 5'd0; p_d <= {31'd0, ok & ^wdata}; p_cap <= 1'b0;
            if (ok) begin xfer_open <= 1'b0; more <= xi + 1'b1 != n16; end
            st <= ok ? S_XIDLE : S_XFAIL;
        end
        S_XIDLE: if (rdy || cfg_idle == 0) begin
            if (cfg_idle != 0) begin
                p_valid <= 1'b1; p_hold <= 1'b0; p_mark <= 1'b0;
                p_last <= 1'b0; p_kind <= K_OUT; p_n <= cfg_idle - 1'b1; p_d <= 0; p_cap <= 1'b0;
                p_idl <= 1'b1;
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
            xfer_open <= 1'b0; more <= 1'b0;
            st   <= S_XNEXT;
        end
        // (idle cycles may still run: the status does not wait for them)
        S_STATUS: if (res_free && !p_valid && (!c_valid || c_idl)) begin
            push <= 1'b1;
            push_w <= {nok, 10'd0, skip, xerr, perr, ack};
            st <= S_WIDLE;
        end

        // ---------------- Sequences -------------------------------------------------------
        S_SEQ: begin
            if (scan_pre) begin
                // JTAG scan preamble from Run-Test/Idle: Select-DR [Select-IR] Capture Shift
                if (rdy) begin
                    if (!skip) begin
                        p_valid <= 1'b1; p_hold <= 1'b0; p_mark <= 1'b0; p_last <= 1'b0; p_kind <= K_JTAG; p_cap <= 1'b0; p_t <= 0;
                        p_n <= scan_ir ? 5'd3 : 5'd2;
                        p_d <= scan_ir ? 32'b0011 : 32'b001;
                    end
                    scan_pre <= 1'b0;
                end
            end else if (rem == 0) begin
                st <= (op == OP_JSCAN && !skip) ? S_SCANPOST : S_CAPEND;
            end else if (op == OP_SEQI) begin
                if (rdy) begin
                    rem <= rem - chunk;
                    cap_need <= cap_need + chunk;
                    if (!skip) begin
                        p_valid <= 1'b1; p_hold <= 1'b0; p_mark <= 1'b0; p_last <= 1'b0; p_kind <= K_IN; p_n <= chunk - 1'b1; p_cap <= 1'b1;
                    end
                end
            end else if (w_valid && rdy) begin
                if (tms_words && !have_tms) begin
                    p_d <= word; have_tms <= 1'b1;
                end else begin
                    have_tms <= 1'b0;
                    rem <= rem - chunk;
                    if (cap_on) cap_need <= cap_need + chunk;
                    if (!skip) begin
                        p_valid <= 1'b1; p_hold <= 1'b0; p_mark <= 1'b0;
                        p_last <= op == OP_JSCAN && rem <= 32;
                        p_n    <= chunk - 1'b1;
                        p_cap  <= cap_on;
                        case (op)
                        OP_SEQO: begin p_kind <= K_OUT; p_d <= word; end
                        OP_JSEQ: begin
                            p_kind <= K_JTAG; p_t <= word;
                            if (!tms_words) p_d <= {32{p8[2]}};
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
        S_SCANPOST: if (rdy) begin
            // Exit1 -> Update -> Run-Test/Idle
            p_valid <= 1'b1; p_hold <= 1'b0; p_mark <= 1'b0; p_last <= 1'b0; p_kind <= K_JTAG; p_n <= 5'd1; p_d <= 32'b01; p_t <= 0; p_cap <= 1'b0;
            st <= S_CAPEND;
            if (cap_on && cap_wv && res_free) begin
                push <= 1'b1; push_w <= cap_word; pushed_n <= pushed_n + 1'b1;
            end
        end
        S_CAPEND: begin
            if (!cap_on) begin
                if (phy_quiet) st <= S_FETCH;
            end else if (skip) begin
                if (pushed_n == nwords) st <= S_WIDLE;
                else if (res_free) begin
                    push <= 1'b1; push_w <= 0; pushed_n <= pushed_n + 1'b1;
                end
            end else if (cap_wv && res_free) begin
                push <= 1'b1; push_w <= cap_word; pushed_n <= pushed_n + 1'b1;
            end else if (cap_cnt == cap_need && !cap_wv && phy_quiet && cap_quiet) begin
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
            p_valid <= 1'b0; p_hold <= 1'b0; rel_l <= 1'b0; xfer_open <= 1'b0; more <= 1'b0;
        end
    end
endmodule
