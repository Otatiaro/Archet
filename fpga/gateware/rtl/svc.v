// Services of the ECP5 board (variant F-cs6), system clock: link configuration and
// statistics, shield UART, shield I2C, second SWD port (shield MCU), shield reset and
// presence, user interface (LED_STATUS and BUZZER in PWM, LED_PASS, GO). Registers
// 0x20-0x3F (protocol: docs/protocol.md, "Shield services"):
//   0x20 LINK_CFG    [0] compress the uplink (R/W)
//   0x21 UP_IN       R: block bytes taken by the uplink (statistics)
//   0x22 UP_OUT      R: bytes written into the ring
//   0x24 SUART_DIV   bit period, 16.4 fixed point (as UART_DIV)
//   0x25 SUART_RX    R, pops: [8] valid, [7:0] byte; [9] framing error, [10] overflow
//   0x26 I2C_CMD     W: [7:0] data, [10:8] op (1 START, 2 STOP, 3 WRITE, 4 READ), [11]
//                    NACK after a READ
//   0x27 I2C_STAT    R: [0] busy, [1] ACK, [15:8] byte read
//   0x28 I2C_QDIV    quarter of the SCL period, system cycles
//   0x29 LED_PWM     [7:0] LED_STATUS duty (256 steps of 40 ns x 16)
//   0x2A BUZZER      [15:0] half period in us (0: off)
//   0x2B UI          [0] LED_PASS, [1] shield reset asserted; R: [8] GO, [9] PRESENT_N
//   0x2C SWD2_DIV    as SWD_DIV, second SWD port
//   0x2D SWD2_CFG    as SWD_CFG
//   0x2E SWD2_RES    R, pops: result word; 0x2F SWD2_STAT R: [8:0] words, [9] idle, [10] error
// The shield outputs (UART TX, I2C, SWD, reset) are released while the probe is disarmed.
module svc (
    input  wire        clk,
    input  wire        rst,
    input  wire        tick_us,
    input  wire        armed,
    input  wire        rw_stb,
    input  wire [7:0]  rw_addr,
    input  wire [31:0] rw_data,
    input  wire        rr_stb,
    input  wire [7:0]  rr_addr,
    output reg  [31:0] rd,               // read data of rr_addr (combinational)
    // link
    output reg         compress = 1'b0,
    input  wire [31:0] up_in,
    input  wire [31:0] up_out,
    // shield UART: TX bytes from the downlink stream 2
    input  wire        st_empty,
    output wire        st_re,
    input  wire [7:0]  st_rd,
    output wire        suart_tx,
    input  wire        suart_rx,
    // shield I2C (open drain enables)
    output wire        scl_oe,
    output wire        sda_oe,
    input  wire        scl_in,
    input  wire        sda_in,
    // second SWD port: engine on clk_e, commands from the downlink stream 3
    input  wire        clk_e,
    input  wire        rst_e,
    input  wire        e_tick,
    input  wire        c2_empty,
    output wire        c2_re,
    input  wire [7:0]  c2_rd,
    output wire        o2_clk0, o2_clk1, o2_dio, o2_oe,
    input  wire        i2_dio0, i2_dio1,
    // shield reset and presence, user interface
    output wire        shield_reset,     // 1: pull RESET_N low
    input  wire        present_n,
    input  wire        go,
    output reg         led_pass = 1'b0,
    output reg         led_status = 1'b0,
    output reg         buzzer = 1'b0
);
    wire w = rw_stb && rw_addr[7:5] == 3'b001;

    // --- Shield UART ----------------------------------------------------------------------
    reg  [19:0] sdiv = 20'd434;
    wire        u_we;
    wire [15:0] u_wd;
    uart su (.clk(clk), .rst(rst), .div(sdiv), .t_empty(st_empty), .t_re(st_re), .t_rd(st_rd),
        .tx(suart_tx), .rx_pin(suart_rx), .r_we(u_we), .r_wd(u_wd));
    // RX FIFO with a head register (regs takes the read data on the cycle of the request:
    // the head is fetched ahead, the read frees it)
    wire        urx_empty, urx_ovf;
    wire [15:0] urx_rd;
    reg         urx_ovf_s = 1'b0;
    reg  [15:0] urx_head = 0;
    reg         urx_hv = 1'b0, urx_pre = 1'b0;
    wire        urx_take = rr_stb && rr_addr == 8'h25 && urx_hv;
    wire        urx_pop = !urx_empty && !urx_pre && (!urx_hv || urx_take);
    sfifo #(.DW(16), .AW(5)) f_urx (.clk(clk), .rst(rst), .we(u_we), .wd(u_wd), .full(),
        .ovf(urx_ovf), .re(urx_pop), .rd(urx_rd), .empty(urx_empty), .level());
    always @(posedge clk) begin
        urx_pre <= urx_pop;
        if (urx_take) urx_hv <= 1'b0;
        if (urx_pre) begin urx_head <= urx_rd; urx_hv <= 1'b1; end
        if (urx_ovf) urx_ovf_s <= 1'b1;
        if (rr_stb && rr_addr == 8'h25) urx_ovf_s <= 1'b0;
        if (rst) begin urx_hv <= 1'b0; urx_pre <= 1'b0; end
    end

    // --- I2C --------------------------------------------------------------------------------
    reg  [15:0] qdiv = 16'd63;           // 25 MHz / 4 / 63: ~99 kHz
    wire        i_busy, i_ack;
    wire [7:0]  i_rx;
    i2c_master i2c (.clk(clk), .rst(rst), .qdiv(qdiv), .cmd(w && rw_addr == 8'h26 && armed),
        .op(rw_data[10:8]), .data(rw_data[7:0]), .nack(rw_data[11]), .busy(i_busy), .ack(i_ack),
        .rx(i_rx), .scl_oe(scl_oe), .sda_oe(sda_oe), .scl_in(scl_in), .sda_in(sda_in));

    // --- PWM: LED_STATUS (8 bits) and BUZZER (half period in us) ---------------------------
    reg  [7:0]  duty = 0;
    reg  [11:0] pc = 0;
    reg  [15:0] bz_half = 0, bz_c = 0;
    always @(posedge clk) begin
        pc <= pc + 1'b1;
        led_status <= pc[11:4] < duty;
        if (tick_us) begin
            if (bz_c == 0) begin bz_c <= bz_half; if (bz_half != 0) buzzer <= ~buzzer; end
            else bz_c <= bz_c - 1'b1;
        end
        if (bz_half == 0) buzzer <= 1'b0;
    end

    // --- UI -------------------------------------------------------------------------------
    reg rst_req = 1'b0;
    assign shield_reset = rst_req && armed;

    // --- Second SWD port ----------------------------------------------------------------------
    reg  [15:0] s2_div = 16'd10;
    reg  [31:0] s2_cfg = {2'd0, 6'd0, 8'd8, 5'd0, 1'b0, 2'd0, 2'd0, 6'd2};
    wire        r2_we, r2_mark, r2_full, idle2_e, err2_e, idle2, err2;
    wire [31:0] r2_wd;
    swd_engine swd2 (
        .clk(clk_e), .rst(rst_e), .cfg_div(s2_div), .cfg_sdly(s2_cfg[5:0]), .cfg_trn(s2_cfg[7:6]),
        .cfg_mode(s2_cfg[9:8]), .cfg_dataph(s2_cfg[10]), .cfg_retry(s2_cfg[23:16]),
        .cfg_idle(s2_cfg[29:24]), .tick_us(e_tick), .clear_err(1'b0), .abort(1'b0),
        .c_empty(c2_empty), .c_re(c2_re), .c_rd(c2_rd),
        .r_we(r2_we), .r_wd(r2_wd), .r_mark(r2_mark), .r_full(r2_full),
        .o_clk0(o2_clk0), .o_clk1(o2_clk1), .o_dio(o2_dio), .o_oe(o2_oe), .o_tdi(),
        .i_dio0(i2_dio0), .i_dio1(i2_dio1), .i_tdo0(1'b0), .i_tdo1(1'b0),
        .pin_we(), .pin_wd(), .idle(idle2_e), .err(err2_e));
    sync2 #(2) s_s2 (.clk(clk), .d({err2_e, idle2_e}), .q({err2, idle2}));
    // results: FIFO across to the system clock, head register as for the UART
    wire        r2_empty;
    wire [31:0] r2_rd;
    wire [8:0]  r2_level;
    reg  [31:0] r2_head = 0;
    reg         r2_hv = 1'b0, r2_pre = 1'b0;
    wire        r2_take = rr_stb && rr_addr == 8'h2E && r2_hv;
    wire        r2_pop = !r2_empty && !r2_pre && (!r2_hv || r2_take);
    afifo #(.DW(32), .AW(8)) f_r2 (.wclk(clk_e), .we(r2_we), .wd(r2_wd), .wfull(r2_full),
        .wafull(), .wovf(), .rclk(clk), .re(r2_pop), .rd(r2_rd), .rempty(r2_empty),
        .rlevel(r2_level), .rfree(), .rflush(1'b0));
    always @(posedge clk) begin
        r2_pre <= r2_pop;
        if (r2_take) r2_hv <= 1'b0;
        if (r2_pre) begin r2_head <= r2_rd; r2_hv <= 1'b1; end
        if (rst) begin r2_hv <= 1'b0; r2_pre <= 1'b0; end
    end

    // --- Registers ----------------------------------------------------------------------------
    always @(posedge clk) begin
        if (w) case (rw_addr)
            8'h20: compress <= rw_data[0];
            8'h24: sdiv     <= rw_data[19:0];
            8'h28: qdiv     <= rw_data[15:0] < 2 ? 16'd2 : rw_data[15:0];
            8'h29: duty     <= rw_data[7:0];
            8'h2A: begin bz_half <= rw_data[15:0]; bz_c <= 0; end
            8'h2B: begin led_pass <= rw_data[0]; rst_req <= rw_data[1]; end
            8'h2C: s2_div   <= rw_data[15:0] == 0 ? 16'd1 : rw_data[15:0];
            8'h2D: s2_cfg   <= rw_data;
            default: ;
        endcase
        if (rst) begin compress <= 1'b0; rst_req <= 1'b0; end
    end

    always @* case (rr_addr)
        8'h20: rd = {31'd0, compress};
        8'h21: rd = up_in;
        8'h22: rd = up_out;
        8'h24: rd = {12'd0, sdiv};
        8'h25: rd = {21'd0, urx_ovf_s, urx_head[8], urx_hv, urx_head[7:0]};
        8'h27: rd = {16'd0, i_rx, 6'd0, i_ack, i_busy};
        8'h28: rd = {16'd0, qdiv};
        8'h29: rd = {24'd0, duty};
        8'h2A: rd = {16'd0, bz_half};
        8'h2B: rd = {22'd0, present_n, go, 6'd0, rst_req, led_pass};
        8'h2C: rd = {16'd0, s2_div};
        8'h2D: rd = s2_cfg;
        8'h2E: rd = r2_head;
        8'h2F: rd = {21'd0, err2, idle2, r2_level + r2_hv};
        default: rd = 32'd0;
    endcase
endmodule
