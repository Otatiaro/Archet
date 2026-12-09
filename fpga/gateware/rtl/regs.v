// Register file (system clock), time base, PPS and SYNC_IN capture, watchdog and
// arming of the shield outputs. Register map: docs/protocol.md.
module regs #(
    parameter CLK_MHZ = 25
) (
    input  wire        clk,
    input  wire        rst,
    // from the QSPI slave
    input  wire        rw_stb,
    input  wire [7:0]  rw_addr,
    input  wire [31:0] rw_data,
    input  wire        rr_stb,
    input  wire [7:0]  rr_addr,
    output reg         rr_valid = 1'b0,
    output reg  [31:0] rr_data,
    // time base
    output reg  [47:0] now = 0,
    output reg         tick_us = 1'b0,
    input  wire [1:0]  pps_s,        // DDR samples {middle, start} of the previous cycle
    input  wire [1:0]  sync_s,
    // status inputs
    input  wire [15:0] status_in,
    // configuration outputs
    output reg  [15:0] block_timeout = 16'd200,
    output reg  [15:0] swd_div = 16'd10,
    output reg  [31:0] swd_cfg = {2'd0, 6'd0, 8'd8, 5'd0, 1'b0, 2'd0, 2'd0, 6'd2},
    output reg  [31:0] swo_cfg = 0,
    output reg  [14:0] swo_period = 15'd352,
    output reg  [31:0] swo_manch = 0,
    output reg  [19:0] uart_div = 20'd434,     // 921.6 kbaud
    output reg  [1:0]  leds = 0,
    output reg         sync_out_reg = 1'b0,
    output reg  [7:0]  control = 0,   // one-cycle pulses
    output reg         pins_we = 1'b0,
    output reg  [3:0]  pins_wd,
    // arming
    output reg         armed = 1'b0,
    output reg         safe = 1'b0,   // pulse on disarm or watchdog expiry
    output reg         wdog_exp = 1'b0,
    // raw IO local registers
    output wire        io_wr,
    output wire [5:0]  io_waddr,
    output wire [5:0]  io_raddr,
    input  wire [31:0] io_rd
);
    localparam [31:0] ID = 32'h4843_5241;          // "ARCH", little endian
    localparam [31:0] VERSION = 32'h0001_0000;
    localparam [31:0] ARM_KEY = 32'h2131_4D41;     // "AM1!"

    // --- Time base -------------------------------------------------------------------
    reg [5:0] pre = 0;
    always @(posedge clk) begin
        now     <= now + 1'b1;
        pre     <= pre == CLK_MHZ - 1 ? 6'd0 : pre + 1'b1;
        tick_us <= pre == CLK_MHZ - 1;
    end

    // PPS and SYNC_IN: time of the rising edge in half cycles. The samples are those
    // of the previous cycle.
    reg        pps_p = 0, sync_p = 0;
    reg [31:0] pps_t = 0, sync_t = 0;
    reg [7:0]  pps_n = 0, sync_n = 0;
    wire [31:0] th = {now[30:0], 1'b0};    // the samples are two half cycles older
    always @(posedge clk) begin
        pps_p  <= pps_s[1];
        sync_p <= sync_s[1];
        if (!pps_p && pps_s[0]) begin pps_t <= th; pps_n <= pps_n + 1'b1; end
        else if (!pps_s[0] && pps_s[1]) begin pps_t <= th + 1'b1; pps_n <= pps_n + 1'b1; end
        if (!sync_p && sync_s[0]) begin sync_t <= th; sync_n <= sync_n + 1'b1; end
        else if (!sync_s[0] && sync_s[1]) begin sync_t <= th + 1'b1; sync_n <= sync_n + 1'b1; end
    end

    // --- Watchdog and arming -----------------------------------------------------------
    reg [15:0] wdog_to = 0, wdog_cnt = 0;
    always @(posedge clk) begin
        safe <= 1'b0;
        if (armed && tick_us) begin
            if (wdog_cnt >= wdog_to) begin
                armed <= 1'b0; safe <= 1'b1; wdog_exp <= 1'b1;
            end else wdog_cnt <= wdog_cnt + 1'b1;
        end
        if (rw_stb) case (rw_addr)
            8'h0A: wdog_to <= rw_data[15:0];
            8'h0B: if (rw_data == ARM_KEY && wdog_to != 0) begin
                       armed <= 1'b1; wdog_cnt <= 0; wdog_exp <= 1'b0;
                   end else begin
                       armed <= 1'b0; safe <= 1'b1;
                   end
            8'h0C: wdog_cnt <= 0;
            default: ;
        endcase
        if (rst) begin armed <= 1'b0; safe <= 1'b1; end
    end

    // --- Writes ------------------------------------------------------------------------
    assign io_wr   = rw_stb && rw_addr[7:6] == 2'b01;
    assign io_waddr = rw_addr[5:0];
    assign io_raddr = rr_addr[5:0];
    always @(posedge clk) begin
        control <= 0;
        pins_we <= 1'b0;
        if (rw_stb) case (rw_addr)
            8'h03: control       <= rw_data[7:0];
            8'h0D: block_timeout <= rw_data[15:0];
            8'h0E: sync_out_reg  <= rw_data[0];
            8'h0F: leds          <= rw_data[1:0];
            8'h10: swd_div       <= rw_data[15:0] == 0 ? 16'd1 : rw_data[15:0];
            8'h11: swd_cfg       <= rw_data;
            8'h12: begin pins_we <= 1'b1; pins_wd <= {2'b11, rw_data[1:0]}; end
            8'h18: swo_cfg       <= rw_data;
            8'h19: swo_period    <= rw_data[14:0];
            8'h1A: swo_manch     <= rw_data;
            8'h1C: uart_div      <= rw_data[19:0];
            default: ;
        endcase
    end

    // --- Reads (one cycle) ---------------------------------------------------------------
    reg [15:0] time_hi;
    always @(posedge clk) begin
        rr_valid <= rr_stb;
        if (rr_stb) begin
            if (rr_addr == 8'h04) time_hi <= now[47:32];
            case (rr_addr)
            8'h00: rr_data <= ID;
            8'h01: rr_data <= VERSION;
            8'h02: rr_data <= {16'd0, status_in};
            8'h04: rr_data <= now[31:0];
            8'h05: rr_data <= {16'd0, time_hi};
            8'h06: rr_data <= pps_t;
            8'h07: rr_data <= {24'd0, pps_n};
            8'h08: rr_data <= sync_t;
            8'h09: rr_data <= {24'd0, sync_n};
            8'h0B: rr_data <= {30'd0, wdog_exp, armed};
            default: rr_data <= rr_addr[7:6] == 2'b01 ? io_rd : 32'd0;
            endcase
        end
    end
endmodule
