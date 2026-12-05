// SWO receive path on the iCE40UP5K-SG48 with the Archet pinout, for timing closure:
// PLL from the MCU reference clock, double data rate sampling in the SWO pin's IO
// cell, deserialiser, UART receiver, clock-domain-crossing FIFO in EBR to the system
// clock. The QSPI side is reduced to a configuration shift register and a few output
// pins that keep the received bytes observable (otherwise yosys removes everything).
//
// Clocks (PLL from FPGA_REFCLK, pin 20):
//   clk_s  sampling clock F, the IO cell samples on both edges: 2 F samples/s
//   clk_r  receiver clock: F / 2 with 4 samples per cycle (default),
//          or F with 2 samples per cycle (`define SWO_DIRECT)
//   refclk system clock, FIFO read side
//
// PLL settings come from icepll; DIVF/DIVQ select F (see Makefile).
module swo_top #(
    parameter [3:0] DIVR = 4'd0,
    parameter [6:0] DIVF = 7'd15,
    parameter [2:0] DIVQ = 3'd2,
    parameter [2:0] FILTER = 3'd4
) (
    input  wire       refclk,     // pin 20, GBIN
    input  wire       tgt_swo,    // pin 31
    input  wire       qspi_clk,   // configuration shift clock
    input  wire       qspi_ncs,
    input  wire       cfg_in,     // qspi_io[0]
    output wire [2:0] obs,        // qspi_io[3:1]
    output wire       fpga_irq
);
`ifdef SWO_DIRECT
    localparam S = 2;
`else
    localparam S = 4;
`endif

    // --- PLL -------------------------------------------------------------------------
    wire clk_s, clk_half, locked;
`ifdef SWO_SIM
    // yosys only has a black box for the PLL: the test bench provides this module.
    swo_sim_pll pll (.REFERENCECLK(refclk), .PLLOUTGLOBALA(clk_s),
                     .PLLOUTGLOBALB(clk_half), .LOCK(locked));
`else
    SB_PLL40_2F_CORE #(
        .FEEDBACK_PATH("SIMPLE"),
        .PLLOUT_SELECT_PORTA("GENCLK"),
        .PLLOUT_SELECT_PORTB("GENCLK_HALF"),
        .DIVR(DIVR), .DIVF(DIVF), .DIVQ(DIVQ), .FILTER_RANGE(FILTER)
    ) pll (
        .REFERENCECLK(refclk), .RESETB(1'b1), .BYPASS(1'b0),
        .PLLOUTGLOBALA(clk_s), .PLLOUTGLOBALB(clk_half), .LOCK(locked)
    );
`endif
`ifdef SWO_DIRECT
    wire clk_r = clk_s;
`else
    wire clk_r = clk_half;
`endif

    // --- Sampling: DDR input register of the SWO IO cell -----------------------------
    wire d_rise, d_fall;   // D_IN_0 sampled on the rising edge, D_IN_1 on the falling one
    SB_IO #(.PIN_TYPE(6'b0000_00)) swo_io (
        .PACKAGE_PIN(tgt_swo), .INPUT_CLK(clk_s), .CLOCK_ENABLE(1'b1),
        .D_IN_0(d_rise), .D_IN_1(d_fall));

    // First fabric registers right after the IO cell, without enable, so that nextpnr
    // can place them next to it: D_IN_1 comes from the falling edge, half a period
    // before these rising-edge registers.
    // The falling-edge sample enters its LUT on I3, the input with the shortest setup
    // (0.82 ns against 1.23 ns on I0 in the nextpnr timing model), in the logic tile right
    // under the IO tile of pin 31 (X16/Y31): 1.76 ns of routing, the minimum.
    reg q_rise;
    always @(posedge clk_s) q_rise <= d_rise;
    wire q_fall, d_fall_lut;
    (* keep, BEL = "X16/Y30/lc0" *) SB_LUT4 #(.LUT_INIT(16'hFF00)) fall_lut (
        .I0(1'b0), .I1(1'b0), .I2(1'b0), .I3(d_fall), .O(d_fall_lut));
    (* keep, BEL = "X16/Y30/lc0" *) SB_DFF fall_ff (.C(clk_s), .D(d_fall_lut), .Q(q_fall));

    wire [S-1:0] smp;
`ifdef SWO_DIRECT
    // The rising-edge sample is the older one of each pair.
    assign smp = {q_fall, q_rise};
`else
    // Deserialiser 2 -> 4. clk_half rises on every other rising edge of clk_s; the
    // window register is loaded on the clk_s edges between two clk_half edges, so that
    // it is stable for a full clk_s period around each clk_half edge. The phase is
    // found by echoing a clk_half toggle into the clk_s domain.
    reg tog_h = 1'b0;
    always @(posedge clk_half) tog_h <= ~tog_h;
    reg tog_s1, tog_s2, mid;
    reg [1:0] older;
    reg [3:0] win;
    always @(posedge clk_s) begin
        tog_s1 <= tog_h;
        tog_s2 <= tog_s1;
        mid    <= tog_s1 != tog_s2;    // registered: next edge is halfway between clk_half edges
        older  <= {q_fall, q_rise};
        if (mid)
            win <= {q_fall, q_rise, older};
    end
    reg [3:0] win_r;
    always @(posedge clk_r) win_r <= win;
    assign smp = win_r;
`endif

    // --- Configuration: bit period shifted in by the MCU, tables computed in the system
    // clock domain, static while receiving (changed with the receiver in reset) ----------
    localparam FB = 6, CB = 7, SB = $clog2(S), OB = FB + SB, PW = CB + OB, TB = 2 * OB + CB + 3;
    reg [PW-1:0] cfg_sh;
    always @(posedge qspi_clk) if (!qspi_ncs) cfg_sh <= {cfg_sh[PW-2:0], cfg_in};
    reg [PW-1:0] period;
    always @(posedge refclk) period <= cfg_sh;
    wire [OB-1:0] plo_q;
    wire [2*CB+3:0] phi_q;
    wire [2*S*TB-1:0] start_q;
    swo_rx_cfg #(.S(S), .FB(FB), .CB(CB)) cfg (
        .clk(refclk), .period(period), .plo(plo_q), .phi(phi_q), .start(start_q));
    reg [OB-1:0] plo;
    reg [2*CB+3:0] phi;
    reg [2*S*TB-1:0] start;
    reg [2:0] rst_sync = 3'b111;
    always @(posedge clk_r) begin
        plo      <= plo_q;
        phi      <= phi_q;
        start    <= start_q;
        rst_sync <= {rst_sync[1:0], ~locked | ~qspi_ncs};
    end

    // --- Receiver -----------------------------------------------------------------------
    wire [7:0] rx_data;
    wire       rx_valid;
    swo_rx #(.S(S), .FB(FB), .CB(CB)) rx (
        .clk(clk_r), .rst(rst_sync[2]), .smp(smp), .plo(plo), .phi(phi), .start(start),
        .data(rx_data), .valid(rx_valid));

    // --- FIFO to the system clock (EBR, Gray pointers) ---------------------------------
    wire [7:0] f_data;
    wire       f_empty;
    reg        f_read;
    swo_cdc_fifo fifo (
        .wclk(clk_r), .wen(rx_valid), .wdata(rx_data),
        .rclk(refclk), .ren(f_read), .rdata(f_data), .empty(f_empty));

    reg [7:0] acc;
    always @(posedge refclk) begin
        f_read <= !f_empty && !f_read;
        if (f_read) acc <= {acc[6:0], acc[7]} ^ f_data;
    end
    assign obs      = acc[2:0] ^ acc[5:3];
    assign fpga_irq = ^acc[7:6] ^ f_empty;
endmodule

// Asynchronous FIFO, 512 x 8 in one EBR.
module swo_cdc_fifo (
    input  wire       wclk,
    input  wire       wen,
    input  wire [7:0] wdata,
    input  wire       rclk,
    input  wire       ren,
    output reg  [7:0] rdata,
    output wire       empty
);
    reg [7:0] mem [0:511];
    reg [9:0] wbin = 0, wgray = 0, rbin = 0, rgray = 0;
    reg [9:0] wgray_r1, wgray_r2;   // write pointer in the read domain

    always @(posedge wclk) if (wen) begin   // overflow left to the caller (fill level IRQ)
        mem[wbin[8:0]] <= wdata;
        wbin  <= wbin + 1'b1;
        wgray <= (wbin + 1'b1) ^ ((wbin + 1'b1) >> 1);
    end

    always @(posedge rclk) begin
        wgray_r1 <= wgray;
        wgray_r2 <= wgray_r1;
        rdata    <= mem[rbin[8:0]];
        if (ren && !empty) begin
            rbin  <= rbin + 1'b1;
            rgray <= (rbin + 1'b1) ^ ((rbin + 1'b1) >> 1);
        end
    end
    assign empty = (rgray == wgray_r2);
endmodule
