// Raw shield IOs (system clock, 25 MHz): event capture with 20 ns timestamps,
// measurement units (edge count, period, high time), rules "on trigger, after a
// delay, action", output drivers and their safe state.
//
// Inputs come from the DDR input registers of the IO cells: a0 sampled at the start
// of a cycle, a1 at its middle, so every edge is timed to a half cycle (20 ns).
// Sources 0-15 are the raw IOs, 16 SYNC_IN, 17 PPS.
//
// Event records (32-bit words in the uplink stream, docs/protocol.md):
//   event:  {0, dt[14:0], levels[15:0]}, dt = 1..32767 half cycles since the
//           previous record
//   timer:  {1, dt[14:0], levels}: no change for dt half cycles (sent before dt can
//           overflow)
//   sync:   {16'h8000, levels}, then t[31:0], then {16'h0, t[47:32]}: absolute time
//           of the record in half cycles. Sent when capture starts and after records
//           were lost (staging FIFO full).
// Several channels changing within one cycle make a single record (levels at the end
// of the cycle, time of the first half that changed).
//
// Local registers (address, 6 bits); configuration registers are write only:
//   0x00 IO_OUT    [15:0] levels, [31:16] output enables (read back)
//   0x01 IO_IN     (read) [15:0] levels, [16] SYNC_IN, [17] PPS
//   0x02 EVT_CFG   [15:0] channel mask, [16] capture enable
//   0x04 + 4k      unit k: CFG [4:0] source, [6:5] counted edges (1 rising, 2 falling,
//                  3 both), [7] enable (0 -> 1 clears the unit); read: COUNT (+1),
//                  PERIOD rising to rising (+2), HIGH rising to falling (+3), in half
//                  cycles
//   0x20 + 4r      rule r: CFG [4:0] source (18 software, 19 previous rule's action),
//                  [6:5] edge, [7] enable (ignored unless the probe is armed), [8] repeat, [13:9] target (0-15 IO,
//                  16 SYNC_OUT, 17 target nRST, 18 target IO0), [15:14] action
//                  (0 low, 1 high, 2 toggle, 3 release), [16] delay in us; DELAY
//                  (+1, 0 to 2^DW - 1 cycles or us; the action comes DELAY + 1 steps
//                  after the trigger); STATUS (+2, read) [7:0] fired, [19:16] missed,
//                  [24] counting, [25] armed
//   0x30 RULE_FIRE (write) software trigger, one bit per rule
module rawio #(
    parameter NM = 4,       // measurement units
    parameter NR = 4,       // rules
    parameter DW = 24,      // rule delay width
    parameter MW = 32       // width of the period and high time measures
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [47:0] now,          // cycles
    input  wire        tick_us,
    input  wire [17:0] a0,           // samples, start of the previous cycle
    input  wire [17:0] a1,           // samples, middle of the previous cycle
    input  wire        safe,         // safe state: outputs and rules off
    input  wire        armed,        // a rule can only be enabled while armed
    // registers
    input  wire        wr_stb,
    input  wire [5:0]  wr_addr,
    input  wire [31:0] wr_data,
    input  wire [5:0]  rd_addr,
    output reg  [31:0] rd_data,
    // outputs
    output reg  [15:0] o_val = 0,
    output reg  [15:0] o_oe = 0,
    output reg         sync_out = 1'b0,
    output reg         t_we = 1'b0,  // target pins from rules: {set IO0, set nRST, IO0, nRST}
    output reg  [3:0]  t_wd,
    // event records
    output reg         e_we = 1'b0,
    output reg  [31:0] e_wd,
    input  wire        e_full,
    input  wire [8:0]  e_level,
    output reg         e_lost = 1'b0
);
    // --- Samples: previous level, two halves -------------------------------------------
    reg  [17:0] p = 0, s0 = 0, s1 = 0;
    always @(posedge clk) begin
        s0 <= a0;
        s1 <= a1;
    end
    wire [17:0] ch0 = p ^ s0, ch1 = s0 ^ s1;
    wire [31:0] th0 = {now[30:0], 1'b0};          // half-cycle time of s0 (low 32 bits)

    // --- Event capture -------------------------------------------------------------------
    // ecnt: half cycles from the last record to the start of this cycle.
    reg  [15:0] mask = 0;
    reg         evt_en = 1'b0, evt_en_q = 1'b0;
    reg  [15:0] ecnt = 0;
    reg  [1:0]  sync_st = 0;
    reg         sync_pend = 1'b0;
    reg  [47:0] t_sync;
    wire        any0 = |(ch0[15:0] & mask), any1 = |(ch1[15:0] & mask);
    always @(posedge clk) begin
        e_we   <= 1'b0;
        e_lost <= 1'b0;
        evt_en_q <= evt_en;
        if (evt_en && !evt_en_q) sync_pend <= 1'b1;
        if (ecnt < 16'hFFF0) ecnt <= ecnt + 2'd2;
        // the previous level follows, except while a sync record is being sent (the
        // change is then seen, a few cycles late, after it)
        if (sync_st == 0) p <= s1;
        if (sync_st != 0) begin
            e_we <= 1'b1;
            e_wd <= sync_st == 2'd2 ? t_sync[31:0] : {16'd0, t_sync[47:32]};
            sync_st <= sync_st - 1'b1;
        end else if (evt_en && sync_pend && e_level < 9'd200) begin
            e_we <= 1'b1;
            e_wd <= {16'h8000, s1[15:0]};
            t_sync <= {now[46:0], 1'b0};
            ecnt <= 16'd2;
            sync_st <= 2'd2;
            sync_pend <= 1'b0;
        end else if (evt_en && !sync_pend && (any0 || any1)) begin
            if (e_full) begin
                e_lost <= 1'b1;
                sync_pend <= 1'b1;
            end else begin
                e_we <= 1'b1;
                e_wd <= {1'b0, ecnt[14:0] + !any0, s1[15:0]};
                ecnt <= any0 ? 16'd2 : 16'd1;
            end
        end else if (evt_en && !sync_pend && ecnt >= 16'd32000) begin
            if (!e_full) begin
                e_we <= 1'b1;
                e_wd <= {1'b1, ecnt[14:0], s1[15:0]};
                ecnt <= 16'd2;
            end
        end
        if (rst) begin sync_st <= 0; sync_pend <= 1'b0; end
    end

    // Edges of a source, {fall1, rise1, fall0, rise0}, are computed where used.

    // --- Measurement units: one subtractor each, the edge time is {now, half} ------------
    wire [32*NM-1:0] m_cnt_v, m_per_v, m_hi_v;
    genvar gu;
    generate for (gu = 0; gu < NM; gu = gu + 1) begin : g_unit
        reg  [7:0]  cfg = 0;
        reg  [31:0] cnt = 0;
        reg  [MW-1:0] per = 0, hi = 0, lr = 0;
        wire        xp = p[cfg[4:0]], x0 = s0[cfg[4:0]], x1 = s1[cfg[4:0]];
        wire [3:0]  e    = {x0 & ~x1, ~x0 & x1, xp & ~x0, ~xp & x0};
        wire        rise = e[0] | e[2];
        wire        fall = e[1] | e[3];
        wire        half = rise ? ~e[0] : ~e[1];
        wire [MW-1:0] te = {th0[MW-1:1], half};
        wire [MW-1:0] d  = te - lr;
        wire [1:0]  n    = ((cfg[5] & e[0]) + (cfg[6] & e[1])) + ((cfg[5] & e[2]) + (cfg[6] & e[3]));
        wire        wcfg = wr_stb && wr_addr == 6'h04 + 4 * gu;
        always @(posedge clk) begin
            if (wcfg) begin
                cfg <= wr_data[7:0];
                if (wr_data[7] && !cfg[7]) begin
                    cnt <= 0; per <= 0; hi <= 0; lr <= th0[MW-1:0];
                end
            end else if (cfg[7]) begin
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
    reg  [NR-1:0] sw_fire = 0, r_act_q = 0;
    wire [NR-1:0] r_act, r_run, r_arm;
    wire [8*NR-1:0]  r_fired_v;
    wire [4*NR-1:0]  r_missed_v;
    // decoded actions, one bit per IO, ORed over the rules
    wire [16*NR-1:0] a_set_v, a_clr_v, a_tog_v, a_rel_v;
    wire [NR-1:0]    s_set_v, s_clr_v, s_tog_v, t_we_v;
    wire [4*NR-1:0]  t_wd_v;
    always @(posedge clk) begin
        sw_fire <= (wr_stb && wr_addr == 6'h30) ? wr_data[NR-1:0] : {NR{1'b0}};
        r_act_q <= r_act;
    end
    genvar gr;
    generate for (gr = 0; gr < NR; gr = gr + 1) begin : g_rule
        reg  [16:0]   cfg = 0;
        reg  [DW-1:0] dly = 0;
        reg  [DW:0]   cnt = 0;              // top bit: borrow, the delay has elapsed
        wire          step = !cfg[16] || tick_us;
        reg  [7:0]    fired = 0;
        reg  [3:0]    missed = 0;
        reg           run = 1'b0, arm = 1'b0, act = 1'b0;
        wire          xp = p[cfg[4:0]], x0 = s0[cfg[4:0]], x1 = s1[cfg[4:0]];
        wire [3:0]    e = {x0 & ~x1, ~x0 & x1, xp & ~x0, ~xp & x0};
        wire          trig = cfg[4:0] == 5'd18 ? sw_fire[gr] :
                             cfg[4:0] == 5'd19 ? r_act_q[(gr + NR - 1) % NR] :
                             (cfg[5] & (e[0] | e[2])) | (cfg[6] & (e[1] | e[3]));
        always @(posedge clk) begin
            act <= 1'b0;
            if (run) begin
                if (cnt[DW]) begin
                    run   <= 1'b0;
                    act   <= 1'b1;
                    fired <= fired + 1'b1;
                    if (!cfg[8]) arm <= 1'b0;
                end else if (step) cnt <= cnt - 1'b1;
                if (arm && trig && missed != 4'hF) missed <= missed + 1'b1;
            end else if (arm && trig) begin
                run <= 1'b1;
                cnt <= {1'b0, dly};
            end
            if (wr_stb && wr_addr == 6'h20 + 4 * gr) begin
                cfg    <= wr_data[16:0];
                arm    <= wr_data[7] && armed;
                run    <= 1'b0;
                fired  <= 0;
                missed <= 0;
            end
            if (wr_stb && wr_addr == 6'h21 + 4 * gr) dly <= wr_data[DW-1:0];
            if (safe || rst) begin arm <= 1'b0; run <= 1'b0; end
        end
        assign r_act[gr] = act;
        assign r_run[gr] = run;
        assign r_arm[gr] = arm;
        assign r_fired_v[8*gr +: 8] = fired;
        assign r_missed_v[4*gr +: 4] = missed;
        // action of this rule, decoded once per firing
        wire [4:0]  tg = cfg[13:9];
        wire [1:0]  op = cfg[15:14];
        wire [15:0] hot = (act && !tg[4]) ? (16'd1 << tg[3:0]) : 16'd0;
        assign a_set_v[16*gr +: 16] = op == 2'd1 ? hot : 16'd0;
        assign a_clr_v[16*gr +: 16] = op == 2'd0 ? hot : 16'd0;
        assign a_tog_v[16*gr +: 16] = op == 2'd2 ? hot : 16'd0;
        assign a_rel_v[16*gr +: 16] = op == 2'd3 ? hot : 16'd0;
        wire        so = act && tg == 5'd16;
        assign s_set_v[gr] = so && op == 2'd1;
        assign s_tog_v[gr] = so && op == 2'd2;
        assign s_clr_v[gr] = so && (op == 2'd0 || op == 2'd3);
        assign t_we_v[gr]  = act && (tg == 5'd17 || tg == 5'd18);
        assign t_wd_v[4*gr +: 4] = tg == 5'd17 ? {2'b01, 1'b0, op == 2'd1} : {2'b10, op == 2'd1, 1'b0};
    end endgenerate

    // --- Outputs: MCU writes, then rule actions ------------------------------------------
    reg [15:0] a_set, a_clr, a_tog, a_rel;
    reg        s_set, s_clr, s_tog;
    reg [3:0]  t_any;
    integer ko;
    always @* begin
        a_set = 0; a_clr = 0; a_tog = 0; a_rel = 0; s_set = 0; s_clr = 0; s_tog = 0; t_any = 0;
        for (ko = 0; ko < NR; ko = ko + 1) begin
            a_set = a_set | a_set_v[16*ko +: 16];
            a_clr = a_clr | a_clr_v[16*ko +: 16];
            a_tog = a_tog | a_tog_v[16*ko +: 16];
            a_rel = a_rel | a_rel_v[16*ko +: 16];
            s_set = s_set | s_set_v[ko];
            s_clr = s_clr | s_clr_v[ko];
            s_tog = s_tog | s_tog_v[ko];
            if (t_we_v[ko]) t_any = t_wd_v[4*ko +: 4];
        end
    end
    always @(posedge clk) begin
        t_we <= |t_we_v;
        t_wd <= t_any;
        if (wr_stb && wr_addr == 6'h00) begin
            o_val <= wr_data[15:0];
            o_oe  <= wr_data[31:16];
        end else begin
            o_val <= ((o_val | a_set) & ~a_clr) ^ a_tog;
            o_oe  <= (o_oe | a_set | a_clr | a_tog) & ~a_rel;
        end
        if (wr_stb && wr_addr == 6'h02) begin
            mask   <= wr_data[15:0];
            evt_en <= wr_data[16];
        end
        sync_out <= ((sync_out | s_set) & ~s_clr) ^ s_tog;
        if (safe || rst) begin o_oe <= 0; sync_out <= 1'b0; evt_en <= 1'b0; end
    end

    // --- Register read (registered): measures and status only ----------------------------
    wire [2:0] ui = rd_addr[4:2] - 3'd1;      // unit index for 0x04..0x1F
    wire [1:0] ri = rd_addr[3:2];             // rule index for 0x20..0x2F
    always @(posedge clk) begin
        rd_data <= 32'd0;
        case (rd_addr)
        6'h00: rd_data <= {o_oe, o_val};
        6'h01: rd_data <= {14'd0, s1};
        6'h02: rd_data <= {15'd0, evt_en, mask};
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
