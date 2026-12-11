// Two-channel oscilloscope capture for a dual 8-bit ADC on the shield (AD9288 class, up
// to 100 MS/s): samples on aclk (the ADC clock, ENCODE driven by the FPGA), a circular
// buffer in block RAM with pre-trigger, a trigger on the level of one channel, and a
// continuous min/max stream for the decimated view. Protocol: docs/protocol.md,
// "Capture".
//
// Registers (system clock), 0x30-0x37:
//   0x30 SCOPE_CTL  W: [0] arm a single capture, [1] force the trigger, [2] decimated
//                   stream on (min/max), [3] trigger channel (0 A, 1 B), [4] falling edge
//   0x31 SCOPE_LVL  [7:0] trigger level
//   0x32 SCOPE_PRE  samples kept before the trigger (< 2^DA)
//   0x33 SCOPE_DEC  [15:0] samples per window of the stream (>= 4)
//   0x34 SCOPE_STAT R: [0] armed (capture not complete), [1] read out pending, [31:16]
//                   trigger position in the buffer
// Uplink stream (16-bit words): after a capture, 2^DA samples {B, A} from the oldest kept,
// then the stream words again: per window {max A, min A}, {max B, min B}.
module scope_cap #(
    parameter DA = 12                       // buffer: 2^DA samples of 16 bits
) (
    input  wire         aclk,
    input  wire [7:0]   adc_a,
    input  wire [7:0]   adc_b,
    input  wire         clk,
    input  wire         rst,
    input  wire         wr_stb,
    input  wire [7:0]   wr_addr,
    input  wire [31:0]  wr_data,
    input  wire [7:0]   rd_addr,
    output reg  [31:0]  rd_data,
    // uplink stream
    output wire [15:0]  level,
    input  wire         pop,
    output reg          rvalid = 1'b0,
    output wire [15:0]  rdata,
    output wire         lost                // a stream window dropped (FIFO full)
);
    // --- Configuration (system clock), taken by aclk through synchronisers ----------
    reg        stream = 1'b0, tchan = 1'b0, tfall = 1'b0;
    reg [7:0]  tlvl = 8'h80;
    reg [DA-1:0] pre = 0;
    reg [15:0] dec = 16'd100;
    wire       w = wr_stb && wr_addr[7:3] == 5'b00110;
    reg        arm_t = 1'b0, force_t = 1'b0;
    always @(posedge clk) begin
        if (w) case (wr_addr[2:0])
            3'd0: begin
                if (wr_data[0]) arm_t <= ~arm_t;
                if (wr_data[1]) force_t <= ~force_t;
                stream <= wr_data[2]; tchan <= wr_data[3]; tfall <= wr_data[4];
            end
            3'd1: tlvl <= wr_data[7:0];
            3'd2: pre  <= wr_data[DA-1:0];
            3'd3: dec  <= wr_data[15:0] < 4 ? 16'd4 : wr_data[15:0];
            default: ;
        endcase
        if (rst) stream <= 1'b0;
    end
    wire a_arm, a_force, a_stream;
    wire [1:0] tsel;
    reg  arm_q = 1'b0, force_q = 1'b0;
    sync2 #(2) s_t (.clk(aclk), .d({arm_t, force_t}), .q({a_arm, a_force}));
    sync2 #(3) s_c (.clk(aclk), .d({stream, tchan, tfall}), .q({a_stream, tsel}));

    // --- Capture (aclk) -------------------------------------------------------------
    localparam C_IDLE = 2'd0, C_PRE = 2'd1, C_POST = 2'd2, C_DONE = 2'd3;
    reg  [1:0]    cs = C_IDLE;
    reg  [DA-1:0] wp = 0, tp = 0;
    reg  [DA:0]   cnt = 0;
    reg  [7:0]    pa = 0, pb = 0;           // previous samples
    reg  [15:0]   smp = 0;
    reg           done_t = 1'b0;            // toggles when a capture is complete
    wire          rd_done;                  // read out complete (system clock -> aclk)
    // the samples registered once more (the input registers of the pins are far), the
    // trigger condition registered too: the trigger is one sample later, as is tp
    reg  [7:0]    xa = 0, xb = 0;
    reg           edge_ok = 1'b0;
    wire [7:0]    tc = tsel[1] ? xb : xa, tp_ = tsel[1] ? pb : pa;
    (* no_rw_check *) reg [15:0] buf_m [0:(1 << DA) - 1];
    always @(posedge aclk) begin
        arm_q <= a_arm; force_q <= a_force;
        xa <= adc_a; xb <= adc_b;
        pa <= xa; pb <= xb;
        smp <= {xb, xa};
        edge_ok <= tsel[0] ? (tp_ > tlvl && tc <= tlvl) : (tp_ < tlvl && tc >= tlvl);
        if (cs == C_PRE || cs == C_POST) begin
            buf_m[wp] <= smp;
            wp <= wp + 1'b1;
        end
        case (cs)
        C_IDLE: if (a_arm != arm_q) begin cs <= C_PRE; cnt <= 0; end
        C_PRE: begin
            if (cnt <= pre) cnt <= cnt + 1'b1;
            // the trigger once the pre-trigger samples are in
            if (cnt > pre && (edge_ok || a_force != force_q)) begin
                // the trigger sample is at tp: 2^DA - pre - 1 samples after it
                cs <= C_POST; tp <= wp; cnt <= (1 << DA) - pre - 2;
            end
        end
        C_POST: begin
            if (cnt == 0) begin cs <= C_DONE; done_t <= ~done_t; end
            else cnt <= cnt - 1'b1;
        end
        C_DONE: if (rd_done) cs <= C_IDLE;
        endcase
        if (rst) cs <= C_IDLE;
    end

    // --- Decimated stream: min/max per window -------------------------------------------
    reg  [15:0] wc = 0;
    reg  [7:0]  mna = 8'hFF, mxa = 0, mnb = 8'hFF, mxb = 0;
    reg  [31:0] win_w = 0;
    reg         win_v = 1'b0;
    wire        sf_full;
    always @(posedge aclk) begin
        win_v <= 1'b0;
        if (a_stream) begin
            mna <= wc == 0 ? xa : (xa < mna ? xa : mna);
            mxa <= wc == 0 ? xa : (xa > mxa ? xa : mxa);
            mnb <= wc == 0 ? xb : (xb < mnb ? xb : mnb);
            mxb <= wc == 0 ? xb : (xb > mxb ? xb : mxb);
            if (wc == dec - 1) begin
                wc <= 0;
                win_v <= 1'b1;
                win_w <= {xb > mxb ? xb : mxb, xb < mnb ? xb : mnb,
                          xa > mxa ? xa : mxa, xa < mna ? xa : mna};
            end else wc <= wc + 1'b1;
        end else wc <= 0;
    end
    wire        sf_empty;
    wire [31:0] sf_rd;
    wire [5:0]  sf_level;
    reg         sf_re = 1'b0;
    afifo #(.DW(32), .AW(5), .COUNTS(1)) f_s (.wclk(aclk), .we(win_v), .wd(win_w), .wfull(sf_full),
        .wafull(), .wovf(lost), .rclk(clk), .re(sf_re), .rd(sf_rd), .rempty(sf_empty),
        .rlevel(sf_level), .rfree(), .rflush(1'b0));

    // --- Read out (system clock): the buffer after a capture, else the stream -----------
    // The capture end crosses by a toggle; tp is stable while the capture waits (C_DONE).
    wire          done_s, rd_done_a;
    reg           done_q = 1'b0, pend = 1'b0, rdone_t = 1'b0, rd_done_q = 1'b0;
    reg  [DA-1:0] rp = 0, tp_h = 0;
    reg  [DA:0]   left = 0;
    reg  [15:0]   bq = 0;                   // the word of the stream
    reg  [15:0]   mq = 0;                   // the sample read (block RAM output register)
    reg           from_m = 1'b0;            // rdata is the sample
    sync2 #(1) s_d (.clk(clk), .d(done_t), .q(done_s));
    sync2 #(1) s_r (.clk(aclk), .d(rdone_t), .q(rd_done_a));
    always @(posedge aclk) rd_done_q <= rd_done_a;
    assign rd_done = rd_done_a != rd_done_q;
    // stream: the head window is fetched into sw ahead (afifo: data on the next cycle);
    // two words a window, low half first
    reg  [31:0]   sw = 0;
    reg           sw_v = 1'b0, half = 1'b0, fetch = 1'b0;
    always @(posedge clk) begin
        done_q <= done_s;
        rvalid <= pop;
        sf_re  <= !sw_v && !fetch && !sf_empty && !sf_re;
        fetch  <= sf_re;
        if (fetch) begin sw <= sf_rd; sw_v <= 1'b1; end
        if (done_s != done_q) begin
            pend <= 1'b1; left <= 1 << DA; rp <= tp - pre; tp_h <= tp;
        end
        if (pop) begin
            from_m <= pend;
            if (pend) begin
                rp <= rp + 1'b1; left <= left - 1'b1;
                if (left == 1) begin pend <= 1'b0; rdone_t <= ~rdone_t; end
            end else if (!half) begin
                bq <= sw[15:0]; half <= 1'b1;
            end else begin
                bq <= sw[31:16]; half <= 1'b0; sw_v <= 1'b0;
            end
        end
        if (rst) begin pend <= 1'b0; half <= 1'b0; sw_v <= 1'b0; end
    end
    always @(posedge clk) if (pop && pend) mq <= buf_m[rp];
    assign rdata = from_m ? mq : bq;
    assign level = pend ? left : (sw_v ? (half ? 16'd1 : 16'd2) : 16'd0);

    always @* case (rd_addr[2:0])
        3'd0: rd_data = {27'd0, tfall, tchan, stream, 2'd0};
        3'd1: rd_data = {24'd0, tlvl};
        3'd2: rd_data = pre;
        3'd3: rd_data = {16'd0, dec};
        3'd4: rd_data = {{(16 - DA){1'b0}}, tp_h, 14'd0, pend, arm_t ^ done_s};
        default: rd_data = 32'd0;
    endcase
endmodule
