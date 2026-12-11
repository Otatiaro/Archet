// SWO path: DDR sampling of the SWO/TDO pin at 2F (F = 137.5 MHz), deserialiser to
// windows of 4 samples at F/2, then one of three decoders, then a clock-domain FIFO
// to the system clock where the packer builds timestamped records (swo_packer).
//
//   mode 1  UART (NRZ): swo_rx from ../swo (fractional bit period, >= 4 samples/bit)
//   mode 2  Manchester: idle low, start bit 1, data LSB first, a 1 is high then low
//           (polarity bit inverts), stop = line idle for more than 2.5 half bits;
//           half bit >= 6 samples (<= 22.9 Mbit/s)
//   mode 3  run lengths: durations between edges, for the baud rate detection by the
//           firmware (first `runs_max` runs after the mode is entered)
//
// FIFO entry (32 bits): {time[15:0] (Gray, system clock units), type[1:0], data[13:0]}
//   type 0: byte (data[7:0]); 1: run (data[13] = level of the run, data[12:0] =
//   samples, saturated); 2: Manchester packet ended on a partial byte (data[2:0] =
//   bits). The time is the system time counter as seen in the SWO domain when the
//   entry is written (two-flop synchronised Gray code).
module swo_path #(
    parameter FB = 6, parameter CB = 7
) (
    input  wire        clk_s,      // F
    input  wire        clk_r,      // F / 2, aligned on every other rising edge of clk_s
    input  wire        locked,
    input  wire        d_rise,     // D_IN_0 / D_IN_1 of the SWO pin IO cell (clk_s)
    input  wire        d_fall,
    output reg         tdo_q,      // pin sampled on clk_s rising edges (unused by the top:
                                   // TDO has its own pin on the engine clock)
    // system clock
    input  wire        sclk,
    input  wire [1:0]  mode,
    input  wire [CB+FB+1:0] period, // UART bit period in samples, FB fractional bits
    input  wire [11:0] m_t15,      // Manchester: 1.5 half bits, samples
    input  wire [11:0] m_t25,      // 2.5 half bits
    input  wire        m_pol,
    input  wire [7:0]  runs_max,
    input  wire [15:0] tgray,      // system time counter, Gray code
    input  wire        re,
    output wire [31:0] rd,
    output wire        rempty,
    output wire        ovf,        // entries lost (write side), sticky until flush
    input  wire        flush
);
    localparam S = 4, SB = 2, OB = FB + SB, PW = CB + OB, TB = 2 * OB + CB + 3;

    // --- First registers after the IO cell (see ../swo/swo_top.v for the placement) ----
    reg q_rise;
    always @(posedge clk_s) begin
        q_rise <= d_rise;
        tdo_q  <= d_rise;
    end
    wire q_fall, d_fall_lut;
`ifndef ICE40   // the placement constraints below are for the iCE40 only
    reg q_fall_r;
    always @(posedge clk_s) q_fall_r <= d_fall;
    assign q_fall = q_fall_r;
`else
    (* keep, BEL = "X16/Y30/lc0" *) SB_LUT4 #(.LUT_INIT(16'hFF00)) fall_lut (
        .I0(1'b0), .I1(1'b0), .I2(1'b0), .I3(d_fall), .O(d_fall_lut));
    (* keep, BEL = "X16/Y30/lc0" *) SB_DFF fall_ff (.C(clk_s), .D(d_fall_lut), .Q(q_fall));
`endif

    // --- Deserialiser 2 -> 4 (as ../swo/swo_top.v) --------------------------------------
    reg tog_h = 1'b0;
    always @(posedge clk_r) tog_h <= ~tog_h;
    reg tog_s1 = 0, tog_s2 = 0, mid = 0;
    reg [1:0] older;
    reg [3:0] win;
    always @(posedge clk_s) begin
        tog_s1 <= tog_h;
        tog_s2 <= tog_s1;
        mid    <= tog_s1 != tog_s2;
        older  <= {q_fall, q_rise};
        if (mid) win <= {q_fall, q_rise, older};
    end
    reg [3:0] smp;
    always @(posedge clk_r) smp <= win;

    // --- Configuration (static while running, changed with the decoders in reset): the
    // tables are computed in the SWO domain from the period, read across domains ----------
    wire [OB-1:0]     plo;
    wire [2*CB+3:0]   phi;
    wire [SB:0]       sidx;
    wire [TB-1:0]     sent;
    wire              tab_ready;
    swo_rx_cfg #(.S(S), .FB(FB), .CB(CB)) cfg (
        .clk(clk_r), .period(period), .plo(plo), .phi(phi), .sidx(sidx), .sent(sent),
        .ready(tab_ready));
    wire [11:0] t15 = m_t15, t25 = m_t25;
    wire        pol = m_pol;
    wire [7:0]  rmax = runs_max;
    reg  [1:0]  mode_r = 0;
    reg  [2:0]  rst_sync = 3'b111;
    wire [1:0]  mode_q;
    sync2 #(2) s_mode (.clk(clk_r), .d(mode), .q(mode_q));
    always @(posedge clk_r) begin
        mode_r <= mode_q;
        rst_sync <= {rst_sync[1:0], ~locked | (mode_q != mode_r)};
    end
    wire rst = rst_sync[2];

    // --- UART -------------------------------------------------------------------------------
    wire [7:0] u_data;
    wire       u_valid;
    swo_rx #(.S(S), .FB(FB), .CB(CB)) rx (
        .clk(clk_r), .rst(rst || mode_r != 2'd1 || !tab_ready), .smp(smp), .plo(plo), .phi(phi),
        .sidx(sidx), .sent(sent), .data(u_data), .valid(u_valid));

    // --- Edges of the window (shared by Manchester and run lengths) ----------------------
    // e_any: an edge in the window; e_pos: position of the first one; e_lvl: level after
    // it. Registered, with the sample time of the window.
    reg        last = 1'b0;
    reg        e_any = 1'b0, e_lvl;
    reg [1:0]  e_pos;
    wire [4:0] ln = {smp, last};
    always @(posedge clk_r) begin
        last <= smp[3];
        e_any <= ln[1] != ln[0] || ln[2] != ln[1] || ln[3] != ln[2] || ln[4] != ln[3];
        if (ln[1] != ln[0])      begin e_pos <= 2'd0; e_lvl <= ln[1]; end
        else if (ln[2] != ln[1]) begin e_pos <= 2'd1; e_lvl <= ln[2]; end
        else if (ln[3] != ln[2]) begin e_pos <= 2'd2; e_lvl <= ln[3]; end
        else                     begin e_pos <= 2'd3; e_lvl <= ln[4]; end
    end

    // --- Manchester ------------------------------------------------------------------------
    // No subtraction in the loop: `since` counts the samples from the last mid-bit edge to
    // the start of the current window, an edge at position p is since + p samples after
    // it, compared with thresholds precomputed for each p.
    localparam M_IDLE = 2'd0, M_SYNC = 2'd1, M_DATA = 2'd2;
    reg [1:0]  m_st = M_IDLE;
    reg [11:0] since = 0;
    reg [11:0] thr0, thr1, thr2, thr3, tout;
    always @(posedge clk_r) begin
        thr0 <= t15;
        thr1 <= t15 - 12'd1;
        thr2 <= t15 - 12'd2;
        thr3 <= t15 - 12'd3;
        tout <= t25 - 12'd4;
    end
    reg [2:0]  m_n;
    reg [7:0]  m_sh;
    reg        m_valid = 1'b0, m_err = 1'b0;
    reg [7:0]  m_byte;
    reg [2:0]  m_bits;
    wire [11:0] thr = e_pos == 2'd0 ? thr0 : e_pos == 2'd1 ? thr1 : e_pos == 2'd2 ? thr2 : thr3;
    wire        m_mid = e_any && since >= thr;
    wire        mbit = ~(e_lvl ^ pol);                        // falling mid-bit edge = 1
    always @(posedge clk_r) begin
        m_valid <= 1'b0;
        m_err   <= 1'b0;
        since   <= since[11] ? since : since + 12'd4;
        case (m_st)
        M_IDLE: if (e_any && (e_lvl ^ pol)) m_st <= M_SYNC;      // start of the start bit
        M_SYNC: if (e_any) begin                                   // its mid-bit edge
            since <= 12'd4 - e_pos; m_n <= 0; m_st <= M_DATA;
        end
        default: begin
            if (m_mid) begin
                since  <= 12'd4 - e_pos;
                m_sh   <= {mbit, m_sh[7:1]};
                m_n    <= m_n + 1'b1;
                if (m_n == 3'd7) begin
                    m_valid <= 1'b1;
                    m_byte  <= {mbit, m_sh[7:1]};
                end
            end else if (!e_any && since > tout) begin
                m_st <= M_IDLE;
                if (m_n != 0) begin m_err <= 1'b1; m_bits <= m_n; end
            end
        end
        endcase
        if (rst || mode_r != 2'd2) m_st <= M_IDLE;
    end

    // --- Run lengths: same counting, the run is rcnt + p --------------------------------------
    reg [12:0] rcnt = 0;
    reg [7:0]  r_n = 0;
    reg        r_valid = 1'b0, r_first = 1'b1;
    reg [13:0] r_data;
    always @(posedge clk_r) begin
        r_valid <= 1'b0;
        rcnt    <= rcnt[12] ? rcnt : rcnt + 13'd4;
        if (e_any) begin
            rcnt    <= 13'd4 - e_pos;
            r_first <= 1'b0;
            if (!r_first && r_n != rmax) begin
                r_valid <= 1'b1;
                r_n     <= r_n + 1'b1;
                r_data  <= {~e_lvl, rcnt[12] ? 13'h1FFF : rcnt + e_pos};
            end
        end
        if (rst || mode_r != 2'd3) begin r_n <= 0; r_first <= 1'b1; end
    end

    // --- Clock-domain FIFO --------------------------------------------------------------------
    wire [15:0] tg;
    sync2 #(16) s_t (.clk(clk_r), .d(tgray), .q(tg));
    reg        we = 1'b0;
    reg [31:0] wd;
    always @(posedge clk_r) begin
        we <= 1'b0;
        case (mode_r)
        2'd1: if (u_valid) begin we <= 1'b1; wd <= {tg, 2'd0, 6'd0, u_data}; end
        2'd2: if (m_valid) begin we <= 1'b1; wd <= {tg, 2'd0, 6'd0, m_byte}; end
              else if (m_err) begin we <= 1'b1; wd <= {tg, 2'd2, 11'd0, m_bits}; end
        2'd3: if (r_valid) begin we <= 1'b1; wd <= {tg, 2'd1, r_data}; end
        default: ;
        endcase
    end
    wire wovf;
    afifo #(.DW(32), .AW(8), .COUNTS(0)) fifo (
        .wclk(clk_r), .we(we), .wd(wd), .wfull(), .wovf(wovf),
        .rclk(sclk), .re(re), .rd(rd), .rempty(rempty), .rlevel(), .rfree(), .rflush(flush));
    sync2 #(1) s_ovf (.clk(sclk), .d(wovf), .q(ovf));
endmodule

// SWO packer (system clock): records of the SWO uplink stream, in a reserved-write
// SPRAM FIFO. Record = 2 header words then payload:
//   w0 = time[15:0], w1 = {type[1:0], n - 1 [4:0], time[24:16]}
//   type 0: n bytes, 2 per word, little endian, odd n padded with 0
//   type 1: n run words {level, samples[12:0]}
//   type 2: Manchester packet ended on a partial byte, n - 1 = bits (no payload)
//   type 3: entries lost before this record (no payload)
// time = system time (40 ns) of the first entry, 25 bits; the record closes after
// 32 entries, on a type change, or after `gap` cycles without entry.
module swo_packer (
    input  wire        clk,
    input  wire        rst,
    input  wire [31:0] now,          // system time counter (low bits)
    input  wire [7:0]  gap,
    // CDC FIFO
    output wire        re,
    input  wire [31:0] rd,
    input  wire        rempty,
    // SPRAM FIFO, write side
    output reg         we = 1'b0,
    output reg         wslot_we = 1'b0,
    output reg  [1:0]  wslot,
    output reg  [15:0] wd,
    input  wire        wready,
    output reg         wreserve = 1'b0,
    output reg         wcommit = 1'b0,
    input  wire [15:0] wfree,
    output reg         lost = 1'b0      // pulse: entries dropped
);
    localparam P_IDLE = 3'd0, P_GET = 3'd1, P_ADD = 3'd2, P_HDR0 = 3'd3, P_HDR1 = 3'd4,
               P_OPEN = 3'd5, P_PAD = 3'd6;
    reg [2:0]  st = P_IDLE;
    reg        open = 1'b0, ovf_pend = 1'b0, after_close = 1'b0;
    reg [1:0]  typ;
    reg [5:0]  n;
    reg [24:0] t0;
    reg [7:0]  lo;
    reg [7:0]  idle_cnt = 0;
    reg [31:0] e;
    reg        e_valid = 1'b0;
    wire [15:0] eg = e[31:16];
    reg  [15:0] eb;
    integer i;
    always @* begin
        eb[15] = eg[15];
        for (i = 14; i >= 0; i = i - 1) eb[i] = eb[i+1] ^ eg[i];
    end
    // full time of the entry: now minus its age modulo 2^16, that is eb with the upper
    // bits of now, less one when the low bits of now have wrapped since eb
    wire [24:0] te = {now[24:16] - (now[15:0] < eb), eb};

    reg rd_pend = 1'b0;
    assign re = st == P_IDLE && !rempty && !e_valid && !rd_pend;
    // pending write: completes when wready
    wire wbusy = (we || wslot_we) && !wready;

    always @(posedge clk) begin
        rd_pend  <= re;
        lost     <= 1'b0;
        wreserve <= 1'b0;
        if (rd_pend) begin e <= rd; e_valid <= 1'b1; end
        if (!wbusy) begin
            we <= 1'b0; wslot_we <= 1'b0; wcommit <= 1'b0;
        end
        if (!e_valid && !rd_pend && open && idle_cnt != 8'hFF) idle_cnt <= idle_cnt + 1'b1;

        if (!wbusy && !wreserve) case (st)
        P_IDLE: begin
            if (e_valid) begin
                idle_cnt <= 0;
                if (open && (e[15:14] != typ || n == 6'd32)) begin
                    after_close <= 1'b0;
                    st <= (typ == 2'd0 && n[0]) ? P_PAD : P_HDR0;
                end else if (!open) begin
                    if (wfree < 16'd40) begin
                        e_valid <= 1'b0; ovf_pend <= 1'b1; lost <= 1'b1;
                    end else if (ovf_pend) begin
                        // record of type 3 first
                        wreserve <= 1'b1; typ <= 2'd3; n <= 6'd1; t0 <= te; open <= 1'b1;
                        ovf_pend <= 1'b0;
                        st <= P_HDR0;
                    end else begin
                        wreserve <= 1'b1; typ <= e[15:14]; n <= 0; t0 <= te; open <= 1'b1;
                        st <= P_ADD;
                    end
                end else st <= P_ADD;
            end else if (open && idle_cnt >= gap) begin
                st <= (typ == 2'd0 && n[0]) ? P_PAD : P_HDR0;
            end
        end
        P_ADD: begin
            e_valid <= 1'b0;
            n <= n + 1'b1;
            case (typ)
            2'd0: if (!n[0]) lo <= e[7:0];
                  else begin we <= 1'b1; wd <= {e[7:0], lo}; end
            2'd1: begin we <= 1'b1; wd <= {2'b00, e[13:0]}; end
            default: n <= {3'd0, e[2:0]};               // type 2: bits in n - 1
            endcase
            st <= (e[15:14] == 2'd2) ? P_HDR0 : P_IDLE;
            if (e[15:14] == 2'd2) n <= {3'd0, e[2:0]} + 1'b1;
        end
        P_PAD: begin
            we <= 1'b1; wd <= {8'h00, lo};
            st <= P_HDR0;
        end
        P_HDR0: begin
            wslot_we <= 1'b1; wslot <= 2'd0; wd <= t0[15:0];
            st <= P_HDR1;
        end
        P_HDR1: begin
            wslot_we <= 1'b1; wslot <= 2'd1; wd <= {typ, n[4:0] - 1'b1, t0[24:16]};
            wcommit  <= 1'b1;
            open <= 1'b0;
            st <= P_IDLE;
        end
        default: st <= P_IDLE;
        endcase
        if (rst) begin
            st <= P_IDLE; open <= 1'b0; e_valid <= 1'b0; we <= 1'b0; wslot_we <= 1'b0;
            wcommit <= 1'b0; ovf_pend <= 1'b0;
        end
    end
endmodule
