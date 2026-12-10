// Raw IOs (system clock, 25 MHz): event capture with 20 ns timestamps over 64 sources in
// four banks of 16, measurement units (optional), rules "on trigger, after a delay,
// action", the outputs of the shield, Pmod and handler ports and their safe state.
//
// Inputs come from the DDR input registers of the IO cells: a0 sampled at the start
// of a cycle, a1 at its middle, so every edge is timed to a half cycle (20 ns).
// Source s = 16 x bank + bit (docs/protocol.md):
//   bank 0: shield IO 0-15        bank 1: shield IO 16-31
//   bank 2: Pmod A 0-7, Pmod B 0-7
//   bank 3: SYNC_IN, PPS, HANDLER_IN0, HANDLER_IN1, TGT_NRST_IN, TGT_DETECT_N, FIELD_RX,
//           FIELD_TX, RS485_DE, SHIELD_UART_TX, SHIELD_UART_RX, PMOD_FLT_N, 4 x 0
//
// Event capture writes one staging entry per cycle at most (evt_stage turns entries
// into the 32-bit records of the stream):
//   change: {0, banks changed [3:0], dt[28:0], levels[63:0]}, dt = half cycles since
//           the previous record, to the first half of the cycle that changed (the
//           levels are those at the end of the cycle); no bank changed: a timer, sent
//           before dt can overflow
//   sync:   {2, t[47:0]} then {3, levels[63:0]}: absolute time of the record in half
//           cycles. Sent when capture starts and after records were lost.
//
// Local registers (address, 6 bits):
//   0x00 SHIELD_OUT   levels of the shield IOs 0-31 (R/W)
//   0x01 SHIELD_OE    output enables of the shield IOs 0-31 (R/W)
//   0x02 EVT_CFG      [16] capture enable (R/W)
//   0x03 PMOD_OUT     [7:0] Pmod A levels, [15:8] Pmod B levels, [23:16] A output
//                     enables, [31:24] B output enables (R/W)
//   0x04 + 4k         unit k: CFG [5:0] source, [7:6] counted edges (1 rising, 2 falling,
//                     3 both), [8] enable (0 -> 1 clears the unit); read: COUNT (+1),
//                     PERIOD rising to rising (+2), HIGH rising to falling (+3), in half
//                     cycles
//   0x20 + 4r         rule r: CFG [5:0] source (0-59, 60 software, 61 previous rule's
//                     action), [7:6] edge, [8] enable (ignored unless the probe is armed),
//                     [9] repeat, [15:10] target (0-31 shield IO, 32 SYNC_OUT, 33 target
//                     nRST, 34 target IO0), [17:16] action (0 low, 1 high, 2 toggle,
//                     3 release), [18] delay in us; DELAY (+1, 0 to 2^DW - 1 cycles or us;
//                     the action comes DELAY + 1 steps after the trigger); STATUS (+2,
//                     read) [7:0] fired, [19:16] missed, [24] counting, [25] armed
//   0x30 RULE_FIRE    (write) software trigger, one bit per rule
//   0x31 EVT_MASK_LO  capture mask, sources 0-31 (R/W)
//   0x32 EVT_MASK_HI  capture mask, sources 32-63 (R/W)
//   0x33 IN_LO        (read) levels of sources 0-31
//   0x34 IN_HI        (read) levels of sources 32-63
//   0x35 HANDLER_OUT  [3:0] handler outputs, 1 = optocoupler on (R/W)
//   0x36 PMOD_CTL     [0] PMOD_EN, +3V3_PMOD switch on (R/W), outside the arming
//   0x37 IO_STATUS    (read) [0] PMOD_FLT_N, [1] TGT_DETECT_N, [2] target nRST read back
module rawio #(
    parameter NM = 4,       // measurement units
    parameter NR = 4,       // rules
    parameter DW = 24,      // rule delay width
    parameter MW = 32,      // width of the period and high time measures
    parameter [28:0] TMAX = 29'h1FFF_FFF0   // timer before dt overflows (smaller in a bench)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [47:0] now,          // cycles
    input  wire        tick_us,
    input  wire [63:0] a0,           // samples, start of the previous cycle
    input  wire [63:0] a1,           // samples, middle of the previous cycle
    input  wire        safe,         // safe state: outputs and rules off
    input  wire        armed,        // a rule can only be enabled while armed
    // registers
    input  wire        wr_stb,
    input  wire [5:0]  wr_addr,
    input  wire [31:0] wr_data,
    input  wire [5:0]  rd_addr,
    output reg  [31:0] rd_data,
    // outputs (the top gates every enable with the arming)
    output reg  [31:0] o_val = 0,    // shield
    output reg  [31:0] o_oe = 0,
    output reg  [15:0] pm_val = 0,   // Pmod A (7:0), B (15:8)
    output reg  [15:0] pm_oe = 0,
    output reg         pmod_en = 1'b0,
    output reg  [3:0]  h_out = 0,    // handler
    output reg         sync_out = 1'b0,
    output reg         t_we = 1'b0,  // target pins from rules: {set IO0, set nRST, IO0, nRST}
    output reg  [3:0]  t_wd,
    // event entries (evt_stage)
    output reg         e_we = 1'b0,
    output reg  [98:0] e_wd,
    input  wire        e_full,
    input  wire [8:0]  e_level,
    output reg         e_lost = 1'b0
);
    // --- Samples: previous level, two halves -------------------------------------------
    reg  [63:0] p = 0, s0 = 0, s1 = 0;
    always @(posedge clk) begin
        s0 <= a0;
        s1 <= a1;
    end
    wire [63:0] ch0 = p ^ s0, ch1 = s0 ^ s1;
    wire [31:0] th0 = {now[30:0], 1'b0};          // half-cycle time of s0 (low 32 bits)

    // --- Event capture -------------------------------------------------------------------
    // ecnt: half cycles from the last record to the start of this cycle.
    reg  [63:0] mask = 0;
    reg         evt_en = 1'b0, evt_en_q = 1'b0;
    reg  [28:0] ecnt = 0;
    reg         sync_hold = 1'b0, sync_pend = 1'b0;
    reg  [63:0] lev_sync;
    wire [63:0] mc0 = ch0 & mask, mc1 = ch1 & mask;
    wire [3:0]  b0 = {|mc0[63:48], |mc0[47:32], |mc0[31:16], |mc0[15:0]};
    wire [3:0]  b1 = {|mc1[63:48], |mc1[47:32], |mc1[31:16], |mc1[15:0]};
    wire        any0 = |b0, any1 = |b1;
    wire        spend = sync_pend || (evt_en && !evt_en_q);   // sync due (first one: now)
    always @(posedge clk) begin
        e_we   <= 1'b0;
        e_lost <= 1'b0;
        evt_en_q <= evt_en;
        if (evt_en && !evt_en_q) sync_pend <= 1'b1;
        ecnt <= ecnt + 2'd2;
        // the previous level follows, except while the second entry of a sync is
        // written (a change is then seen, one cycle late, after it)
        if (!sync_hold) p <= s1;
        if (sync_hold) begin
            e_we <= 1'b1;
            e_wd <= {2'd3, 33'd0, lev_sync};
            sync_hold <= 1'b0;
        end else if (evt_en && spend) begin
            if (e_level < 9'd200) begin
                e_we <= 1'b1;
                e_wd <= {2'd2, 49'd0, now[46:0], 1'b0};
                lev_sync <= s1;
                ecnt <= 29'd2;
                sync_hold <= 1'b1;
                sync_pend <= 1'b0;
            end
        end else if (evt_en && (any0 || any1 || ecnt >= TMAX)) begin
            if (e_full) begin
                e_lost <= 1'b1;
                sync_pend <= 1'b1;
            end else if (any0 || any1) begin
                e_we <= 1'b1;
                e_wd <= {2'd0, b0 | b1, ecnt + !any0, s1};
                ecnt <= any0 ? 29'd2 : 29'd1;
            end else begin
                e_we <= 1'b1;
                e_wd <= {2'd0, 4'd0, ecnt, s1};
                ecnt <= 29'd2;
            end
        end
        if (rst) begin sync_hold <= 1'b0; sync_pend <= 1'b0; end
    end

    // --- Measurement units: one subtractor each, the edge time is {now, half} ------------
    wire [32*NM-1:0] m_cnt_v, m_per_v, m_hi_v;
    genvar gu;
    generate for (gu = 0; gu < NM; gu = gu + 1) begin : g_unit
        reg  [8:0]  cfg = 0;
        reg  [31:0] cnt = 0;
        reg  [MW-1:0] per = 0, hi = 0, lr = 0;
        wire        xp = p[cfg[5:0]], x0 = s0[cfg[5:0]], x1 = s1[cfg[5:0]];
        wire [3:0]  e    = {x0 & ~x1, ~x0 & x1, xp & ~x0, ~xp & x0};
        wire        rise = e[0] | e[2];
        wire        fall = e[1] | e[3];
        wire        half = rise ? ~e[0] : ~e[1];
        wire [MW-1:0] te = {th0[MW-1:1], half};
        wire [MW-1:0] d  = te - lr;
        wire [1:0]  n    = ((cfg[6] & e[0]) + (cfg[7] & e[1])) + ((cfg[6] & e[2]) + (cfg[7] & e[3]));
        wire        wcfg = wr_stb && wr_addr == 6'h04 + 4 * gu;
        always @(posedge clk) begin
            if (wcfg) begin
                cfg <= wr_data[8:0];
                if (wr_data[8] && !cfg[8]) begin
                    cnt <= 0; per <= 0; hi <= 0; lr <= th0[MW-1:0];
                end
            end else if (cfg[8]) begin
                cnt <= cnt + n;
                if (rise) begin per <= d; lr <= te; end
                else if (fall) hi <= d;
            end
        end
        assign m_cnt_v[32*gu +: 32] = cnt;
        assign m_per_v[32*gu +: 32] = per;   // zero extended
        assign m_hi_v[32*gu +: 32]  = hi;
    end endgenerate

    // --- Rules ---------------------------------------------------------------------------
    localparam [5:0] SRC_SW = 6'd60, SRC_PREV = 6'd61;
    localparam [5:0] TG_SYNC = 6'd32, TG_NRST = 6'd33, TG_IO0 = 6'd34;
    reg  [NR-1:0] sw_fire = 0, r_act_q = 0;
    wire [NR-1:0] r_act, r_run, r_arm;
    wire [8*NR-1:0]  r_fired_v;
    wire [4*NR-1:0]  r_missed_v;
    // decoded actions, one bit per shield IO, ORed over the rules
    wire [32*NR-1:0] a_set_v, a_clr_v, a_tog_v, a_rel_v;
    wire [NR-1:0]    s_set_v, s_clr_v, s_tog_v, t_we_v;
    wire [4*NR-1:0]  t_wd_v;
    always @(posedge clk) begin
        sw_fire <= (wr_stb && wr_addr == 6'h30) ? wr_data[NR-1:0] : {NR{1'b0}};
        r_act_q <= r_act;
    end
    genvar gr;
    generate for (gr = 0; gr < NR; gr = gr + 1) begin : g_rule
        reg  [18:0]   cfg = 0;
        reg  [DW-1:0] dly = 0;
        wire [DW:0]   cnt;                  // top bit: borrow, the delay has elapsed
        wire          step = !cfg[18] || tick_us;
        reg  [7:0]    fired = 0;
        reg  [3:0]    missed = 0;
        reg           run = 1'b0, arm = 1'b0, act = 1'b0;
        // Target and action decoded when the configuration is written: one-hot shield IO,
        // action and special target flags.
        reg  [31:0]   hot = 0;
        reg           op_set = 1'b0, op_clr = 1'b0, op_tog = 1'b0, op_rel = 1'b0;
        reg           tg_sync = 1'b0, tg_nrst = 1'b0, tg_io0 = 1'b0;
        // Previous level of the source, held by the rule itself (not the capture's, which
        // freezes while a sync record is written); edges are ignored in the cycle after a
        // configuration write, when it still holds the former source.
        reg           xp = 1'b0, wq = 1'b0;
        wire          wcfg = wr_stb && wr_addr == 6'h20 + 4 * gr;
        wire [5:0]    src = cfg[5:0];
        wire          x0 = s0[src], x1 = s1[src];
        wire [3:0]    e = {x0 & ~x1, ~x0 & x1, xp & ~x0, ~xp & x0};
        wire          trig = src == SRC_SW ? sw_fire[gr] :
                             src == SRC_PREV ? r_act_q[(gr + NR - 1) % NR] :
                             !wq && ((cfg[6] & (e[0] | e[2])) | (cfg[7] & (e[1] | e[3])));
        // delay counter: loaded at the trigger, counts down while running (DSP48A1 on XC6S)
        dsp_cnt #(.W(DW + 1), .DOWN(1)) c_dly (.clk(clk), .load(!run && arm && trig), .d({1'b0, dly}),
            .en(run && !cnt[DW] && step), .q(cnt));
        always @(posedge clk) begin
            act <= 1'b0;
            xp  <= x1;
            wq  <= wcfg;
            if (run) begin
                if (cnt[DW]) begin
                    run   <= 1'b0;
                    act   <= 1'b1;
                    fired <= fired + 1'b1;
                    if (!cfg[9]) arm <= 1'b0;
                end
                if (arm && trig && missed != 4'hF) missed <= missed + 1'b1;
            end else if (arm && trig) run <= 1'b1;
            if (wcfg) begin
                cfg     <= wr_data[18:0];
                arm     <= wr_data[8] && armed;
                run     <= 1'b0;
                fired   <= 0;
                missed  <= 0;
                hot     <= wr_data[15] ? 32'd0 : 32'd1 << wr_data[14:10];
                op_set  <= wr_data[17:16] == 2'd1;
                op_clr  <= wr_data[17:16] == 2'd0;
                op_tog  <= wr_data[17:16] == 2'd2;
                op_rel  <= wr_data[17:16] == 2'd3;
                tg_sync <= wr_data[15:10] == TG_SYNC;
                tg_nrst <= wr_data[15:10] == TG_NRST;
                tg_io0  <= wr_data[15:10] == TG_IO0;
            end
            if (wr_stb && wr_addr == 6'h21 + 4 * gr) dly <= wr_data[DW-1:0];
            if (safe || rst) begin arm <= 1'b0; run <= 1'b0; end
        end
        assign r_act[gr] = act;
        assign r_run[gr] = run;
        assign r_arm[gr] = arm;
        assign r_fired_v[8*gr +: 8] = fired;
        assign r_missed_v[4*gr +: 4] = missed;
        // action of this rule, once per firing
        assign a_set_v[32*gr +: 32] = (act && op_set) ? hot : 32'd0;
        assign a_clr_v[32*gr +: 32] = (act && op_clr) ? hot : 32'd0;
        assign a_tog_v[32*gr +: 32] = (act && op_tog) ? hot : 32'd0;
        assign a_rel_v[32*gr +: 32] = (act && op_rel) ? hot : 32'd0;
        assign s_set_v[gr] = act && tg_sync && op_set;
        assign s_tog_v[gr] = act && tg_sync && op_tog;
        assign s_clr_v[gr] = act && tg_sync && (op_clr || op_rel);
        assign t_we_v[gr]  = act && (tg_nrst || tg_io0);
        assign t_wd_v[4*gr +: 4] = tg_nrst ? {2'b01, 1'b0, op_set} : {2'b10, op_set, 1'b0};
    end endgenerate

    // --- Outputs: MCU writes, then rule actions ------------------------------------------
    reg [31:0] a_set, a_clr, a_tog, a_rel;
    reg        s_set, s_clr, s_tog;
    reg [3:0]  t_any;
    integer ko;
    always @* begin
        a_set = 0; a_clr = 0; a_tog = 0; a_rel = 0; s_set = 0; s_clr = 0; s_tog = 0; t_any = 0;
        for (ko = 0; ko < NR; ko = ko + 1) begin
            a_set = a_set | a_set_v[32*ko +: 32];
            a_clr = a_clr | a_clr_v[32*ko +: 32];
            a_tog = a_tog | a_tog_v[32*ko +: 32];
            a_rel = a_rel | a_rel_v[32*ko +: 32];
            s_set = s_set | s_set_v[ko];
            s_clr = s_clr | s_clr_v[ko];
            s_tog = s_tog | s_tog_v[ko];
            if (t_we_v[ko]) t_any = t_wd_v[4*ko +: 4];
        end
    end
    wire wsh_val = wr_stb && wr_addr == 6'h00, wsh_oe = wr_stb && wr_addr == 6'h01;
    always @(posedge clk) begin
        t_we <= |t_we_v;
        t_wd <= t_any;
        o_val <= wsh_val ? wr_data : ((o_val | a_set) & ~a_clr) ^ a_tog;
        o_oe  <= wsh_oe  ? wr_data : (o_oe | a_set | a_clr | a_tog) & ~a_rel;
        if (wr_stb) case (wr_addr)
            6'h02: evt_en <= wr_data[16];
            6'h03: begin pm_val <= wr_data[15:0]; pm_oe <= wr_data[31:16]; end
            6'h31: mask[31:0]  <= wr_data;
            6'h32: mask[63:32] <= wr_data;
            6'h35: h_out <= wr_data[3:0];
            6'h36: pmod_en <= wr_data[0];
            default: ;
        endcase
        sync_out <= ((sync_out | s_set) & ~s_clr) ^ s_tog;
        if (safe || rst) begin
            o_oe <= 0; pm_oe <= 0; h_out <= 0; sync_out <= 1'b0; evt_en <= 1'b0;
        end
        if (rst) pmod_en <= 1'b0;   // the Pmod supply ignores the arming
    end

    // --- Register read (registered) ------------------------------------------------------
    wire [2:0] ui = rd_addr[4:2] - 3'd1;      // unit index for 0x04..0x1F
    wire [1:0] ri = rd_addr[3:2];             // rule index for 0x20..0x2F
    always @(posedge clk) begin
        rd_data <= 32'd0;
        case (rd_addr)
        6'h00: rd_data <= o_val;
        6'h01: rd_data <= o_oe;
        6'h02: rd_data <= {15'd0, evt_en, 16'd0};
        6'h03: rd_data <= {pm_oe, pm_val};
        6'h31: rd_data <= mask[31:0];
        6'h32: rd_data <= mask[63:32];
        6'h33: rd_data <= s1[31:0];
        6'h34: rd_data <= s1[63:32];
        6'h35: rd_data <= {28'd0, h_out};
        6'h36: rd_data <= {31'd0, pmod_en};
        6'h37: rd_data <= {29'd0, s1[52], s1[53], s1[59]};
        default:
            if (rd_addr[5] == 1'b0 && rd_addr[4:2] != 0 && ui < NM) case (rd_addr[1:0])
                2'd1: rd_data <= m_cnt_v[32*ui +: 32];
                2'd2: rd_data <= m_per_v[32*ui +: 32];
                2'd3: rd_data <= m_hi_v[32*ui +: 32];
                default: ;
            endcase else if (rd_addr[5:4] == 2'b10 && ri < NR && rd_addr[1:0] == 2'd2)
                rd_data <= {6'd0, r_arm[ri], r_run[ri], 4'd0, r_missed_v[4*ri +: 4], 8'd0, r_fired_v[8*ri +: 8]};
        endcase
    end
endmodule

// Staging FIFO of the event entries (block RAM) and their expansion into the 32-bit
// records of the events stream (docs/protocol.md), one record per `take`:
//   change entry: a timer first if dt does not fit 13 bits (or no bank changed), then
//   one record per changed bank in ascending order, the first one carrying dt (0 if the
//   timer did), the others 0.
//   sync entries: header {101, 0, t[47:32]}, t[31:0], {levels 31:16, 15:0},
//   {levels 63:48, 47:32}.
module evt_stage #(parameter AW = 8) (
    input  wire          clk,
    input  wire          rst,
    input  wire          we,
    input  wire [98:0]   wd,
    output wire          full,
    output wire [AW:0]   level,
    output reg           rv = 1'b0,     // rec valid
    output reg  [31:0]   rec,
    input  wire          take           // the consumer takes rec this cycle
);
    wire        empty;
    wire [98:0] rd;
    reg         re = 1'b0, rdv = 1'b0;
    sfifo #(.DW(99), .AW(AW)) f (
        .clk(clk), .rst(rst), .we(we), .wd(wd), .full(full), .ovf(),
        .re(re), .rd(rd), .empty(empty), .level(level));
    reg         busy = 1'b0, need_t = 1'b0, first = 1'b0, ph = 1'b0;
    reg  [1:0]  kind;
    reg  [3:0]  pend;
    reg  [28:0] dt;
    reg  [63:0] lev;
    wire [1:0]  lb = pend[0] ? 2'd0 : pend[1] ? 2'd1 : pend[2] ? 2'd2 : 2'd3;
    wire [3:0]  pend_n = pend & ~(4'd1 << lb);
    always @(posedge clk) begin
        re  <= 1'b0;
        rdv <= re;
        if (take) rv <= 1'b0;
        if (rdv) begin
            kind   <= rd[98:97];
            pend   <= rd[96:93];
            dt     <= rd[92:64];
            lev    <= rd[63:0];
            need_t <= rd[92:77] != 0 || rd[96:93] == 0;
            first  <= 1'b1;
            ph     <= 1'b0;
            busy   <= 1'b1;
        end else if (busy && (!rv || take)) begin
            rv <= 1'b1;
            ph <= 1'b1;
            case (kind)
            2'd0: if (need_t) begin
                    rec    <= {3'b100, dt};
                    need_t <= 1'b0;
                    first  <= 1'b0;
                    if (pend == 0) busy <= 1'b0;
                end else begin
                    rec   <= {1'b0, lb, first ? dt[12:0] : 13'd0, lev[16*lb +: 16]};
                    first <= 1'b0;
                    pend  <= pend_n;
                    if (pend_n == 0) busy <= 1'b0;
                end
            2'd2: begin
                    rec <= ph ? lev[31:0] : {3'b101, 13'd0, lev[47:32]};
                    if (ph) busy <= 1'b0;
                end
            default: begin
                    rec <= ph ? lev[63:32] : lev[31:0];
                    if (ph) busy <= 1'b0;
                end
            endcase
        end
        if (!busy && !rdv && !re && !empty) re <= 1'b1;
        if (rst) begin busy <= 1'b0; rv <= 1'b0; re <= 1'b0; rdv <= 1'b0; end
    end
endmodule
