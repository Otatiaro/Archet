// Test bench of the FMC link (fmc_slave.v) through the ECP5 IO cells (run with --ecp5):
// the FMC model of the MCU (fmc_model.v), the board and the clock-to-out of the FPGA
// between them, a register file on the system clock, a ring in block RAM, the downlink
// streams captured.
//   - LINK_ID, register writes and reads (32 bits, NWAIT while the read crosses);
//   - ring bursts of 64 half-words at several addresses, wrap included, two spurious reads
//     at the end of each burst (ES0491 2.7.1);
//   - stream writes, even and odd lengths, with the FIFO of stream 0 nearly full now and
//     then (NWAIT on writes);
//   - RD_PTR written then read back;
//   - timing at the pins of the MCU: data and NWAIT setup, NWAIT hold (fmc_model.v).
// Parameters: T (FMC_CLK period), TCO (clock pin to output pin of the FPGA: 6.8 ns for
// the LFE5U-6 without PLL), TB (board, each way). +expect_viol: the run passes if timing
// violations are found (a frequency beyond reach), and fails otherwise.
`timescale 1ns/1ps
module tb_fmc;
    parameter real T = 15.0;
    parameter real TCO = 6.8;
    parameter real TB = 0.5;
    integer errors = 0, seed = 21, i, j, n;

    // --- MCU and board ----------------------------------------------------------------------
    wire        mclk, ne, nl, noe, nwe, m_e, nwait_m;
    wire [15:0] m_o, ad_m;
    fmc_model #(.T(T), .DATLAT(4)) mcu (.clk(mclk), .ne(ne), .nl(nl), .noe(noe), .nwe(nwe),
        .ad_o(m_o), .ad_e(m_e), .ad(ad_m), .nwait(nwait_m));
    wire        fclk, f_ne, f_nl, f_noe, f_nwe;
    wire [15:0] ad_pin;
    wire        nwait_pin;
    assign #(TB) fclk = mclk;
    assign #(TB) f_ne = ne;
    assign #(TB) f_nl = nl;
    assign #(TB) f_noe = noe;
    assign #(TB) f_nwe = nwe;
    assign #(TB) ad_pin = m_e ? m_o : 16'bz;
    assign #(TCO + TB) ad_m = ad_pin;
    assign #(TCO + TB) nwait_m = nwait_pin;

    // --- FPGA: cells as in archet_top (ECP5) --------------------------------------------------
    wire        s_ne, s_nl, s_nwe, s_noe;
    wire [15:0] s_ad, d_ad;
    wire        d_oe, d_nwait;
    SB_IO #(.PIN_TYPE(6'b0000_00)) io_ne (.PACKAGE_PIN(f_ne), .INPUT_CLK(fclk), .D_IN_0(s_ne));
    SB_IO #(.PIN_TYPE(6'b0000_00)) io_nl (.PACKAGE_PIN(f_nl), .INPUT_CLK(fclk), .D_IN_0(s_nl));
    SB_IO #(.PIN_TYPE(6'b0000_00)) io_nwe (.PACKAGE_PIN(f_nwe), .INPUT_CLK(fclk), .D_IN_0(s_nwe));
    genvar g;
    generate for (g = 0; g < 16; g = g + 1) begin : g_ad
        SB_IO #(.PIN_TYPE(6'b1001_00)) io (.PACKAGE_PIN(ad_pin[g]), .INPUT_CLK(fclk),
            .OUTPUT_CLK(fclk), .OUTPUT_ENABLE(d_oe), .D_OUT_0(d_ad[g]), .D_IN_0(s_ad[g]));
    end endgenerate
    SB_IO #(.PIN_TYPE(6'b1001_01)) io_nw (.PACKAGE_PIN(nwait_pin), .OUTPUT_CLK(fclk),
        .OUTPUT_ENABLE(1'b1), .D_OUT_0(d_nwait));
    pullup (nwait_pin);

    localparam RAW = 13;
    wire [RAW-1:0] ring_ra;
    reg  [15:0]    ring_rd;
    reg  [15:0]    ring [0:(1 << RAW) - 1];
    always @(posedge fclk) ring_rd <= ring[ring_ra];
    reg  [RAW:0]   wr_ptr = 14'd1234;
    wire [RAW:0]   rd_ptr;
    wire           ds_we;
    wire [1:0]     ds_id;
    wire [16:0]    ds_wd;
    reg            full0 = 1'b0;
    reg sclk = 1'b0;
    always #20 sclk = ~sclk;
    wire        rw_stb, rr_stb;
    wire [7:0]  rw_addr, rr_addr;
    wire [31:0] rw_data;
    reg         rr_valid = 1'b0;
    reg  [31:0] rr_data = 0;
    fmc_slave #(.L(6), .IL(2), .RAW(RAW)) dut (
        .fclk(fclk), .ne(s_ne), .nl(s_nl), .nwe(s_nwe), .ad_in(s_ad), .ad_out(d_ad), .ad_oe(d_oe),
        .nwait(d_nwait), .ring_ra(ring_ra), .ring_rd(ring_rd), .wr_ptr(wr_ptr), .rd_ptr(rd_ptr),
        .ds_we(ds_we), .ds_id(ds_id), .ds_wd(ds_wd), .ds_full({3'b000, full0}),
        .sclk(sclk), .rw_stb(rw_stb), .rw_addr(rw_addr), .rw_data(rw_data), .rr_stb(rr_stb),
        .rr_addr(rr_addr), .rr_valid(rr_valid), .rr_data(rr_data));

    // --- System side: a register file, read one cycle after the request ------------------
    reg [31:0] regf [0:255];
    integer n_rd = 0;
    initial for (i = 0; i < 256; i = i + 1) regf[i] = {i[7:0], ~i[7:0], 8'h5A, i[7:0]};
    always @(posedge sclk) begin
        rr_valid <= rr_stb;
        if (rr_stb) begin rr_data <= regf[rr_addr]; n_rd = n_rd + 1; end
        if (rw_stb) regf[rw_addr] <= rw_data;
    end

    // --- Downlink capture; stream 0 nearly full now and then -------------------------------
    reg [7:0] cap [0:3][0:8191];
    integer ncap [0:3];
    initial for (i = 0; i < 4; i = i + 1) ncap[i] = 0;
    always @(posedge fclk) begin
        if (ds_we) begin
            cap[ds_id][ncap[ds_id]] = ds_wd[7:0]; ncap[ds_id] = ncap[ds_id] + 1;
            if (!ds_wd[16]) begin cap[ds_id][ncap[ds_id]] = ds_wd[15:8]; ncap[ds_id] = ncap[ds_id] + 1; end
        end
        if ($urandom(seed) % 16 == 0) full0 <= ~full0;
    end

    // --- Scenario ---------------------------------------------------------------------------
    reg [31:0] v, want;
    integer addr;
    initial begin
        for (i = 0; i < (1 << RAW); i = i + 1) ring[i] = i * 16'h9E37 + 16'h1234;
        #500;
        mcu.read_link(3'd0, v);
        if (v !== 32'h4843_5241) begin $display("LINK_ID %08x", v); errors = errors + 1; end
        mcu.read_link(3'd2, v);
        if (v !== {17'd0, wr_ptr, 1'b0}) begin $display("WR_PTR %08x", v); errors = errors + 1; end
        // registers
        for (i = 0; i < 20; i = i + 1) begin
            addr = $urandom(seed) % 256;
            want = $urandom(seed);
            mcu.write_reg(addr, want);
            mcu.read_reg(addr, v);
            if (v !== want) begin $display("register %02x: %08x, want %08x", addr, v, want); errors = errors + 1; end
        end
        mcu.read_reg(8'h33, v);
        if (v !== regf[8'h33]) begin $display("register 33: %08x", v); errors = errors + 1; end
        // ring bursts
        for (j = 0; j < 12; j = j + 1) begin
            addr = j == 11 ? (1 << RAW) - 20 : $urandom(seed) % (1 << RAW);
            mcu.read(addr[15:0] & 16'h3FFF, 64);
            for (i = 0; i < 64; i = i + 1)
                if (mcu.rbuf[i] !== ring[(addr + i) % (1 << RAW)]) begin
                    if (errors < 10) $display("ring %0d+%0d: %04x, want %04x", addr, i, mcu.rbuf[i],
                                              ring[(addr + i) % (1 << RAW)]);
                    errors = errors + 1;
                end
        end
        // streams
        for (i = 0; i < 300; i = i + 1) mcu.sbuf[i] = i * 7 + 3;
        mcu.write_stream(2'd0, 300);
        mcu.write_stream(2'd1, 101);
        #2000;
        if (ncap[0] != 300 || ncap[1] != 101) begin
            $display("streams: %0d and %0d bytes, want 300 and 101", ncap[0], ncap[1]); errors = errors + 1;
        end
        for (i = 0; i < ncap[0]; i = i + 1) if (cap[0][i] !== ((i * 7 + 3) & 8'hFF)) errors = errors + 1;
        for (i = 0; i < ncap[1]; i = i + 1) if (cap[1][i] !== ((i * 7 + 3) & 8'hFF)) errors = errors + 1;
        // read pointer
        mcu.write_link(3'd4, 32'd2468);
        mcu.read_link(3'd4, v);
        if (v !== 32'd2468) begin $display("RD_PTR %08x", v); errors = errors + 1; end
        $display("tb_fmc T=%0.1f ns TCO=%0.1f: %0d register fetches, %0d beats waited, %0d timing violations",
                 T, TCO, n_rd, mcu.beats_waited, mcu.t_err);
        if ($test$plusargs("expect_viol")) begin
            // beyond reach: the data may be wrong too, only the violations count
            errors = mcu.t_err == 0;
            if (errors) $display("no timing violation where one was expected");
        end else if (mcu.t_err) errors = errors + 1;
        $display("tb_fmc: %0d errors", errors);
        if (errors) $display("FAIL"); else $display("PASS");
        $finish;
    end
    initial begin #2000000; $display("timeout"); $display("FAIL"); $finish; end
endmodule
