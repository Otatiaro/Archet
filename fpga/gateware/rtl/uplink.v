// Uplink block former (system clock): picks a stream, copies up to 256 words of it
// into one of two block buffers, writes the 16-byte header, hands the block to the
// QSPI side and raises IRQ while a block is ready.
//
// Block layout (little endian 16-bit words; protocol in docs/protocol.md):
//   w0  0xA5 | stream << 8
//   w1  payload length in bytes (even, 2..512)
//   w2  sequence number of the stream (low byte) | flags << 8
//   w3  info_a (SWD command FIFO free bytes)
//   w4..w6  fill levels of streams 0..2 (words)
//   w7  info_b (UART TX FIFO free bytes)
//   w8..w263  payload
//
// A stream is due when it holds a full payload (256 words), or when it held data
// across two periods of `timeout_us` (it waited between 1 and 2 timeouts), or after a
// flush. Priority among
// due streams: 1 (SWO), 2 (events), 0 (SWD), 3 (UART), 4 (captures, NS = 5); full
// payloads first.
module uplink #(
    parameter NS = 4
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          tick_us,
    input  wire [15:0]   timeout_us,
    input  wire [16*NS-1:0] level,
    output reg  [NS-1:0] pop = 0,
    input  wire [NS-1:0] rvalid,
    input  wire [16*NS-1:0] rdata,
    input  wire [NS-1:0] flush,
    input  wire [7:0]    flags,
    input  wire [15:0]   info_a,
    input  wire [15:0]   info_b,
    output reg           bb_we = 1'b0,
    output reg  [9:0]    bb_waddr,
    output reg  [15:0]   bb_wd,
    output reg  [1:0]    blk_wgray = 2'b00,
    input  wire [1:0]    blk_rgray_s,
    output wire          irq
);
    localparam IDLE = 2'd0, FILL = 2'd1, HDR = 2'd2, DONE = 2'd3;

    function [15:0] lv(input [16*NS-1:0] v, input integer i);
        lv = v[16*i +: 16];
    endfunction

    // --- Block counts ---------------------------------------------------------------
    reg  [1:0] wbin = 2'b00;
    wire [1:0] rbin = {blk_rgray_s[1], blk_rgray_s[1] ^ blk_rgray_s[0]};
    wire [1:0] used = wbin - rbin;
    assign irq = used != 0;

    // --- Due streams (registered) ---------------------------------------------------
    reg [NS-1:0] full = 0, due = 0, fl = 0;
    reg [2*NS-1:0]  age = 0;                 // timeout periods seen while holding data, saturating at 2
    reg [9:0]       tcnt = 0;                // shared timeout period, microseconds
    wire            tper = tick_us && tcnt == 0;
    reg [8*NS-1:0]  seq = 0;
    integer i;

    reg [1:0]  st = IDLE;
    reg [2:0]  sel;
    reg [8:0]  len, npop, nrcv;
    reg [2:0]  h;

    always @(posedge clk) begin
        for (i = 0; i < NS; i = i + 1) begin
            full[i] <= lv(level, i) >> 8 != 0;
            due[i]  <= lv(level, i) != 0 && (age[2*i +: 2] == 2'd2 || fl[i]);
            if (lv(level, i) == 0)
                age[2*i +: 2] <= 0;
            else if (tper && age[2*i +: 2] != 2'd2)
                age[2*i +: 2] <= age[2*i +: 2] + 1'b1;
            if (flush[i]) fl[i] <= 1'b1;
        end
        if (tick_us) tcnt <= tcnt == 0 ? timeout_us[9:0] - 1'b1 : tcnt - 1'b1;
        if (st == DONE) begin
            age[2*sel +: 2] <= 0;
            // The flush holds until the stream has been drained (levels are exact
            // here: the last pop is 8 cycles old).
            if (!flush[sel] && lv(level, sel) == 0) fl[sel] <= 1'b0;
        end
        if (rst) begin
            fl <= 0;
        end
    end

    // Selection: full first, then due, in priority order 1, 2, 0, 3, 4.
    wire [4:0] full5 = full, due5 = due;    // NS = 4: stream 4 never there
    reg       pick_ok;
    reg [2:0] pick;
    always @* begin
        pick_ok = 1'b1;
        if      (full5[1]) pick = 3'd1;
        else if (full5[2]) pick = 3'd2;
        else if (full5[0]) pick = 3'd0;
        else if (full5[3]) pick = 3'd3;
        else if (full5[4]) pick = 3'd4;
        else if (due5[1])  pick = 3'd1;
        else if (due5[2])  pick = 3'd2;
        else if (due5[0])  pick = 3'd0;
        else if (due5[3])  pick = 3'd3;
        else if (due5[4])  pick = 3'd4;
        else begin pick = 3'd0; pick_ok = 1'b0; end
    end

    reg [15:0] lsel;
    always @* lsel = lv(level, pick);

    wire [15:0] rsel = lv(rdata, sel);
    reg  [15:0] hw;
    always @* case (h)
        3'd0: hw = {5'd0, sel, 8'hA5};
        3'd1: hw = {6'd0, len, 1'b0};
        3'd2: hw = {flags, seq[8*sel +: 8]};
        3'd3: hw = info_a;
        3'd4: hw = lv(level, 0);
        3'd5: hw = lv(level, 1);
        3'd6: hw = lv(level, 2);
        default: hw = info_b;
    endcase

    always @(posedge clk) begin
        pop   <= 0;
        bb_we <= 1'b0;
        case (st)
        IDLE: if (!rst && used != 2'd2 && pick_ok) begin
            sel  <= pick;
            len  <= lsel >> 8 != 0 ? 9'd256 : lsel[8:0];
            npop <= 0;
            nrcv <= 0;
            st   <= FILL;
        end
        FILL: begin
            if (npop != len) begin
                pop[sel] <= 1'b1;
                npop     <= npop + 1'b1;
            end
            if (rvalid[sel]) begin
                bb_we    <= 1'b1;
                bb_waddr <= {wbin[0], nrcv + 9'd8};
                bb_wd    <= rsel;
                nrcv     <= nrcv + 1'b1;
                if (nrcv + 1'b1 == len) begin
                    st <= HDR;
                    h  <= 0;
                end
            end
        end
        HDR: begin
            bb_we    <= 1'b1;
            bb_waddr <= {wbin[0], 6'd0, h};
            bb_wd    <= hw;
            h        <= h + 1'b1;
            if (h == 3'd7) st <= DONE;
        end
        DONE: begin
            wbin      <= wbin + 1'b1;
            blk_wgray <= (wbin + 1'b1) ^ ((wbin + 1'b1) >> 1);
            seq[8*sel +: 8] <= seq[8*sel +: 8] + 1'b1;
            st        <= IDLE;
        end
        endcase
    end
endmodule

// Block buffers: 2 x 1024 bytes, written as 16-bit words by the system clock, read
// as bytes by the QSPI clock (byte address = word address * 2 + lane).
module block_buf (
    input  wire        wclk,
    input  wire        we,
    input  wire [9:0]  waddr,
    input  wire [15:0] wd,
    input  wire        rclk,
    input  wire [10:0] raddr,
    output wire [7:0]  rd
);
    reg [15:0] mem [0:1023];
    reg [15:0] q;
    reg        lane;
    always @(posedge wclk) if (we) mem[waddr] <= wd;
    always @(posedge rclk) begin
        q    <= mem[raddr[10:1]];
        lane <= raddr[0];
    end
    assign rd = lane ? q[15:8] : q[7:0];
endmodule
