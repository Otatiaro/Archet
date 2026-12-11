// Logic analyser on the shield IOs: NCH channels (<= 16) sampled on sclk (137.5 MHz in
// the gateware: 137.5 MS/s), coded by changes into 32-bit records, a circular buffer of
// records in block RAM with pre-trigger, a trigger on a pattern or on an edge. Protocol:
// docs/protocol.md, "Capture".
//
// Record: [31:30] type (0 change, 1 timer: no change for 2^14 samples, 2 trigger),
// [29:16] samples since the previous record, [15:0] levels after the change.
//
// Registers (system clock), 0x38-0x3F:
//   0x38 LA_CTL   W: [0] arm, [1] force the trigger
//   0x39 LA_MASK  [15:0] channels of the pattern; 0x3A LA_VAL [15:0] pattern
//   0x3B LA_EDGE  [15:0] channels whose every edge triggers
//   0x3C LA_PRE   records kept before the trigger (< 2^DA)
//   0x3D LA_STAT  R: [0] armed (capture not complete), [1] read out pending
// Uplink stream (16-bit words): after a capture, 2^DA records from the oldest kept, low
// half first.
module la_cap #(
    parameter NCH = 16,
    parameter DA = 11                       // buffer: 2^DA records
) (
    input  wire           sclk,
    input  wire [NCH-1:0] smp,              // samples (input registers of the pins)
    input  wire           clk,
    input  wire           rst,
    input  wire           wr_stb,
    input  wire [7:0]     wr_addr,
    input  wire [31:0]    wr_data,
    input  wire [7:0]     rd_addr,
    output reg  [31:0]    rd_data,
    output wire [15:0]    level,
    input  wire           pop,
    output reg            rvalid = 1'b0,
    output wire [15:0]    rdata
);
    // --- Configuration --------------------------------------------------------------------
    reg  [15:0]  mask = 0, val = 0, edges = 0;
    reg  [DA-1:0] pre = 0;
    reg          arm_t = 1'b0, force_t = 1'b0;
    wire         w = wr_stb && wr_addr[7:3] == 5'b00111;
    always @(posedge clk) if (w) case (wr_addr[2:0])
        3'd0: begin if (wr_data[0]) arm_t <= ~arm_t; if (wr_data[1]) force_t <= ~force_t; end
        3'd1: mask  <= wr_data[15:0];
        3'd2: val   <= wr_data[15:0];
        3'd3: edges <= wr_data[15:0];
        3'd4: pre   <= wr_data[DA-1:0];
        default: ;
    endcase
    wire s_arm, s_force;
    reg  arm_q = 1'b0, force_q = 1'b0;
    sync2 #(2) s_t (.clk(sclk), .d({arm_t, force_t}), .q({s_arm, s_force}));

    // --- Records (sclk) ---------------------------------------------------------------------
    // A record on each change, after 2^14 samples without one (timer), and on the trigger
    // (once the pre-trigger records are in: the trigger record, even without a change).
    localparam C_IDLE = 2'd0, C_PRE = 2'd1, C_POST = 2'd2, C_DONE = 2'd3;
    reg  [1:0]    cs = C_IDLE;
    reg  [DA:0]   cnt = 0;
    reg  [15:0]  cur = 0, prev = 0;
    reg  [13:0]  dt = 0;
    reg          rec_v = 1'b0;
    reg  [31:0]  rec = 0;
    reg          trig = 1'b0, fired = 1'b0;     // trigger condition of `cur`; trigger recorded
    // the pre-trigger count compared a cycle ahead (cnt only grows before the trigger:
    // the late comparison is on the safe side)
    reg          pre_ok = 1'b0;
    always @(posedge sclk) pre_ok <= cs == C_PRE && cnt > pre;
    wire         t_rec = trig && cs == C_PRE && pre_ok && !fired;
    reg  [15:0]  s0 = 0;                        // the samples, registered once more
    always @(posedge sclk) begin
        arm_q <= s_arm; force_q <= s_force;
        s0   <= smp;
        cur  <= s0;
        prev <= cur;
        trig <= (mask != 0 && (s0 & mask) == (val & mask)) || ((s0 ^ cur) & edges) != 0 ||
                s_force != force_q;
        rec_v <= 1'b0;
        if (cur != prev || dt == 14'h3FFF || t_rec) begin
            rec_v <= 1'b1;
            rec   <= {t_rec ? 2'd2 : cur != prev ? 2'd0 : 2'd1, dt, cur};
            dt    <= 0;
        end else dt <= dt + 1'b1;
        if (t_rec) fired <= 1'b1;
        if (cs == C_IDLE) fired <= 1'b0;
    end

    // --- Buffer (sclk) ----------------------------------------------------------------------
    reg  [DA-1:0] wp = 0, tp = 0;
    reg           done_t = 1'b0;
    wire          rd_done;
    (* no_rw_check *) reg [31:0] buf_m [0:(1 << DA) - 1];
    wire          wr_rec = (cs == C_PRE || cs == C_POST) && rec_v;
    always @(posedge sclk) begin
        if (wr_rec) begin
            buf_m[wp] <= rec;
            wp <= wp + 1'b1;
        end
        case (cs)
        C_IDLE: if (s_arm != arm_q) begin cs <= C_PRE; cnt <= 0; end
        C_PRE: begin
            if (wr_rec && cnt <= pre) cnt <= cnt + 1'b1;
            if (wr_rec && rec[31:30] == 2'd2) begin cs <= C_POST; tp <= wp; cnt <= (1 << DA) - pre - 2; end
        end
        C_POST: if (wr_rec) begin
            if (cnt == 0) begin cs <= C_DONE; done_t <= ~done_t; end
            else cnt <= cnt - 1'b1;
        end
        C_DONE: if (rd_done) cs <= C_IDLE;
        endcase
        if (rst) cs <= C_IDLE;
    end

    // --- Read out (system clock) -----------------------------------------------------------
    wire          done_s, rd_done_a;
    reg           done_q = 1'b0, pend = 1'b0, half = 1'b0, rdone_t = 1'b0, rd_done_q = 1'b0;
    reg  [DA-1:0] rp = 0;
    reg  [DA+1:0] left = 0;                 // words
    reg  [31:0]   rq = 0;                   // the record read (block RAM output register)
    reg           hi = 1'b0;                // rdata shows its high half
    sync2 #(1) s_d (.clk(clk), .d(done_t), .q(done_s));
    sync2 #(1) s_r (.clk(sclk), .d(rdone_t), .q(rd_done_a));
    always @(posedge sclk) rd_done_q <= rd_done_a;
    assign rd_done = rd_done_a != rd_done_q;
    always @(posedge clk) begin
        done_q <= done_s;
        rvalid <= pop;
        if (done_s != done_q) begin
            pend <= 1'b1; left <= 2 << DA; rp <= tp - pre; half <= 1'b0;
        end
        if (pop && pend) begin
            if (!half) begin rq <= buf_m[rp]; rp <= rp + 1'b1; end
            hi   <= half;
            half <= ~half;
            left <= left - 1'b1;
            if (left == 1) begin pend <= 1'b0; rdone_t <= ~rdone_t; end
        end
        if (rst) pend <= 1'b0;
    end
    assign rdata = hi ? rq[31:16] : rq[15:0];
    assign level = pend ? left : 16'd0;

    always @* case (rd_addr[2:0])
        3'd1: rd_data = {16'd0, mask};
        3'd2: rd_data = {16'd0, val};
        3'd3: rd_data = {16'd0, edges};
        3'd4: rd_data = pre;
        3'd5: rd_data = {30'd0, pend, arm_t ^ done_s};
        default: rd_data = 32'd0;
    endcase
endmodule
