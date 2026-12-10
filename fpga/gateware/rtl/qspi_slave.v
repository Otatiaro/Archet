// QSPI slave, quad DTR, for the OCTOSPI2 of the STM32H723 (protocol: docs/protocol.md).
//
// Every phase is quad DTR: one byte per clock cycle, high nibble on the rising edge.
// Transaction = opcode byte, address byte, then:
//   WRITE_REG    'W' 0x57: 4 data bytes (little endian) + 1 pad byte
//   READ_REG     'R' 0x52: DUMMY cycles, then 4 data bytes from the FPGA
//   WRITE_STREAM 'S' 0x53: n data bytes + 1 pad byte, address = downlink stream
//   READ_BLOCK   'B' 0x42: DUMMY cycles, then the oldest ready block (16-byte header +
//                          512-byte payload area); the block is released when NCS rises
// Opcode and address give the two cycles the errata ES0491 requires before data.
//
// One more transaction, for the first contact, in quad SDR (one nibble per cycle, no
// DTR, no delay block): READ_ID_SDR 0x9F, two opcode cycles (nibbles 9 then F, taken
// on the rising edges), two dummy cycles, then the ID in 8 cycles (bytes little
// endian, high nibble first), each nibble driven from a falling edge to the next one,
// so that the MCU samples it on the rising edge in between. It needs only the QSPI
// clock: no system clock, no PLL. The DTR decoder sees 0x99 or 0x9F at its opcode
// edge, which is none of its opcodes.
//
// The clock only runs during a transaction and stops right after the last data
// byte: a byte is registered by the fabric on the next rising edge, so the last byte of
// a write needs one more cycle (the pad byte). NCS resets the transaction state
// asynchronously.
//
// Clock-domain crossings: register writes and read requests by toggles, register
// read data through a holding register that is stable before the data phase (DUMMY
// cycles cover the round trip, see the test bench), block counts in 2-bit Gray code.
module qspi_slave #(
    parameter DUMMY = 13,
    parameter [31:0] ID = 32'h4843_5241       // "ARCH", as register ID
) (
    // QSPI clock domain
    input  wire        qclk,
    input  wire        ncs,
    input  wire [3:0]  din_r,      // D_IN_0: sampled on the rising edge
    input  wire [3:0]  din_f,      // D_IN_1: sampled on the falling edge
    output wire [3:0]  dout_r,     // D_OUT_0: driven during the high phase
    output reg  [3:0]  dout_f,     // D_OUT_1: driven during the low phase
    output reg         oe = 1'b0,
    output wire        ds_we,      // downlink stream byte
    output wire [1:0]  ds_id,
    output wire [7:0]  ds_data,
    output wire [10:0] bb_raddr,   // block buffer, 2 x 1024 bytes, registered read
    input  wire [7:0]  bb_rdata,
    input  wire [1:0]  blk_wgray,  // blocks written (sys), Gray
    output reg  [1:0]  blk_rgray = 2'b00, // blocks read (QSPI), Gray
    // System domain
    input  wire        sclk,
    output wire        ncs_s,
    output reg         rw_stb = 1'b0,
    output wire [7:0]  rw_addr,
    output wire [31:0] rw_data,
    output reg         rr_stb = 1'b0,
    output wire [7:0]  rr_addr,
    input  wire        rr_valid,
    input  wire [31:0] rr_data,
    output reg  [1:0]  blk_rgray_s = 2'b00 // blocks read, as seen by sys (updated with NCS high)
);
    localparam [7:0] OP_RREG = 8'h52, OP_WREG = 8'h57, OP_RBLK = 8'h42, OP_WSTR = 8'h53;
    localparam [7:0] OP_SDR_ID = 8'h9F;
    localparam [4:0] D0 = 2 + DUMMY;          // edge at which the first data byte leaves
    localparam [4:0] S0 = 3;                  // SDR: edge whose falling half drives nibble 0

    wire [7:0] bin = {din_r, din_f};          // byte k-1 at edge k

    // --- Transaction state (reset by NCS) ----------------------------------------------
    reg [4:0] cnt = 0;                        // edges seen, saturating
    reg       is_rreg = 0, is_wreg = 0, is_rblk = 0, is_wstr = 0, is_sdr = 0;
    reg [3:0] h0 = 0;                         // SDR: nibble of rising edge 0
    reg [7:0] addr = 0;
    reg       avail = 0, cur_buf = 0;
    reg [9:0] ra = 0;                         // block byte read address
    reg [1:0] ri = 0;                           // register byte index
    always @(posedge qclk or posedge ncs) begin
        if (ncs) begin
            cnt <= 0;
            is_rreg <= 1'b0; is_wreg <= 1'b0; is_rblk <= 1'b0; is_wstr <= 1'b0; is_sdr <= 1'b0;
            ra <= 0; ri <= 0; oe <= 1'b0;
        end else begin
            if (cnt != 5'd31) cnt <= cnt + 1'b1;
            if (cnt == 1) begin
                is_rreg <= bin == OP_RREG;
                is_wreg <= bin == OP_WREG;
                is_rblk <= bin == OP_RBLK;
                is_wstr <= bin == OP_WSTR;
            end
            if (cnt == 2) begin
                addr   <= bin;
                is_sdr <= {h0, din_r} == OP_SDR_ID;
            end
            if ((is_rreg || is_rblk) && cnt == D0 - 1) oe <= 1'b1;
            if (is_sdr && cnt == S0) oe <= 1'b1;
            if (is_rblk && cnt >= D0 - 1) ra <= ra + 1'b1;
            if (is_rreg && cnt >= D0) ri <= ri + 1'b1;
        end
    end

    // --- Blocks ------------------------------------------------------------------------
    wire [1:0] wgray_q;
    sync2 #(2) s_wg (.clk(qclk), .d(blk_wgray), .q(wgray_q));
    wire [1:0] rbin = {blk_rgray[1], blk_rgray[1] ^ blk_rgray[0]};
    wire [1:0] rbin_n = rbin + 1'b1;
    always @(posedge qclk) begin
        if (cnt == 2) begin
            avail   <= wgray_q != blk_rgray;     // sampled at edge 0: fresh
            cur_buf <= rbin[0];
        end
        if (is_rblk && avail && cnt == D0)
            blk_rgray <= rbin_n ^ (rbin_n >> 1);
    end
    assign bb_raddr = {cur_buf, ra};

    // --- Downlink streams --------------------------------------------------------------
    assign ds_we   = is_wstr && cnt >= 3;
    assign ds_id   = addr[1:0];
    assign ds_data = bin;

    // --- Register write: shift, commit on the fourth byte, toggle to sys ----------------
    reg [31:0] wsh, whold;
    reg [7:0]  waddr_h;
    reg        wtog = 1'b0;
    always @(posedge qclk) begin
        wsh <= {bin, wsh[31:8]};
        if (is_wreg && cnt == 6) begin
            whold   <= {bin, wsh[31:8]};
            waddr_h <= addr;
            wtog    <= ~wtog;
        end
    end

    // --- Register read request: toggle to sys at the address byte ----------------------
    reg       rtog = 1'b0;
    reg [7:0] raddr_h;
    always @(posedge qclk)
        if (is_rreg && cnt == 2) begin
            raddr_h <= bin;
            rtog    <= ~rtog;
        end
    assign rr_addr = raddr_h;

    // --- Output data -------------------------------------------------------------------
    reg  [31:0] rhold;                        // sys domain, stable before the data phase
    wire [7:0]  rbyte = rhold >> {ri, 3'b000};
    wire [7:0]  obyte = is_rblk ? (avail ? bb_rdata : 8'h00) : rbyte;
    // SDR: nibble j (ID nibble j ^ 1: bytes little endian, high nibble first) is set at
    // edge S0 + j and leaves on its falling half; the rising half of the next cycle
    // repeats it (dout_r = dout_f), so it holds from one falling edge to the next.
    wire [4:0]  sj = cnt - S0;
    wire [3:0]  snib = sj < 8 ? ID[{sj[2:0] ^ 3'd1, 2'b00} +: 4] : 4'h0;
    assign dout_r = is_sdr ? dout_f : obyte[7:4];
    always @(posedge qclk) begin
        if (cnt == 1) h0 <= din_r;
        dout_f <= is_sdr ? snib : obyte[3:0];
    end

    // --- System side ---------------------------------------------------------------------
    sync2 #(1) s_ncs (.clk(sclk), .d(ncs), .q(ncs_s));
    assign rw_addr = waddr_h;
    assign rw_data = whold;
    wire wtog_s, rtog_s;
    wire [1:0] rgray_s;
    sync2 #(1) s_wt (.clk(sclk), .d(wtog), .q(wtog_s));
    sync2 #(1) s_rt (.clk(sclk), .d(rtog), .q(rtog_s));
    sync2 #(2) s_rg (.clk(sclk), .d(blk_rgray), .q(rgray_s));
    reg wtog_q = 1'b0, rtog_q = 1'b0;
    always @(posedge sclk) begin
        wtog_q <= wtog_s;
        rtog_q <= rtog_s;
        rw_stb <= wtog_s ^ wtog_q;
        rr_stb <= rtog_s ^ rtog_q;
        if (rr_valid) rhold <= rr_data;
        if (ncs_s) blk_rgray_s <= rgray_s;
    end
endmodule
