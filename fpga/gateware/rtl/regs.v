// Register file (system clock), time base, PPS and SYNC_IN capture, watchdog, arming of
// the outputs, release of the target port. Register map: docs/protocol.md.
module regs #(
    parameter CLK_MHZ = 25,
    parameter PORT_GAP = 4           // cycles between the FPGA outputs and the translator DIR
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        locked,       // PLL lock: its loss disarms at once (asynchronous)
    // from the QSPI slave
    input  wire        rw_stb,
    input  wire [7:0]  rw_addr,
    input  wire [31:0] rw_data,
    input  wire        rr_stb,
    input  wire [7:0]  rr_addr,
    output reg         rr_valid = 1'b0,
    output reg  [31:0] rr_data,
    // time base
    output wire [47:0] now,          // cycles since configuration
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
    output reg         safe = 1'b0,   // pulse on disarm, watchdog expiry or lock loss
    output reg         wdog_exp = 1'b0,
    output reg         lock_lost = 1'b1,
    // target port: FPGA outputs enabled, translator directions (1 = towards the target)
    output reg         port_on = 1'b0,
    output reg         port_dir = 1'b0,
    // raw IO local registers
    output wire        io_wr,
    output wire [5:0]  io_waddr,
    output wire [5:0]  io_raddr,
    input  wire [31:0] io_rd,
    // registers 0x20-0x3F of another module (services, svc.v): written from rw_*, read
    // data for rr_addr
    input  wire [31:0] ext_rd
);
    localparam [31:0] ID = 32'h4843_5241;          // "ARCH", little endian
    localparam [31:0] VERSION = 32'h0002_0000;
    localparam [31:0] ARM_KEY = 32'h2131_4D41;     // "AM1!"

    // --- Time base -------------------------------------------------------------------
    dsp_cnt #(.W(48)) c_now (.clk(clk), .load(1'b0), .d(48'd0), .en(1'b1), .q(now));   // DSP48A1 on XC6S
    reg [5:0] pre = 0;
    always @(posedge clk) begin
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
    // The system clock comes from the PLL: when the PLL loses its lock (FPGA_REFCLK
    // stopped, MCU in reset) the clock itself cannot be trusted, so `armed` is cleared
    // and `lock_lost` set asynchronously; the output enables are gated by `armed` without
    // a register. The safe pulse that clears the output registers follows on the first
    // clock edges (falling edge of `armed`).
    reg  [15:0] wdog_to = 0, wdog_cnt = 0;
    wire        w_arm = rw_stb && rw_addr == 8'h0B;
    wire        key = rw_data == ARM_KEY && wdog_to != 0;
    wire        expire = armed && tick_us && wdog_cnt >= wdog_to;
    always @(posedge clk or negedge locked) begin
        if (!locked) begin
            armed     <= 1'b0;
            lock_lost <= 1'b1;
        end else begin
            if (expire) armed <= 1'b0;
            if (w_arm) begin
                armed <= key;
                if (key) lock_lost <= 1'b0;
            end
            if (rst) armed <= 1'b0;
        end
    end
    reg armed_q = 1'b0;
    always @(posedge clk) begin
        armed_q <= armed;
        safe    <= (armed_q && !armed) || (w_arm && !key) || rst;
        if (armed && tick_us && !expire) wdog_cnt <= wdog_cnt + 1'b1;
        if (expire) wdog_exp <= 1'b1;
        if (rw_stb) case (rw_addr)
            8'h0A: wdog_to <= rw_data[15:0];
            8'h0B: if (key) begin wdog_cnt <= 0; wdog_exp <= 1'b0; end
            8'h0C: wdog_cnt <= 0;
            default: ;
        endcase
    end

    // --- Target port: release and take back without a cycle of conflict --------------------
    // Release: the FPGA outputs (SWCLK, TDI, SWDIO, UART TX) go high-Z first, the
    // translator directions drop PORT_GAP cycles later (the translators then drive the
    // FPGA side). Take: directions first, outputs PORT_GAP cycles later. A request that
    // turns around midway resumes from the current state. Released at reset, as the
    // pull-downs of the DIR pins hold it while the FPGA is not configured.
    reg       port_req = 1'b0;
    reg [3:0] port_cnt = 0;
    always @(posedge clk) begin
        if (port_req) begin
            if (!port_dir) begin port_dir <= 1'b1; port_cnt <= PORT_GAP - 1; end
            else if (!port_on) begin
                if (port_cnt == 0) port_on <= 1'b1; else port_cnt <= port_cnt - 1'b1;
            end
        end else begin
            if (port_on) begin port_on <= 1'b0; port_cnt <= PORT_GAP - 1; end
            else if (port_dir) begin
                if (port_cnt == 0) port_dir <= 1'b0; else port_cnt <= port_cnt - 1'b1;
            end
        end
        if (rw_stb && rw_addr == 8'h13) port_req <= rw_data[0];
        if (rst) begin port_req <= 1'b0; port_on <= 1'b0; port_dir <= 1'b0; end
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
            8'h0B: rr_data <= {29'd0, lock_lost, wdog_exp, armed};
            8'h13: rr_data <= {29'd0, !port_on && !port_dir, port_on && port_dir, port_req};
            default: rr_data <= rr_addr[7:6] == 2'b01 ? io_rd : rr_addr[7:5] == 3'b001 ? ext_rd : 32'd0;
            endcase
        end
    end
endmodule
