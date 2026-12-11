// Archet gateware (protocol: docs/protocol.md, design notes: fpga/gateware/README.md).
// Written against the iCE40 primitives (SB_IO cells, simulated with the yosys models);
// the target is the Spartan-6 XC6SLX9 through port/xc6s (XC6S define), pins in
// hardware/fpga-io-xc6s.csv.
//
// Clock domains:
//   clk_e    50 MHz, SWD / JTAG engine (SWCLK up to 50 MHz by the DDR output register
//            of its pin; SWDIO and TDO sampled by DDR input registers)
//   clk      25 MHz, system clock: registers, time base, uplink former, stream FIFOs,
//            raw IOs, UART, SWO packer. Crossings with clk_e go through FIFOs, toggles
//            and snapshots.
//   clk_s    137.5 MHz (PLL), SWO sampling, DDR: 275 MS/s
//   clk_r    68.75 MHz (PLL), SWO decoders
//   qspi_clk up to 50 MHz, MCU link, runs only during transactions
// On the Spartan-6 the PLL gives the first four from FPGA_REFCLK (50 MHz).
`ifndef NM
`define NM 0
`endif
// Address bits of one block of the SWO stream FIFO (two blocks): the Spartan-6 and the
// ECP5 have block RAM to spare for 8 k words each (32 KB), the iCE40 SPRAM holds 16 k.
`ifndef SWO_AW
`ifdef XC6S
`define SWO_AW 13
`elsif ECP5
`define SWO_AW 13
`else
`define SWO_AW 14
`endif
`endif
`ifndef NR
`define NR 4
`endif
// ECP5 (variant F-cs6 of the board study): FMC link instead of the QSPI, no Pmod, NSH
// shield IOs, shield services (UART, I2C, second SWD port, reset, presence) and the user
// interface (LED_STATUS, LED_PASS, BUZZER, GO) on the FPGA.
`ifdef ECP5
`define PLL4
`ifndef NSH
`define NSH 26
`endif
`else
`define NSH 32
`endif
`ifdef XC6S
`define PLL4
`endif
module archet_top (
    // MCU link
`ifdef ECP5
    input  wire        fmc_clk,
    input  wire        fmc_ne,
    input  wire        fmc_nl,
    input  wire        fmc_noe,
    input  wire        fmc_nwe,
    inout  wire [15:0] fmc_ad,
    output wire        fmc_nwait,
`else
    input  wire        qspi_clk,
    input  wire        qspi_ncs,
    inout  wire [3:0]  qspi_io,
`endif
    output wire        fpga_irq,
    input  wire        pps,
    input  wire        refclk,
    // shield
    output wire        sync_out,
    input  wire        sync_in,
    inout  wire [`NSH-1:0] shield_io,
    output wire        shield_oe_n,
`ifdef ECP5
    output wire        shield_uart_tx,     // shield UART, driven by the FPGA
    input  wire        shield_uart_rx,
    inout  wire        shield_sda,         // shield I2C (open drain)
    inout  wire        shield_scl,
    output wire        shield_swclk,       // second SWD port (shield MCU)
    inout  wire        shield_swdio,
    output wire        shield_reset_n,     // open drain
    input  wire        shield_present_n,
`else
    input  wire        shield_uart_tx,     // listened to, timestamped
    input  wire        shield_uart_rx,
`endif
    // field bus, listened to
    input  wire        field_rx,
    input  wire        field_tx,
    input  wire        rs485_de,
`ifndef ECP5
    // Pmod ports: A on 7:0, B on 15:8
    inout  wire [15:0] pmod_io,
    output wire        pmod_en,
    input  wire        pmod_flt_n,
`endif
    // handler port (optocouplers)
    input  wire [1:0]  handler_in,
    output wire [3:0]  handler_out,
    // target (3.3 V side of the translators)
    input  wire        tgt_uart_rx,
    output wire        tgt_uart_tx,
    output wire        tgt_uart_dir,
    output wire        tgt_io0,
    output wire        tgt_nrst,
    input  wire        tgt_nrst_in,
    input  wire        tgt_swo,
    input  wire        tgt_tdo,
    input  wire        tgt_rtck,           // wired, no logic yet
    output wire        tgt_tdi,
    output wire        tgt_out_dir,
    output wire        tgt_swdio_dir,
    output wire        tgt_swclk,
    inout  wire        tgt_swdio,
    input  wire        tgt_detect_n,
    // user interface
`ifdef ECP5
    output wire        led_status,         // PWM
    output wire        led_pass,
    output wire        buzzer,             // PWM
    input  wire        go,
`endif
    output wire        led_link,
    output wire        led_spare
);
    // =====================================================================================
    // Clocks and reset
    // =====================================================================================
`ifdef PLL4
    // Spartan-6 and ECP5: the PLL gives all four clocks, phase-aligned (port/*/cells.v).
    // Fabric dividers skew their clock by ~4.5 ns against the source and fail hold on
    // the crossings.
    wire clk_e, clk, clk_s, clk_r, locked;
    pll_clocks pll (.REFERENCECLK(refclk), .CLK_E(clk_e), .CLK_SYS(clk), .CLK_S(clk_s),
        .CLK_R(clk_r), .LOCK(locked));
`else
    // iCE40 (simulation): clk_e is refclk, clk divided in the fabric, clk_s from the
    // one-output PLL, clk_r divided in the fabric.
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
    genvar g;
    wire [10:0] bb_raddr;
    wire [7:0]  bb_rdata;
    wire [1:0]  blk_wgray, blk_rgray_s;
    wire        rw_stb, rr_stb, rr_valid;
    wire [7:0]  rw_addr, rr_addr;
    wire [31:0] rw_data, rr_data;
    wire        c_empty, c_re, c_flush, c_ovf;
    wire [7:0]  c_rd;
    wire [11:0] c_free;
    wire        ut_empty, ut_re;
    wire [7:0]  ut_rd;
    wire [9:0]  ut_free;
`ifdef ECP5
    // FMC, 16 bits multiplexed, synchronous, NWAIT (fmc_slave.v). FMC_CLK on a PCLK pin,
    // the fabric of the link on it; inputs in the input registers of the pins, AD and
    // NWAIT driven by their output registers (AD enable straight to the buffer).
`ifdef FMC_PLL
    // FMC_CLK through the second PLL (zero delay: clock-to-out 4.1 ns instead of 6.8 on the
    // LFE5U-6), for 100 MHz; the PLL is then not free for the oscilloscope
    wire        fclk, flock;
    pll_fmc pll_f (.REFERENCECLK(fmc_clk), .CLK(fclk), .LOCK(flock));
`else
    wire        fclk = fmc_clk;
`endif
    wire        f_ne, f_nl, f_nwe, f_noe;
    wire [15:0] f_ad_in, f_ad_out;
    wire        f_ad_oe, f_nwait;
    SB_IO #(.PIN_TYPE(6'b0000_00)) io_fne (.PACKAGE_PIN(fmc_ne), .INPUT_CLK(fclk), .D_IN_0(f_ne));
    SB_IO #(.PIN_TYPE(6'b0000_00)) io_fnl (.PACKAGE_PIN(fmc_nl), .INPUT_CLK(fclk), .D_IN_0(f_nl));
    SB_IO #(.PIN_TYPE(6'b0000_00)) io_fnwe (.PACKAGE_PIN(fmc_nwe), .INPUT_CLK(fclk), .D_IN_0(f_nwe));
    SB_IO #(.PIN_TYPE(6'b0000_00)) io_fnoe (.PACKAGE_PIN(fmc_noe), .INPUT_CLK(fclk), .D_IN_0(f_noe));
    generate for (g = 0; g < 16; g = g + 1) begin : g_fad
        SB_IO #(.PIN_TYPE(6'b1001_00)) io (.PACKAGE_PIN(fmc_ad[g]), .INPUT_CLK(fclk),
            .OUTPUT_CLK(fclk), .OUTPUT_ENABLE(f_ad_oe), .D_OUT_0(f_ad_out[g]), .D_IN_0(f_ad_in[g]));
    end endgenerate
    SB_IO #(.PIN_TYPE(6'b1001_01)) io_nwait (.PACKAGE_PIN(fmc_nwait), .OUTPUT_CLK(fclk),
        .OUTPUT_ENABLE(1'b1), .D_OUT_0(f_nwait));

    localparam RAW = 13;                    // uplink ring: 8 k half-words (16 KB)
    wire [RAW-1:0] ring_ra;
    wire [15:0]    ring_rd;
    wire [RAW:0]   wr_ptr_f, rd_ptr_f;
    wire           ds_we;
    wire [1:0]     ds_id;
    wire [16:0]    ds_wd;
    wire [3:0]     ds_full;
    fmc_slave #(.L(6), .IL(2), .RAW(RAW)) fmc (
        .fclk(fclk), .ne(f_ne), .nl(f_nl), .nwe(f_nwe), .ad_in(f_ad_in), .ad_out(f_ad_out),
        .ad_oe(f_ad_oe), .nwait(f_nwait), .ring_ra(ring_ra), .ring_rd(ring_rd),
        .wr_ptr(wr_ptr_f), .rd_ptr(rd_ptr_f), .ds_we(ds_we), .ds_id(ds_id), .ds_wd(ds_wd),
        .ds_full(ds_full), .sclk(clk), .rw_stb(rw_stb), .rw_addr(rw_addr), .rw_data(rw_data),
        .rr_stb(rr_stb), .rr_addr(rr_addr), .rr_valid(rr_valid), .rr_data(rr_data));

    // Downlink FIFOs of half-words, read as bytes: 0 SWD commands (2 KB), 1 target UART
    // TX (512 B), 2 shield UART TX (128 B). Nearly full (NWAIT) 12 entries before full:
    // the beats already let through by the FMC slave (5) and the 2 stages of the flag.
    wire        cw_re, cw_empty, cw_full, cw_ovf_q;
    wire [16:0] cw_rd;
    wire [10:0] cw_free;
    afifo #(.DW(17), .AW(10), .AF(12)) f_cmd (
        .wclk(fclk), .we(ds_we && ds_id == 2'd0), .wd(ds_wd), .wfull(), .wafull(cw_full),
        .wovf(cw_ovf_q), .rclk(clk_e), .re(cw_re), .rd(cw_rd), .rempty(cw_empty), .rlevel(),
        .rfree(cw_free), .rflush(c_flush));
    w2b b_cmd (.clk(clk_e), .flush(c_flush), .w_re(cw_re), .w_empty(cw_empty), .w_rd(cw_rd),
        .re(c_re), .rd(c_rd), .empty(c_empty));
    wire [11:0] c_free_e = {cw_free, 1'b0};
    snapshot #(12) s_cfree (.sclk(clk_e), .d(c_free_e), .dclk(clk), .q(c_free));
    sync2 #(1) s_covf (.clk(clk), .d(cw_ovf_q), .q(c_ovf));
    wire        uw_re, uw_empty, uw_full;
    wire [16:0] uw_rd;
    wire [8:0]  uw_free;
    afifo #(.DW(17), .AW(8), .AF(12)) f_utx (
        .wclk(fclk), .we(ds_we && ds_id == 2'd1), .wd(ds_wd), .wfull(), .wafull(uw_full),
        .wovf(), .rclk(clk), .re(uw_re), .rd(uw_rd), .rempty(uw_empty), .rlevel(),
        .rfree(uw_free), .rflush(1'b0));
    w2b b_utx (.clk(clk), .flush(1'b0), .w_re(uw_re), .w_empty(uw_empty), .w_rd(uw_rd),
        .re(ut_re), .rd(ut_rd), .empty(ut_empty));
    assign ut_free = {uw_free, 1'b0};
    wire        sw_re, sw_empty, sw_full, st_re, st_empty;
    wire [16:0] sw_rd;
    wire [7:0]  st_rd;
    afifo #(.DW(17), .AW(6), .AF(12)) f_stx (
        .wclk(fclk), .we(ds_we && ds_id == 2'd2), .wd(ds_wd), .wfull(), .wafull(sw_full),
        .wovf(), .rclk(clk), .re(sw_re), .rd(sw_rd), .rempty(sw_empty), .rlevel(), .rfree(),
        .rflush(1'b0));
    w2b b_stx (.clk(clk), .flush(1'b0), .w_re(sw_re), .w_empty(sw_empty), .w_rd(sw_rd),
        .re(st_re), .rd(st_rd), .empty(st_empty));
    assign ds_full[2:0] = {sw_full, uw_full, cw_full};   // [3]: second SWD port (services)

    // Uplink: blocks of the former, compressed or not, into the ring (upstream.v), on
    // the compressor clock (clk_r)
    wire [1:0] blk_rgray_u;
    wire       up_irq, rst_r, link_compress;
    wire [31:0] up_in, up_out;
    sync2 #(1) s_rstr (.clk(clk_r), .d(rst), .q(rst_r));
    wire       compress_r;
    sync2 #(1) s_cmp (.clk(clk_r), .d(link_compress), .q(compress_r));
    upstream #(.RAW(RAW)) ups (
        .uclk(clk_r), .rst(rst_r), .compress(compress_r), .bb_raddr(bb_raddr),
        .bb_rdata(bb_rdata), .blk_wgray(blk_wgray), .blk_rgray(blk_rgray_u), .fclk(fclk),
        .ring_ra(ring_ra), .ring_rd(ring_rd), .wr_ptr_f(wr_ptr_f), .rd_ptr_f(rd_ptr_f),
        .irq(up_irq), .bytes_in(up_in), .bytes_out(up_out));
    sync2 #(2) s_brg (.clk(clk), .d(blk_rgray_u), .q(blk_rgray_s));
    wire bb_rclk = clk_r;
`else
    wire [3:0] q_din_r, q_din_f, q_dout_r, q_dout_f;
    wire       q_oe;
    wire       qclk;                        // QSPI clock of the fabric logic
`ifdef XC6S
    // Spartan-6: the DDR registers of the data pins take the I/O clock network (two
    // BUFIO2 on the GCLK pin, the second inverted, UG382 "DDR Data Rate (IDDR2, ODDR2,
    // No IOSERDES2)"); the fabric takes a BUFG fed by the first BUFIO2. The pins are in
    // the BUFIO2 clocking region of the clock pin (BL, UG385).
    wire qclk_io0, qclk_io1;
    xc6s_qspi_clk qck (.I(qspi_clk), .IOCLK0(qclk_io0), .IOCLK1(qclk_io1), .GCLK(qclk));
    generate for (g = 0; g < 4; g = g + 1) begin : g_qio
        xc6s_qspi_io io (.PAD(qspi_io[g]), .C0(qclk_io0), .C1(qclk_io1), .OE(q_oe),
            .D0(q_dout_r[g]), .D1(q_dout_f[g]), .Q0(q_din_r[g]), .Q1(q_din_f[g]));
    end endgenerate
`else
    assign qclk = qspi_clk;
    generate for (g = 0; g < 4; g = g + 1) begin : g_qio
        SB_IO #(.PIN_TYPE(6'b1000_00)) io (
            .PACKAGE_PIN(qspi_io[g]), .INPUT_CLK(qspi_clk), .OUTPUT_CLK(qspi_clk),
            .CLOCK_ENABLE(1'b1), .OUTPUT_ENABLE(q_oe),
            .D_OUT_0(q_dout_r[g]), .D_OUT_1(q_dout_f[g]), .D_IN_0(q_din_r[g]), .D_IN_1(q_din_f[g]));
    end endgenerate
`endif

    wire        ds_we;
    wire [1:0]  ds_id;
    wire [7:0]  ds_data;
    wire [1:0]  blk_rgray;
    wire        ncs_s;
    qspi_slave #(.DUMMY(13)) qspi (
        .qclk(qclk), .ncs(qspi_ncs), .din_r(q_din_r), .din_f(q_din_f), .dout_r(q_dout_r),
        .dout_f(q_dout_f), .oe(q_oe), .ds_we(ds_we), .ds_id(ds_id), .ds_data(ds_data),
        .bb_raddr(bb_raddr), .bb_rdata(bb_rdata), .blk_wgray(blk_wgray), .blk_rgray(blk_rgray),
        .sclk(clk), .ncs_s(ncs_s), .rw_stb(rw_stb), .rw_addr(rw_addr), .rw_data(rw_data),
        .rr_stb(rr_stb), .rr_addr(rr_addr), .rr_valid(rr_valid), .rr_data(rr_data),
        .blk_rgray_s(blk_rgray_s));
    wire bb_rclk = qclk;

    // Downlink FIFOs: 0 SWD commands, 1 UART TX
    wire       c_ovf_q;
    wire [11:0] c_free_e;
    afifo #(.DW(8), .AW(11)) f_cmd (
        .wclk(qclk), .we(ds_we && ds_id == 2'd0), .wd(ds_data), .wfull(), .wovf(c_ovf_q),
        .rclk(clk_e), .re(c_re), .rd(c_rd), .rempty(c_empty), .rlevel(), .rfree(c_free_e),
        .rflush(c_flush));
    snapshot #(12) s_cfree (.sclk(clk_e), .d(c_free_e), .dclk(clk), .q(c_free));
    sync2 #(1) s_covf (.clk(clk), .d(c_ovf_q), .q(c_ovf));
    afifo #(.DW(8), .AW(9)) f_utx (
        .wclk(qclk), .we(ds_we && ds_id == 2'd1), .wd(ds_data), .wfull(), .wovf(),
        .rclk(clk), .re(ut_re), .rd(ut_rd), .rempty(ut_empty), .rlevel(), .rfree(ut_free),
        .rflush(1'b0));
`endif

    // =====================================================================================
    // Registers, time base, arming, target port
    // =====================================================================================
    wire [47:0] now;
    wire        tick_us, armed, safe, wdog_exp, lock_lost, pins_we, io_wr, port_on, port_dir;
    wire [15:0] block_timeout, swd_div, status;
    wire [31:0] swd_cfg, swo_cfg, swo_manch, io_rd;
    wire [14:0] swo_period;
    wire [19:0] uart_div;
    wire [1:0]  leds;
    wire        sync_out_reg;
    wire [7:0]  control;
    wire [3:0]  pins_wd;
    wire [5:0]  io_waddr, io_raddr;
    wire [63:0] a0, a1;                     // DDR samples of the 64 sources
    reg  [1:0]  a0q, a1q;                   // SYNC_IN, PPS
    wire [31:0] ext_rd;                     // services (ECP5), 0 elsewhere
    regs regs (
        .clk(clk), .rst(rst), .locked(locked), .rw_stb(rw_stb), .rw_addr(rw_addr), .rw_data(rw_data),
        .rr_stb(rr_stb), .rr_addr(rr_addr), .rr_valid(rr_valid), .rr_data(rr_data),
        .now(now), .tick_us(tick_us), .pps_s({a1q[1], a0q[1]}), .sync_s({a1q[0], a0q[0]}),
        .status_in(status), .block_timeout(block_timeout), .swd_div(swd_div), .swd_cfg(swd_cfg),
        .swo_cfg(swo_cfg), .swo_period(swo_period), .swo_manch(swo_manch), .uart_div(uart_div),
        .leds(leds), .sync_out_reg(sync_out_reg), .control(control), .pins_we(pins_we),
        .pins_wd(pins_wd), .armed(armed), .safe(safe), .wdog_exp(wdog_exp), .lock_lost(lock_lost),
        .port_on(port_on), .port_dir(port_dir),
        .io_wr(io_wr), .io_waddr(io_waddr), .io_raddr(io_raddr), .io_rd(io_rd), .ext_rd(ext_rd));
    // control pulses
    wire clr_flags = control[0], swd_clear = control[1], swd_abort = control[2];
    wire flush_swd = control[3], flush_swo = control[4], flush_evt = control[5], flush_urx = control[6];

    // Target port directions (translators U19: SWCLK, TDI; U21: UART TX): high drives the
    // target. The FPGA outputs of the port are enabled by port_on (regs sequences both).
`ifdef ECP5
    // ECP5: a plain output register (cells.v: registered data, enable not registered), so
    // that the directions keep their lead on the SWCLK enable (not registered either)
    SB_IO #(.PIN_TYPE(6'b1001_01)) io_odir (.PACKAGE_PIN(tgt_out_dir), .OUTPUT_CLK(clk),
        .OUTPUT_ENABLE(1'b1), .D_OUT_0(port_dir));
    SB_IO #(.PIN_TYPE(6'b1001_01)) io_udir (.PACKAGE_PIN(tgt_uart_dir), .OUTPUT_CLK(clk),
        .OUTPUT_ENABLE(1'b1), .D_OUT_0(port_dir));
`else
    SB_IO #(.PIN_TYPE(6'b0101_01)) io_odir (.PACKAGE_PIN(tgt_out_dir), .OUTPUT_CLK(clk),
        .CLOCK_ENABLE(1'b1), .D_OUT_0(port_dir));
    SB_IO #(.PIN_TYPE(6'b0101_01)) io_udir (.PACKAGE_PIN(tgt_uart_dir), .OUTPUT_CLK(clk),
        .CLOCK_ENABLE(1'b1), .D_OUT_0(port_dir));
`endif

    // =====================================================================================
    // SWD / JTAG engine
    // =====================================================================================
    wire swclk0, swclk1, dio_o, dio_oe, tdi_o, dio_i0, dio_i1, tdo_i0, tdo_i1;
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
        .i_dio0(dio_i0), .i_dio1(dio_i1), .i_tdo0(tdo_i0), .i_tdo1(tdo_i1),
        .pin_we(e_pin_we), .pin_wd(e_pin_wd), .idle(swd_idle_e), .err(swd_err_e));
`else
    assign c_re = 1'b0; assign r_we = 1'b0; assign r_wd = 0; assign r_mark = 1'b0;
    assign swclk0 = 1'b1; assign swclk1 = 1'b1; assign dio_o = 1'b0; assign dio_oe = 1'b0;
    assign tdi_o = 1'b0; assign e_pin_we = 1'b0; assign e_pin_wd = 0;
    assign swd_idle_e = 1'b1; assign swd_err_e = 1'b0;
`endif
    assign c_flush = e_abort;
    sync2 #(2) s_est (.clk(clk), .d({swd_err_e, swd_idle_e}), .q({swd_err, swd_idle}));

    // Pins of the port. port_on (system clock, aligned 2:1 with clk_e) gates every enable:
    // SWCLK (DDR, enable sampled on both edges), TDI, SWDIO and its translator direction.
    wire dio_oe_p = dio_oe && port_on;
    SB_IO #(.PIN_TYPE(6'b1000_01)) io_swclk (.PACKAGE_PIN(tgt_swclk), .OUTPUT_CLK(clk_e),
        .CLOCK_ENABLE(1'b1), .OUTPUT_ENABLE(port_on), .D_OUT_0(swclk0), .D_OUT_1(swclk1));
    SB_IO #(.PIN_TYPE(6'b1101_00)) io_swdio (.PACKAGE_PIN(tgt_swdio), .INPUT_CLK(clk_e),
        .OUTPUT_CLK(clk_e), .CLOCK_ENABLE(1'b1), .OUTPUT_ENABLE(dio_oe_p), .D_OUT_0(dio_o),
        .D_IN_0(dio_i0), .D_IN_1(dio_i1));
    // TGT_SWDIO_DIR: a fabric register that switches with the OE register of the SWDIO cell.
    reg dir_q = 1'b0;
    always @(posedge clk_e) dir_q <= dio_oe_p;
`ifdef ECP5
    // ECP5: the registered output of the cell has the pipeline of the SWDIO enable (cells.v)
    SB_IO #(.PIN_TYPE(6'b0101_01)) io_dir (.PACKAGE_PIN(tgt_swdio_dir), .OUTPUT_CLK(clk_e),
        .D_OUT_0(dio_oe_p));
`else
    SB_IO #(.PIN_TYPE(6'b0110_01)) io_dir (.PACKAGE_PIN(tgt_swdio_dir), .D_OUT_0(dir_q));
`endif
    SB_IO #(.PIN_TYPE(6'b1101_01)) io_tdi (.PACKAGE_PIN(tgt_tdi), .OUTPUT_CLK(clk_e),
        .CLOCK_ENABLE(1'b1), .OUTPUT_ENABLE(port_on), .D_OUT_0(tdi_o));
    // TDO: its own pin (same net as SWO), DDR input register on the engine clock, as
    // SWDIO: the sample delay of SWD_CFG applies to it in JTAG mode.
    SB_IO #(.PIN_TYPE(6'b0000_00)) io_tdo (.PACKAGE_PIN(tgt_tdo), .INPUT_CLK(clk_e),
        .CLOCK_ENABLE(1'b1), .D_IN_0(tdo_i0), .D_IN_1(tdo_i1));

    // Results: 32-bit words (and the MARK flag) to the system clock, then two 16-bit
    // words each into the stream FIFO of uplink stream 0, committed together; a MARK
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
        .tdo_q(), .sclk(clk), .mode(swo_cfg[1:0]), .period(swo_period),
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
    assign s_ovf = 1'b0; assign p_we = 1'b0; assign p_wslot_we = 1'b0;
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

    SB_IO #(.PIN_TYPE(6'b1101_01)) io_utx (.PACKAGE_PIN(tgt_uart_tx), .OUTPUT_CLK(clk),
        .CLOCK_ENABLE(1'b1), .OUTPUT_ENABLE(port_on), .D_OUT_0(utx));
    wire [8:0]  l3;
    wire [15:0] rd3;
    wire        pop3, u_ovf;
    reg         rv3 = 1'b0;
    sfifo #(.DW(16), .AW(8)) f_urx (
        .clk(clk), .rst(rst || flush_urx), .we(u_we), .wd(u_wd), .full(), .ovf(u_ovf),
        .re(pop3), .rd(rd3), .empty(), .level(l3));
    always @(posedge clk) rv3 <= pop3;

    // =====================================================================================
    // Raw IOs: shield (banks 0, 1), Pmod (bank 2), services and listened lines (bank 3)
    // =====================================================================================
    wire [31:0] o_val, o_oe;
    wire [15:0] pm_val, pm_oe;
    wire [3:0]  h_out;
    wire        pmod_en_r;
    wire        rule_sync, e_we, e_lost, e_full;
    wire [98:0] e_wd;
    wire [8:0]  e_level;
    // Output enables: one fabric register (the latency of the enable register of the IO
    // cell it replaces), then gated by `armed` without a register, so that a lost PLL
    // lock releases the pins even if the clock has stopped.
    reg  [31:0] o_oe_q = 0;
    reg  [15:0] pm_oe_q = 0;
    always @(posedge clk) begin o_oe_q <= o_oe; pm_oe_q <= pm_oe; end
    // Captures (ECP5): the first shield IOs are taken by the capture of the configuration
    // (inputs on the capture clock), the others stay raw IOs.
`ifdef CAP_SCOPE
    localparam NCAP = 17;                   // ADC A[7:0], B[7:0], ENCODE
`elsif CAP_LA
    localparam NCAP = 16;                   // 16 channels
`else
    localparam NCAP = 0;
`endif
    generate for (g = NCAP; g < `NSH; g = g + 1) begin : g_sio
        SB_IO #(.PIN_TYPE(6'b1001_00)) io (
            .PACKAGE_PIN(shield_io[g]), .INPUT_CLK(clk), .OUTPUT_CLK(clk), .CLOCK_ENABLE(1'b1),
            .OUTPUT_ENABLE(o_oe_q[g] && armed), .D_OUT_0(o_val[g]), .D_IN_0(a0[g]), .D_IN_1(a1[g]));
    end
    for (g = `NSH; g < 32; g = g + 1) begin : g_sio0
        assign a0[g] = 1'b0;
        assign a1[g] = 1'b0;
    end endgenerate
    wire [15:0] cap_level, cap_rd;
    wire        cap_pop, cap_rv;
    wire [31:0] cap_reg;
`ifdef CAP_SCOPE
    // oscilloscope: ADC clock from the second PLL (100 MHz), ENCODE by a DDR output
    wire aclk, alock;
    pll_100 pll2 (.REFERENCECLK(refclk), .CLK(aclk), .LOCK(alock));
    wire [15:0] adc;
    generate for (g = 0; g < 16; g = g + 1) begin : g_adc
        SB_IO #(.PIN_TYPE(6'b0000_00)) io (.PACKAGE_PIN(shield_io[g]), .INPUT_CLK(aclk),
            .D_IN_0(adc[g]));
        assign a0[g] = 1'b0;
        assign a1[g] = 1'b0;
    end endgenerate
    SB_IO #(.PIN_TYPE(6'b0100_01)) io_enc (.PACKAGE_PIN(shield_io[16]), .OUTPUT_CLK(aclk),
        .D_OUT_0(1'b1), .D_OUT_1(1'b0));
    assign a0[16] = 1'b0;
    assign a1[16] = 1'b0;
    scope_cap #(.DA(12)) cap (.aclk(aclk), .adc_a(adc[7:0]), .adc_b(adc[15:8]), .clk(clk),
        .rst(rst), .wr_stb(rw_stb), .wr_addr(rw_addr), .wr_data(rw_data), .rd_addr(rr_addr),
        .rd_data(cap_reg), .level(cap_level), .pop(cap_pop), .rvalid(cap_rv), .rdata(cap_rd),
        .lost());
`elsif CAP_LA
    // logic analyser: the channels in the input registers of their pins at clk_s
    wire [15:0] la_s;
    generate for (g = 0; g < 16; g = g + 1) begin : g_la
        SB_IO #(.PIN_TYPE(6'b0000_00)) io (.PACKAGE_PIN(shield_io[g]), .INPUT_CLK(clk_s),
            .D_IN_0(la_s[g]));
    end endgenerate
    // the raw IO sources of these pins: their levels, resynchronised
    wire [15:0] la_sync;
    sync2 #(16) s_la (.clk(clk), .d(la_s), .q(la_sync));
    assign a0[15:0] = la_sync;
    assign a1[15:0] = la_sync;
    la_cap #(.NCH(16), .DA(11)) cap (.sclk(clk_s), .smp(la_s), .clk(clk), .rst(rst),
        .wr_stb(rw_stb), .wr_addr(rw_addr), .wr_data(rw_data), .rd_addr(rr_addr),
        .rd_data(cap_reg), .level(cap_level), .pop(cap_pop), .rvalid(cap_rv), .rdata(cap_rd));
`else
    assign cap_level = 0; assign cap_rd = 0; assign cap_rv = 1'b0; assign cap_reg = 0;
`endif
`ifdef ECP5
    // ECP5: bank 2 holds the shield services (the cells of their pins, svc below)
    wire [15:0] s2_a0, s2_a1;
    assign a0[47:32] = s2_a0;
    assign a1[47:32] = s2_a1;
    wire [11:0] b3 = {go, shield_present_n, shield_uart_rx, rs485_de, field_tx, field_rx,
                      tgt_detect_n, tgt_nrst_in, handler_in[1], handler_in[0], pps, sync_in};
`else
    generate for (g = 0; g < 16; g = g + 1) begin : g_pio
        SB_IO #(.PIN_TYPE(6'b1001_00)) io (
            .PACKAGE_PIN(pmod_io[g]), .INPUT_CLK(clk), .OUTPUT_CLK(clk), .CLOCK_ENABLE(1'b1),
            .OUTPUT_ENABLE(pm_oe_q[g] && armed), .D_OUT_0(pm_val[g]), .D_IN_0(a0[32 + g]),
            .D_IN_1(a1[32 + g]));
    end endgenerate
    wire [11:0] b3 = {pmod_flt_n, shield_uart_rx, shield_uart_tx, rs485_de, field_tx, field_rx,
                      tgt_detect_n, tgt_nrst_in, handler_in[1], handler_in[0], pps, sync_in};
`endif
    generate for (g = 0; g < 12; g = g + 1) begin : g_b3
        SB_IO #(.PIN_TYPE(6'b0000_00)) io (.PACKAGE_PIN(b3[g]), .INPUT_CLK(clk),
            .CLOCK_ENABLE(1'b1), .D_IN_0(a0[48 + g]), .D_IN_1(a1[48 + g]));
    end endgenerate
    assign a0[63:60] = 4'd0;
    assign a1[63:60] = 4'd0;
    always @(posedge clk) begin a0q <= a0[49:48]; a1q <= a1[49:48]; end
`ifndef NO_RAWIO
    rawio #(.NM(`NM), .NR(`NR)) rio (
        .clk(clk), .rst(rst), .now(now), .tick_us(tick_us), .a0(a0), .a1(a1), .safe(safe), .armed(armed),
        .wr_stb(io_wr), .wr_addr(io_waddr), .wr_data(rw_data), .rd_addr(io_raddr), .rd_data(io_rd),
        .o_val(o_val), .o_oe(o_oe), .pm_val(pm_val), .pm_oe(pm_oe), .pmod_en(pmod_en_r),
        .h_out(h_out), .sync_out(rule_sync), .t_we(t_we), .t_wd(t_wd),
        .e_we(e_we), .e_wd(e_wd), .e_full(e_full), .e_level(e_level), .e_lost(e_lost));
`else
    assign io_rd = 0; assign o_val = 0; assign o_oe = 0; assign pm_val = 0; assign pm_oe = 0;
    assign pmod_en_r = 1'b0; assign h_out = 0; assign rule_sync = 1'b0;
    assign t_we = 1'b0; assign t_wd = 0; assign e_we = 1'b0; assign e_wd = 0; assign e_lost = 1'b0;
`endif
`ifndef ECP5
    // Pmod supply switch: by register only, outside the arming (pulled down while the FPGA
    // is not configured).
    SB_IO #(.PIN_TYPE(6'b0101_01)) io_pmod_en (.PACKAGE_PIN(pmod_en), .OUTPUT_CLK(clk),
        .CLOCK_ENABLE(1'b1), .D_OUT_0(pmod_en_r));
    assign ext_rd = 32'd0;
`else
    // =====================================================================================
    // Shield services and user interface (svc.v)
    // =====================================================================================
    // second SWD port: commands from the downlink stream 3, cells as the target port
    wire        c2w_re, c2w_empty, c2w_full, c2_re, c2_empty;
    wire [16:0] c2w_rd;
    wire [7:0]  c2_rd;
    afifo #(.DW(17), .AW(8), .AF(12)) f_c2 (
        .wclk(fclk), .we(ds_we && ds_id == 2'd3), .wd(ds_wd), .wfull(), .wafull(c2w_full),
        .wovf(), .rclk(clk_e), .re(c2w_re), .rd(c2w_rd), .rempty(c2w_empty), .rlevel(),
        .rfree(), .rflush(1'b0));
    w2b b_c2 (.clk(clk_e), .flush(1'b0), .w_re(c2w_re), .w_empty(c2w_empty), .w_rd(c2w_rd),
        .re(c2_re), .rd(c2_rd), .empty(c2_empty));
    wire o2_clk0, o2_clk1, o2_dio, o2_oe, i2_dio0, i2_dio1;
    SB_IO #(.PIN_TYPE(6'b1000_01)) io_s2clk (.PACKAGE_PIN(shield_swclk), .OUTPUT_CLK(clk_e),
        .OUTPUT_ENABLE(armed), .D_OUT_0(o2_clk0), .D_OUT_1(o2_clk1));
    SB_IO #(.PIN_TYPE(6'b1101_00)) io_s2dio (.PACKAGE_PIN(shield_swdio), .INPUT_CLK(clk_e),
        .OUTPUT_CLK(clk_e), .OUTPUT_ENABLE(o2_oe && armed), .D_OUT_0(o2_dio),
        .D_IN_0(i2_dio0), .D_IN_1(i2_dio1));
    // I2C, UART, reset: open drain or released while disarmed
    wire scl_oe, sda_oe, scl_i, sda_i, s_utx, sh_rst;
    SB_IO #(.PIN_TYPE(6'b1010_00)) io_scl (.PACKAGE_PIN(shield_scl), .INPUT_CLK(clk),
        .OUTPUT_ENABLE(scl_oe && armed), .D_OUT_0(1'b0), .D_IN_0(scl_i), .D_IN_1(s2_a1[1]));
    SB_IO #(.PIN_TYPE(6'b1010_00)) io_sda (.PACKAGE_PIN(shield_sda), .INPUT_CLK(clk),
        .OUTPUT_ENABLE(sda_oe && armed), .D_OUT_0(1'b0), .D_IN_0(sda_i), .D_IN_1(s2_a1[0]));
    SB_IO #(.PIN_TYPE(6'b1010_01)) io_sutx (.PACKAGE_PIN(shield_uart_tx),
        .OUTPUT_ENABLE(armed), .D_OUT_0(s_utx));
    SB_IO #(.PIN_TYPE(6'b1010_01)) io_srst (.PACKAGE_PIN(shield_reset_n),
        .OUTPUT_ENABLE(sh_rst), .D_OUT_0(1'b0));
    assign s2_a0 = {12'd0, i2_dio0, s_utx, scl_i, sda_i};
    assign s2_a1[15:2] = {12'd0, i2_dio1, s_utx};
    wire [31:0] up_in_s, up_out_s;
    snapshot #(32) s_upi (.sclk(clk_r), .d(up_in), .dclk(clk), .q(up_in_s));
    snapshot #(32) s_upo (.sclk(clk_r), .d(up_out), .dclk(clk), .q(up_out_s));
    wire s_led_status, s_led_pass, s_buzzer;
    wire [31:0] svc_rd;
    assign ext_rd = rr_addr[4] ? cap_reg : svc_rd;   // 0x30-0x3F: capture
    svc svc (
        .clk(clk), .rst(rst), .tick_us(tick_us), .armed(armed), .rw_stb(rw_stb),
        .rw_addr(rw_addr), .rw_data(rw_data), .rr_stb(rr_stb), .rr_addr(rr_addr), .rd(svc_rd),
        .compress(link_compress), .up_in(up_in_s), .up_out(up_out_s),
        .st_empty(st_empty), .st_re(st_re), .st_rd(st_rd), .suart_tx(s_utx),
        .suart_rx(a0[57]), .scl_oe(scl_oe), .sda_oe(sda_oe), .scl_in(scl_i), .sda_in(sda_i),
        .clk_e(clk_e), .rst_e(rst_e), .e_tick(e_tick), .c2_empty(c2_empty), .c2_re(c2_re),
        .c2_rd(c2_rd), .o2_clk0(o2_clk0), .o2_clk1(o2_clk1), .o2_dio(o2_dio), .o2_oe(o2_oe),
        .i2_dio0(i2_dio0), .i2_dio1(i2_dio1), .shield_reset(sh_rst), .present_n(a0[58]),
        .go(a0[59]), .led_pass(s_led_pass), .led_status(s_led_status), .buzzer(s_buzzer));
    SB_IO #(.PIN_TYPE(6'b0101_01)) io_lst (.PACKAGE_PIN(led_status), .OUTPUT_CLK(clk), .D_OUT_0(s_led_status));
    SB_IO #(.PIN_TYPE(6'b0101_01)) io_lps (.PACKAGE_PIN(led_pass), .OUTPUT_CLK(clk), .D_OUT_0(s_led_pass));
    SB_IO #(.PIN_TYPE(6'b0101_01)) io_bz (.PACKAGE_PIN(buzzer), .OUTPUT_CLK(clk), .D_OUT_0(s_buzzer));
    assign ds_full[3] = c2w_full;
`endif
    // Handler outputs: the pin sources the optocoupler LED (220 ohm to the LED, LED to
    // ground). On = driven high; off, disarmed or unconfigured = high-Z: LED off, output
    // open. Gated by `armed` without a register, as the shield enables.
    generate for (g = 0; g < 4; g = g + 1) begin : g_hout
        SB_IO #(.PIN_TYPE(6'b1010_01)) io (.PACKAGE_PIN(handler_out[g]),
            .OUTPUT_ENABLE(h_out[g] && armed), .D_OUT_0(1'b1));
    end endgenerate

    // SYNC_OUT: driven by a fabric register.
    reg sync_out_q = 1'b0;
    always @(posedge clk) sync_out_q <= rule_sync ^ sync_out_reg;
    SB_IO #(.PIN_TYPE(6'b0110_01)) io_syncout (.PACKAGE_PIN(sync_out), .D_OUT_0(sync_out_q));

    // Event entries: staging FIFO (block RAM) turned into 32-bit records, then 2 words
    // each into the stream FIFO, committed together.
    wire        ev_rv;
    wire [31:0] ev_rec;
    reg         ev_hi = 1'b0, ev_we = 1'b0;
    reg  [31:0] ev_w;
    wire        ev_ready;
    wire [15:0] evt_free;
    // Stream FIFO full: entries wait in the staging FIFO; when it fills too, the capture
    // drops entries, flags the loss and resynchronises (rawio).
    wire        ev_take = ev_rv && !ev_we && evt_free >= 16'd4;
    evt_stage #(.AW(8)) f_es (
        .clk(clk), .rst(rst || flush_evt), .we(e_we), .wd(e_wd), .full(e_full),
        .level(e_level), .rv(ev_rv), .rec(ev_rec), .take(ev_take));
    always @(posedge clk) begin
        if (ev_take) begin ev_w <= ev_rec; ev_we <= 1'b1; ev_hi <= 1'b0; end
        else if (ev_we && ev_ready) begin
            if (ev_hi) ev_we <= 1'b0;
            ev_hi <= ~ev_hi;
        end
        if (rst || flush_evt) ev_we <= 1'b0;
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
`ifdef ECP5
    // stream 4: the capture of the configuration (read out after a trigger, or streamed)
    uplink #(.NS(5)) up (
        .clk(clk), .rst(rst), .tick_us(tick_us), .timeout_us(block_timeout),
        .level({cap_level, 7'd0, l3, l2, l1, l0}), .pop({cap_pop, pop3, pop2, pop1, pop0}),
        .rvalid({cap_rv, rv3, rv2, rv1, rv0}), .rdata({cap_rd, rd3, rd2, rd1, rd0}),
        .flush({1'b0, 1'b0, 1'b0, 1'b0, r_flush_d[2]}), .flags(flags),
`else
    uplink #(.NS(4)) up (
        .clk(clk), .rst(rst), .tick_us(tick_us), .timeout_us(block_timeout),
        .level({7'd0, l3, l2, l1, l0}), .pop({pop3, pop2, pop1, pop0}),
        .rvalid({rv3, rv2, rv1, rv0}), .rdata({rd3, rd2, rd1, rd0}),
        .flush({1'b0, 1'b0, 1'b0, r_flush_d[2]}), .flags(flags),
`endif
        .info_a({4'd0, c_free}), .info_b({6'd0, ut_free}),
        .bb_we(bb_we), .bb_waddr(bb_waddr), .bb_wd(bb_wd), .blk_wgray(blk_wgray),
        .blk_rgray_s(blk_rgray_s), .irq(irq));
    block_buf bb (.wclk(clk), .we(bb_we), .waddr(bb_waddr), .wd(bb_wd), .rclk(bb_rclk),
        .raddr(bb_raddr), .rd(bb_rdata));
`ifdef ECP5
    // FPGA_IRQ: the ring holds a published segment (upstream.v)
    SB_IO #(.PIN_TYPE(6'b0101_01)) io_irq (.PACKAGE_PIN(fpga_irq), .OUTPUT_CLK(clk_r),
        .CLOCK_ENABLE(1'b1), .D_OUT_0(up_irq));
`else
    SB_IO #(.PIN_TYPE(6'b0101_01)) io_irq (.PACKAGE_PIN(fpga_irq), .OUTPUT_CLK(clk),
        .CLOCK_ENABLE(1'b1), .D_OUT_0(irq));
`endif
    assign status = {5'd0, lock_lost, irq, locked, flags};

    // =====================================================================================
    // Shield enable and LEDs: open-drain outputs. OE_N is pulled low only while armed
    // (combinational: released at once on a disarm, including a lost PLL lock);
    // unconfigured or disarmed, R29 pulls it high: drivers off.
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
