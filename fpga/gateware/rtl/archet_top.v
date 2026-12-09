// Archet gateware (protocol: docs/protocol.md, design notes: fpga/gateware/README.md).
// Written against the iCE40 primitives (iCE40UP5K-SG48, pins: hardware/fpga-pins.csv);
// the target is the Spartan-6 XC6SLX9 through port/xc6s (XC6S define).
//
// Clock domains:
//   refclk   50 MHz, FPGA_REFCLK (MCO2 of the MCU): SWD / JTAG engine (SWCLK up to
//            50 MHz by the DDR output register of its pin)
//   clk      25 MHz, refclk / 2 in the fabric on a global buffer, system clock:
//            registers, time base, uplink former, SPRAM FIFOs, raw IOs, UART, SWO
//            packer. Crossings with refclk go through FIFOs, toggles and snapshots.
//   clk_s    137.5 MHz (PLL), SWO sampling, DDR: 275 MS/s
//   clk_r    68.75 MHz (PLL, GENCLK_HALF), SWO decoders
//   qspi_clk up to 50 MHz, MCU link, runs only during transactions
`ifndef NM
`define NM 0
`endif
// Address bits of one block of the SWO stream FIFO (two blocks): the Spartan-6 has block
// RAM to spare for 8 k words each (32 KB), the iCE40 SPRAM holds 16 k.
`ifndef SWO_AW
`ifdef XC6S
`define SWO_AW 13
`else
`define SWO_AW 14
`endif
`endif
`ifndef NR
`define NR 4
`endif
module archet_top (
    // MCU link
    input  wire        qspi_clk,
    input  wire        qspi_ncs,
    inout  wire [3:0]  qspi_io,
    output wire        fpga_irq,
    input  wire        pps,
    input  wire        refclk,
    // shield
    output wire        sync_out,
    input  wire        sync_in,
    inout  wire [15:0] shield_io,
    output wire        shield_oe_n,
    // target (3.3 V side of the translators)
    input  wire        tgt_uart_rx,
    output wire        tgt_uart_tx,
    output wire        tgt_io0,
    output wire        tgt_nrst,
    input  wire        tgt_swo,
    output wire        tgt_tdi,
    output wire        tgt_swdio_dir,
    output wire        tgt_swclk,
    inout  wire        tgt_swdio,
    // user interface
    output wire        led_link,
    output wire        led_spare
);
    // =====================================================================================
    // Clocks and reset
    // =====================================================================================
    // The two-output PLL (SB_PLL40_2F_CORE) routes its port B through the input path of
    // the IO cell of pin 37 (SHIELD_IO7), which would then be output only. The
    // one-output PLL leaves it free: clk_r is divided in the fabric and put on a global
    // buffer; the SWO deserialiser finds its phase against clk_s by itself.
`ifdef XC6S
    // Spartan-6: the PLL gives all four clocks, phase-aligned. Fabric dividers skew
    // their clock by ~4.5 ns against the source and fail hold on the crossings.
    wire clk_e, clk, clk_s, clk_r, locked;
    xc6s_clocks pll (.REFERENCECLK(refclk), .CLK_E(clk_e), .CLK_SYS(clk), .CLK_S(clk_s),
        .CLK_R(clk_r), .LOCK(locked));
`else
    wire clk_e = refclk;                    // SWD engine
    wire clk;                               // system, 25 MHz
    wire clk_s, clk_r, locked;
    reg  clk_ff = 1'b0;
    always @(posedge clk_e) clk_ff <= ~clk_ff;
`ifdef SIM
    assign #3 clk = clk_ff;
`else
    SB_GB gb_sys (.USER_SIGNAL_TO_GLOBAL_BUFFER(clk_ff), .GLOBAL_BUFFER_OUTPUT(clk));
`endif
`ifdef SIM
    sim_pll pll (.REFERENCECLK(refclk), .PLLOUTGLOBAL(clk_s), .LOCK(locked));
`else
    SB_PLL40_CORE #(
        .FEEDBACK_PATH("SIMPLE"),
        .PLLOUT_SELECT("GENCLK"),
        .DIVR(4'd0), .DIVF(7'd10), .DIVQ(3'd2), .FILTER_RANGE(3'd4)
    ) pll (
        .REFERENCECLK(refclk), .RESETB(1'b1), .BYPASS(1'b0),
        .PLLOUTGLOBAL(clk_s), .LOCK(locked));
`endif
    reg clk_r_ff = 1'b0;
    always @(posedge clk_s) clk_r_ff <= ~clk_r_ff;
`ifdef SIM
    assign #3.5 clk_r = clk_r_ff;           // clock-to-out, routing and global buffer
`else
    SB_GB gb_r (.USER_SIGNAL_TO_GLOBAL_BUFFER(clk_r_ff), .GLOBAL_BUFFER_OUTPUT(clk_r));
`endif
`endif
    reg [3:0] por = 4'hF;
    always @(posedge clk) if (por != 0) por <= por - 1'b1;
    wire rst = por != 0;
    wire rst_e;
    sync2 #(1) s_rst (.clk(clk_e), .d(rst), .q(rst_e));

    // =====================================================================================
    // MCU link
    // =====================================================================================
    wire [3:0] q_din_r, q_din_f, q_dout_r, q_dout_f;
    wire       q_oe;
    genvar g;
    generate for (g = 0; g < 4; g = g + 1) begin : g_qio
        SB_IO #(.PIN_TYPE(6'b1000_00)) io (
            .PACKAGE_PIN(qspi_io[g]), .INPUT_CLK(qspi_clk), .OUTPUT_CLK(qspi_clk),
            .CLOCK_ENABLE(1'b1), .OUTPUT_ENABLE(q_oe),
            .D_OUT_0(q_dout_r[g]), .D_OUT_1(q_dout_f[g]), .D_IN_0(q_din_r[g]), .D_IN_1(q_din_f[g]));
    end endgenerate

    wire        ds_we;
    wire [1:0]  ds_id;
    wire [7:0]  ds_data;
    wire [10:0] bb_raddr;
    wire [7:0]  bb_rdata;
    wire [1:0]  blk_wgray, blk_rgray, blk_rgray_s;
    wire        ncs_s, rw_stb, rr_stb, rr_valid;
    wire [7:0]  rw_addr, rr_addr;
    wire [31:0] rw_data, rr_data;
    qspi_slave #(.DUMMY(13)) qspi (
        .qclk(qspi_clk), .ncs(qspi_ncs), .din_r(q_din_r), .din_f(q_din_f), .dout_r(q_dout_r),
        .dout_f(q_dout_f), .oe(q_oe), .ds_we(ds_we), .ds_id(ds_id), .ds_data(ds_data),
        .bb_raddr(bb_raddr), .bb_rdata(bb_rdata), .blk_wgray(blk_wgray), .blk_rgray(blk_rgray),
        .sclk(clk), .ncs_s(ncs_s), .rw_stb(rw_stb), .rw_addr(rw_addr), .rw_data(rw_data),
        .rr_stb(rr_stb), .rr_addr(rr_addr), .rr_valid(rr_valid), .rr_data(rr_data),
        .blk_rgray_s(blk_rgray_s));

    // Downlink FIFOs: 0 SWD commands, 1 UART TX
    wire       c_empty, c_re, c_flush, c_ovf, c_ovf_q;
    wire [7:0] c_rd;
    wire [11:0] c_free_e, c_free;
    afifo #(.DW(8), .AW(11)) f_cmd (
        .wclk(qspi_clk), .we(ds_we && ds_id == 2'd0), .wd(ds_data), .wfull(), .wovf(c_ovf_q),
        .rclk(clk_e), .re(c_re), .rd(c_rd), .rempty(c_empty), .rlevel(), .rfree(c_free_e),
        .rflush(c_flush));
    snapshot #(12) s_cfree (.sclk(clk_e), .d(c_free_e), .dclk(clk), .q(c_free));
    sync2 #(1) s_covf (.clk(clk), .d(c_ovf_q), .q(c_ovf));
    wire       ut_empty, ut_re;
    wire [7:0] ut_rd;
    wire [9:0] ut_free;
    afifo #(.DW(8), .AW(9)) f_utx (
        .wclk(qspi_clk), .we(ds_we && ds_id == 2'd1), .wd(ds_data), .wfull(), .wovf(),
        .rclk(clk), .re(ut_re), .rd(ut_rd), .rempty(ut_empty), .rlevel(), .rfree(ut_free),
        .rflush(1'b0));

    // =====================================================================================
    // Registers, time base
    // =====================================================================================
    wire [47:0] now;
    wire        tick_us, armed, safe, wdog_exp, pins_we, io_wr;
    wire [15:0] block_timeout, swd_div, status;
    wire [31:0] swd_cfg, swo_cfg, swo_manch, io_rd;
    wire [14:0] swo_period;
    wire [19:0] uart_div;
    wire [1:0]  leds;
    wire        sync_out_reg;
    wire [7:0]  control;
    wire [3:0]  pins_wd;
    wire [5:0]  io_waddr, io_raddr;
    wire [17:0] a0, a1;                     // raw IOs, SYNC_IN, PPS samples
    reg  [17:0] a0q, a1q;
    regs regs (
        .clk(clk), .rst(rst), .rw_stb(rw_stb), .rw_addr(rw_addr), .rw_data(rw_data),
        .rr_stb(rr_stb), .rr_addr(rr_addr), .rr_valid(rr_valid), .rr_data(rr_data),
        .now(now), .tick_us(tick_us), .pps_s({a1q[17], a0q[17]}), .sync_s({a1q[16], a0q[16]}),
        .status_in(status), .block_timeout(block_timeout), .swd_div(swd_div), .swd_cfg(swd_cfg),
        .swo_cfg(swo_cfg), .swo_period(swo_period), .swo_manch(swo_manch), .uart_div(uart_div),
        .leds(leds), .sync_out_reg(sync_out_reg), .control(control), .pins_we(pins_we),
        .pins_wd(pins_wd), .armed(armed), .safe(safe), .wdog_exp(wdog_exp),
        .io_wr(io_wr), .io_waddr(io_waddr), .io_raddr(io_raddr), .io_rd(io_rd));
    // control pulses
    wire clr_flags = control[0], swd_clear = control[1], swd_abort = control[2];
    wire flush_swd = control[3], flush_swo = control[4], flush_evt = control[5], flush_urx = control[6];

    // =====================================================================================
    // SWD / JTAG engine
    // =====================================================================================
    wire swclk0, swclk1, dio_o, dio_oe, tdi_o, dio_i0, dio_i1, tdo_q, tdo_s;
    wire r_we, r_mark, r_full, e_pin_we, swd_idle_e, swd_err_e, swd_idle, swd_err;
    wire [31:0] r_wd;
    wire [3:0]  e_pin_wd;
    // configuration: static while the engine runs, read across the clock domains
    wire [15:0] e_div = swd_div;
    wire [31:0] e_cfg = swd_cfg;
    reg  [5:0]  e_pre = 0;
    reg         e_tick = 1'b0;
    always @(posedge clk_e) begin
        e_pre  <= e_pre == 6'd49 ? 6'd0 : e_pre + 1'b1;
        e_tick <= e_pre == 6'd49;
    end
    wire e_clear, e_abort;
    pulse_cdc p_clear (.sclk(clk), .p(swd_clear), .dclk(clk_e), .q(e_clear));
    pulse_cdc p_abort (.sclk(clk), .p(swd_abort), .dclk(clk_e), .q(e_abort));
`ifndef NO_SWD
    swd_engine swd (
        .clk(clk_e), .rst(rst_e), .cfg_div(e_div), .cfg_sdly(e_cfg[5:0]), .cfg_trn(e_cfg[7:6]),
        .cfg_mode(e_cfg[9:8]), .cfg_dataph(e_cfg[10]), .cfg_retry(e_cfg[23:16]),
        .cfg_idle(e_cfg[29:24]), .tick_us(e_tick), .clear_err(e_clear), .abort(e_abort),
        .c_empty(c_empty), .c_re(c_re), .c_rd(c_rd),
        .r_we(r_we), .r_wd(r_wd), .r_mark(r_mark), .r_full(r_full),
        .o_clk0(swclk0), .o_clk1(swclk1), .o_dio(dio_o), .o_oe(dio_oe), .o_tdi(tdi_o),
        .i_dio0(dio_i0), .i_dio1(dio_i1), .i_tdo(tdo_s), .pin_we(e_pin_we), .pin_wd(e_pin_wd),
        .idle(swd_idle_e), .err(swd_err_e));
`else
    assign c_re = 1'b0; assign r_we = 1'b0; assign r_wd = 0; assign r_mark = 1'b0;
    assign swclk0 = 1'b1; assign swclk1 = 1'b1; assign dio_o = 1'b0; assign dio_oe = 1'b0;
    assign tdi_o = 1'b0; assign e_pin_we = 1'b0; assign e_pin_wd = 0;
    assign swd_idle_e = 1'b1; assign swd_err_e = 1'b0;
`endif
    assign c_flush = e_abort;
    sync2 #(1) s_tdo (.clk(clk_e), .d(tdo_q), .q(tdo_s));
    sync2 #(2) s_est (.clk(clk), .d({swd_err_e, swd_idle_e}), .q({swd_err, swd_idle}));

    SB_IO #(.PIN_TYPE(6'b0100_01)) io_swclk (.PACKAGE_PIN(tgt_swclk), .OUTPUT_CLK(clk_e),
        .CLOCK_ENABLE(1'b1), .D_OUT_0(swclk0), .D_OUT_1(swclk1));
    SB_IO #(.PIN_TYPE(6'b1101_00)) io_swdio (.PACKAGE_PIN(tgt_swdio), .INPUT_CLK(clk_e),
        .OUTPUT_CLK(clk_e), .CLOCK_ENABLE(1'b1), .OUTPUT_ENABLE(dio_oe), .D_OUT_0(dio_o),
        .D_IN_0(dio_i0), .D_IN_1(dio_i1));
    // TGT_SWDIO_DIR (pin 34) shares its IO tile with SHIELD_IO7 (system clock): driven by a
    // fabric register that switches with the OE register of the SWDIO cell.
    reg dir_q = 1'b0;
    always @(posedge clk_e) dir_q <= dio_oe;
    SB_IO #(.PIN_TYPE(6'b0110_01)) io_dir (.PACKAGE_PIN(tgt_swdio_dir), .D_OUT_0(dir_q));
    SB_IO #(.PIN_TYPE(6'b0101_01)) io_tdi (.PACKAGE_PIN(tgt_tdi), .OUTPUT_CLK(clk_e),
        .CLOCK_ENABLE(1'b1), .D_OUT_0(tdi_o));

    // Results: 32-bit words (and the MARK flag) to the system clock, then two 16-bit
    // words each into the SPRAM FIFO of uplink stream 0, committed together; a MARK
    // flushes the stream once written.
    wire        rr_empty;
    wire [32:0] rr_rd;
    reg         rr_re = 1'b0, rr_v = 1'b0, mv_we = 1'b0, mv_hi = 1'b0, mv_mark = 1'b0;
    reg  [31:0] mv_w;
    wire        r_ready;
    wire [15:0] res_free;
    afifo #(.DW(33), .AW(8), .COUNTS(0)) f_rcdc (
        .wclk(clk_e), .we(r_we), .wd({r_mark, r_wd}), .wfull(r_full), .wovf(),
        .rclk(clk), .re(rr_re), .rd(rr_rd), .rempty(rr_empty), .rlevel(), .rfree(),
        .rflush(1'b0));
    reg r_flush = 1'b0;
    always @(posedge clk) begin
        rr_re   <= 1'b0;
        rr_v    <= rr_re;
        r_flush <= 1'b0;
        if (rr_v) begin mv_w <= rr_rd[31:0]; mv_mark <= rr_rd[32]; mv_we <= 1'b1; mv_hi <= 1'b0; end
        else if (mv_we && r_ready) begin
            if (mv_hi) begin mv_we <= 1'b0; r_flush <= mv_mark; end
            mv_hi <= ~mv_hi;
        end
        // Stream FIFO full: results wait in f_rcdc, which stalls the engine when full.
        if (!rr_empty && !rr_re && !rr_v && !mv_we && res_free >= 16'd4) rr_re <= 1'b1;
        if (rst) begin mv_we <= 1'b0; rr_v <= 1'b0; end
    end
    wire [15:0] l0, rd0;
    wire        pop0, rv0;
    spram_fifo #(.NB(1)) f_res (
        .clk(clk), .rst(rst || flush_swd), .we(mv_we), .wslot_we(1'b0), .wslot(2'd0),
        .wd(mv_hi ? mv_w[31:16] : mv_w[15:0]), .wready(r_ready), .wreserve(1'b0),
        .wcommit(mv_hi), .wfree(res_free), .pop(pop0), .rvalid(rv0), .rd(rd0), .level(l0));
    reg [2:0] r_flush_d = 0;
    always @(posedge clk) r_flush_d <= {r_flush_d[1:0], r_flush};

    // Engine PINS commands to the system clock (a few us apart at most once per command)
    wire e_pin_we_s;
    reg  [3:0] e_pin_wd_h = 0;
    always @(posedge clk_e) if (e_pin_we) e_pin_wd_h <= e_pin_wd;
    pulse_cdc p_pins (.sclk(clk_e), .p(e_pin_we), .dclk(clk), .q(e_pin_we_s));

    // Target pins: registers, engine PINS command and rules; active high (2N7002)
    reg nrst_q = 1'b0, io0_q = 1'b0;
    wire t_we;
    wire [3:0] t_wd;
    always @(posedge clk) begin
        if (pins_we)  begin if (pins_wd[2]) nrst_q <= pins_wd[0]; if (pins_wd[3]) io0_q <= pins_wd[1]; end
        if (e_pin_we_s) begin if (e_pin_wd_h[2]) nrst_q <= e_pin_wd_h[0]; if (e_pin_wd_h[3]) io0_q <= e_pin_wd_h[1]; end
        if (t_we)     begin if (t_wd[2]) nrst_q <= t_wd[0]; if (t_wd[3]) io0_q <= t_wd[1]; end
        if (rst) begin nrst_q <= 1'b0; io0_q <= 1'b0; end
    end
    SB_IO #(.PIN_TYPE(6'b0101_01)) io_nrst (.PACKAGE_PIN(tgt_nrst), .OUTPUT_CLK(clk),
        .CLOCK_ENABLE(1'b1), .D_OUT_0(nrst_q));
    SB_IO #(.PIN_TYPE(6'b0101_01)) io_io0 (.PACKAGE_PIN(tgt_io0), .OUTPUT_CLK(clk),
        .CLOCK_ENABLE(1'b1), .D_OUT_0(io0_q));

    // =====================================================================================
    // SWO
    // =====================================================================================
    wire swo_r, swo_f;
    SB_IO #(.PIN_TYPE(6'b0000_00)) io_swo (.PACKAGE_PIN(tgt_swo), .INPUT_CLK(clk_s),
        .CLOCK_ENABLE(1'b1), .D_IN_0(swo_r), .D_IN_1(swo_f));
    wire        s_re, s_empty, s_ovf;
    wire [31:0] s_rd;
    wire [15:0] tgray = now[15:0] ^ (now[15:0] >> 1);
`ifndef NO_SWO
    swo_path swo (
        .clk_s(clk_s), .clk_r(clk_r), .locked(locked), .d_rise(swo_r), .d_fall(swo_f),
        .tdo_q(tdo_q), .sclk(clk), .mode(swo_cfg[1:0]), .period(swo_period),
        .m_t15(swo_manch[11:0]), .m_t25(swo_manch[27:16]), .m_pol(swo_cfg[2]),
        .runs_max(swo_cfg[23:16]), .tgray(tgray), .re(s_re), .rd(s_rd), .rempty(s_empty),
        .ovf(s_ovf), .flush(flush_swo));
    wire        p_we, p_wslot_we, p_wready, p_wreserve, p_wcommit, p_lost;
    wire [1:0]  p_wslot;
    wire [15:0] p_wd, p_wfree, l1, rd1;
    wire        pop1, rv1;
    swo_packer pack (
        .clk(clk), .rst(rst || flush_swo), .now(now[31:0]), .gap(swo_cfg[15:8]), .re(s_re),
        .rd(s_rd), .rempty(s_empty), .we(p_we), .wslot_we(p_wslot_we), .wslot(p_wslot),
        .wd(p_wd), .wready(p_wready), .wreserve(p_wreserve), .wcommit(p_wcommit),
        .wfree(p_wfree), .lost(p_lost));
`else
    assign tdo_q = 1'b0; assign s_ovf = 1'b0; assign p_we = 1'b0; assign p_wslot_we = 1'b0;
    assign p_wslot = 0; assign p_wd = 0; assign p_wreserve = 1'b0; assign p_wcommit = 1'b0;
    assign p_lost = 1'b0;
`endif

    spram_fifo #(.NB(2), .RES(1), .BW(`SWO_AW)) f_swo (
        .clk(clk), .rst(rst || flush_swo), .we(p_we), .wslot_we(p_wslot_we), .wslot(p_wslot),
        .wd(p_wd), .wready(p_wready), .wreserve(p_wreserve), .wcommit(p_wcommit),
        .wfree(p_wfree), .pop(pop1), .rvalid(rv1), .rd(rd1), .level(l1));

    // =====================================================================================
    // Target UART
    // =====================================================================================
    wire        u_we, utx;
    wire [15:0] u_wd;
    wire        urx_pin;
    SB_IO #(.PIN_TYPE(6'b0000_01)) io_urx (.PACKAGE_PIN(tgt_uart_rx), .D_IN_0(urx_pin));
`ifndef NO_UART
    uart uart (
        .clk(clk), .rst(rst), .div(uart_div), .t_empty(ut_empty), .t_re(ut_re), .t_rd(ut_rd),
        .tx(utx), .rx_pin(urx_pin), .r_we(u_we), .r_wd(u_wd));
`else
    assign ut_re = 1'b0; assign utx = 1'b1; assign u_we = 1'b0; assign u_wd = 0;
`endif

    SB_IO #(.PIN_TYPE(6'b0101_01)) io_utx (.PACKAGE_PIN(tgt_uart_tx), .OUTPUT_CLK(clk),
        .CLOCK_ENABLE(1'b1), .D_OUT_0(utx));
    wire [8:0]  l3;
    wire [15:0] rd3;
    wire        pop3, u_ovf;
    reg         rv3 = 1'b0;
    sfifo #(.DW(16), .AW(8)) f_urx (
        .clk(clk), .rst(rst || flush_urx), .we(u_we), .wd(u_wd), .full(), .ovf(u_ovf),
        .re(pop3), .rd(rd3), .empty(), .level(l3));
    always @(posedge clk) rv3 <= pop3;

    // =====================================================================================
    // Raw IOs
    // =====================================================================================
    wire [15:0] o_val, o_oe;
    wire        rule_sync, e_we, e_lost, e_full;
    wire [31:0] e_wd;
    wire [8:0]  e_level;
    generate for (g = 0; g < 16; g = g + 1) begin : g_sio
        SB_IO #(.PIN_TYPE(6'b1101_00)) io (
            .PACKAGE_PIN(shield_io[g]), .INPUT_CLK(clk), .OUTPUT_CLK(clk), .CLOCK_ENABLE(1'b1),
            .OUTPUT_ENABLE(o_oe[g] && armed), .D_OUT_0(o_val[g]), .D_IN_0(a0[g]), .D_IN_1(a1[g]));
    end endgenerate
    SB_IO #(.PIN_TYPE(6'b0000_00)) io_syncin (.PACKAGE_PIN(sync_in), .INPUT_CLK(clk),
        .CLOCK_ENABLE(1'b1), .D_IN_0(a0[16]), .D_IN_1(a1[16]));
    SB_IO #(.PIN_TYPE(6'b0000_00)) io_pps (.PACKAGE_PIN(pps), .INPUT_CLK(clk),
        .CLOCK_ENABLE(1'b1), .D_IN_0(a0[17]), .D_IN_1(a1[17]));
    always @(posedge clk) begin a0q <= a0; a1q <= a1; end
`ifndef NO_RAWIO
    rawio #(.NM(`NM), .NR(`NR)) rio (
        .clk(clk), .rst(rst), .now(now), .tick_us(tick_us), .a0(a0), .a1(a1), .safe(safe), .armed(armed),
        .wr_stb(io_wr), .wr_addr(io_waddr), .wr_data(rw_data), .rd_addr(io_raddr), .rd_data(io_rd),
        .o_val(o_val), .o_oe(o_oe), .sync_out(rule_sync), .t_we(t_we), .t_wd(t_wd),
        .e_we(e_we), .e_wd(e_wd), .e_full(e_full), .e_level(e_level), .e_lost(e_lost));
`else
    assign io_rd = 0; assign o_val = 0; assign o_oe = 0; assign rule_sync = 1'b0;
    assign t_we = 1'b0; assign t_wd = 0; assign e_we = 1'b0; assign e_wd = 0; assign e_lost = 1'b0;
`endif

    // SYNC_OUT shares its IO tile with a QSPI pin (other clock): output not registered in\n    // the IO cell, driven by a fabric register.
    reg sync_out_q = 1'b0;
    always @(posedge clk) sync_out_q <= rule_sync ^ sync_out_reg;
    SB_IO #(.PIN_TYPE(6'b0110_01)) io_syncout (.PACKAGE_PIN(sync_out), .D_OUT_0(sync_out_q));

    // Event records: staging FIFO (EBR), then 2 words each into SPRAM, committed together.
    wire        es_empty;
    wire [31:0] es_rd;
    reg         es_re = 1'b0, es_v = 1'b0, ev_hi = 1'b0, ev_we = 1'b0;
    reg  [31:0] ev_w;
    wire        ev_ready;
    wire [15:0] evt_free;
    sfifo #(.DW(32), .AW(8)) f_es (
        .clk(clk), .rst(rst || flush_evt), .we(e_we), .wd(e_wd), .full(e_full), .ovf(),
        .re(es_re), .rd(es_rd), .empty(es_empty), .level(e_level));
    always @(posedge clk) begin
        es_re <= 1'b0;
        es_v  <= es_re;
        if (es_v) begin ev_w <= es_rd; ev_we <= 1'b1; ev_hi <= 1'b0; end
        else if (ev_we && ev_ready) begin
            if (ev_hi) ev_we <= 1'b0;
            ev_hi <= ~ev_hi;
        end
        // Stream FIFO full: records wait in the staging FIFO; when it fills too, the
        // capture drops records, flags the loss and resynchronises (rawio).
        if (!es_empty && !es_re && !es_v && !ev_we && evt_free >= 16'd4) es_re <= 1'b1;
        if (rst || flush_evt) begin ev_we <= 1'b0; es_v <= 1'b0; end
    end
    wire [15:0] l2, rd2;
    wire        pop2, rv2;
    spram_fifo #(.NB(1)) f_evt (
        .clk(clk), .rst(rst || flush_evt), .we(ev_we), .wslot_we(1'b0), .wslot(2'd0),
        .wd(ev_hi ? ev_w[31:16] : ev_w[15:0]), .wready(ev_ready), .wreserve(1'b0),
        .wcommit(ev_hi), .wfree(evt_free), .pop(pop2), .rvalid(rv2), .rd(rd2), .level(l2));

    // =====================================================================================
    // Uplink
    // =====================================================================================
    reg  swo_ovf_s = 0, evt_lost_s = 0, urx_ovf_s = 0, cmd_ovf_s = 0;
    always @(posedge clk) begin
        if (s_ovf || p_lost) swo_ovf_s <= 1'b1;
        if (e_lost) evt_lost_s <= 1'b1;
        if (u_ovf) urx_ovf_s <= 1'b1;
        if (c_ovf) cmd_ovf_s <= 1'b1;
        if (clr_flags) begin swo_ovf_s <= 1'b0; evt_lost_s <= 1'b0; urx_ovf_s <= 1'b0; cmd_ovf_s <= 1'b0; end
    end
    wire [7:0] flags = {cmd_ovf_s, wdog_exp, !armed, swd_idle, swd_err, urx_ovf_s, evt_lost_s, swo_ovf_s};
    wire [9:0]  bb_waddr;
    wire [15:0] bb_wd;
    wire        bb_we, irq;
    uplink #(.NS(4)) up (
        .clk(clk), .rst(rst), .tick_us(tick_us), .timeout_us(block_timeout),
        .level({7'd0, l3, l2, l1, l0}), .pop({pop3, pop2, pop1, pop0}),
        .rvalid({rv3, rv2, rv1, rv0}), .rdata({rd3, rd2, rd1, rd0}),
        .flush({1'b0, 1'b0, 1'b0, r_flush_d[2]}), .flags(flags),
        .info_a({4'd0, c_free}), .info_b({6'd0, ut_free}),
        .bb_we(bb_we), .bb_waddr(bb_waddr), .bb_wd(bb_wd), .blk_wgray(blk_wgray),
        .blk_rgray_s(blk_rgray_s), .irq(irq));
    block_buf bb (.wclk(clk), .we(bb_we), .waddr(bb_waddr), .wd(bb_wd), .rclk(qspi_clk),
        .raddr(bb_raddr), .rd(bb_rdata));
    SB_IO #(.PIN_TYPE(6'b0101_01)) io_irq (.PACKAGE_PIN(fpga_irq), .OUTPUT_CLK(clk),
        .CLOCK_ENABLE(1'b1), .D_OUT_0(irq));
    assign status = {6'd0, irq, locked, flags};

    // =====================================================================================
    // Shield enable and LEDs: current sinks of the RGB pins. RGB0 sinks (OE_N low) only
    // while armed; unconfigured or disarmed, R29 pulls it high: drivers off.
    // =====================================================================================
`ifdef SIM
    assign shield_oe_n = armed ? 1'b0 : 1'bz;
    assign led_link  = leds[0] ? 1'b0 : 1'bz;
    assign led_spare = leds[1] ? 1'b0 : 1'bz;
`else
    SB_RGBA_DRV #(
        .CURRENT_MODE("0b1"),
        .RGB0_CURRENT("0b000001"),
        .RGB1_CURRENT("0b000011"),
        .RGB2_CURRENT("0b000011")
    ) rgb (
        .CURREN(1'b1), .RGBLEDEN(1'b1),
        .RGB0PWM(armed), .RGB1PWM(leds[0]), .RGB2PWM(leds[1]),
        .RGB0(shield_oe_n), .RGB1(led_link), .RGB2(led_spare));
`endif
endmodule
