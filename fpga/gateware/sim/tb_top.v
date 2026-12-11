// Test bench of the integrated gateware (archet_top, -DSIM): the OCTOSPI model drives
// the board as the firmware will, with every stream running at once:
//   - first contact in SDR (READ_ID_SDR) with FPGA_REFCLK stopped;
//   - safe state at power-up: shield, Pmod and handler outputs off, Pmod supply off,
//     target port released (FPGA outputs high-Z, translator directions low);
//   - configuration registers, outputs written while disarmed (off), then arming with
//     the watchdog: 32 shield IOs, Pmod IOs and handler outputs driven; PMOD_EN by
//     register only;
//   - the target port taken (directions first, then the FPGA outputs);
//   - an SWD queue (line reset, IDCODE, 256-word block write and read back through
//     the MEM-AP) against the SWD target model, through translators and cable;
//   - an SWO trace (UART, 50 MBd, frames back to back) on the SWO pin;
//   - edges on four raw IOs (event capture) and a rule (IO0 rising -> IO8 high);
//   - a UART echo on the target UART;
//   - blocks read on IRQ, each stream parsed and checked; then the watchdog expires:
//     every output released, PMOD_EN kept;
//   - JTAG at 50 MHz against the TAP model, TDO on its own pin;
//   - target port released (FPGA outputs high-Z first, then the directions), with a
//     check that the FPGA and a translator never drive a line together;
//   - PLL lock lost with FPGA_REFCLK stopped: outputs released without a clock, then
//     disarmed, flagged and cleared once the clock is back.
`timescale 1ns/1ps
module sim_pll (input wire REFERENCECLK, output reg PLLOUTGLOBAL = 1'b0, output reg LOCK = 1'b0);
    initial begin
        #1000 LOCK = 1'b1;
    end
    always #3.63636 PLLOUTGLOBAL = ~PLLOUTGLOBAL;       // 137.5 MHz
endmodule

module tb_top;
    integer errors = 0, seed = 5, i, k;

    // --- Clocks and pins ---------------------------------------------------------------
    reg refclk = 1'b0, refclk_run = 1'b0;
    always #10 if (refclk_run) refclk = ~refclk;
`ifdef ECP5
    // ECP5: FMC at 66.7 MHz, board and clock-to-out of the FPGA as tb_fmc.v
    localparam NSH = 24;
    localparam [5:0] SDLY_IO = 8;           // sample delay of the SWD engine (port/ecp5/cells.v)
    wire fmc_clk_m, f_ne_m, f_nl_m, f_noe_m, f_nwe_m, f_e, nwait_m;
    wire [15:0] f_o, ad_m;
    fmc_model #(.T(15.0), .DATLAT(4)) mcu (.clk(fmc_clk_m), .ne(f_ne_m), .nl(f_nl_m), .noe(f_noe_m),
        .nwe(f_nwe_m), .ad_o(f_o), .ad_e(f_e), .ad(ad_m), .nwait(nwait_m));
    wire fmc_clk, f_ne, f_nl, f_noe, f_nwe, f_nwait;
    wire [15:0] f_ad;
    assign #0.5 fmc_clk = fmc_clk_m;
    assign #0.5 f_ne = f_ne_m;
    assign #0.5 f_nl = f_nl_m;
    assign #0.5 f_noe = f_noe_m;
    assign #0.5 f_nwe = f_nwe_m;
    assign #0.5 f_ad = f_e ? f_o : 16'bz;
    assign #7.3 ad_m = f_ad;
    assign #7.3 nwait_m = f_nwait;
    pullup (f_nwait);
    wire s_sda, s_scl, s_swdio, s_utx, s_swclk, s_rst_n, led_status, led_pass, buzzer;
    pullup (s_sda); pullup (s_scl); pullup (s_swdio); pullup (s_rst_n); pullup (s_utx);
`else
    localparam NSH = 32;
    localparam [5:0] SDLY_IO = 0;
    wire mclk, ncs;
    wire [3:0] qio;
    octospi_model #(.T(20.0), .TSAMPLE(4.0 + 5.0 + 1.0), .TCSH(200.0), .DUMMY(13)) mcu (.clk(mclk), .ncs(ncs), .io(qio));
    wire qclk;
    assign #4 qclk = mclk;
`endif
    wire irq, sync_out, shield_oe_n, led_link, led_spare;
    wire [NSH-1:0] sio;
    reg  [31:0] sio_drv = 0, sio_en = 32'h0000_000F;      // the bench drives IO0..3
    genvar g;
    generate for (g = 0; g < NSH; g = g + 1) begin : g_s
        assign sio[g] = sio_en[g] ? sio_drv[g] : 1'bz;
    end endgenerate
    pullup (shield_oe_n);
    wire [15:0] pmod;
    wire        pmod_en;
    reg         pmod_flt_n = 1'b1;
    reg  [1:0]  h_in = 2'b11;
    wire [3:0]  h_out;
    reg pps = 1'b0, sync_in = 1'b0, nrst_in = 1'b1;
    wire u_tx, u_rx, udir, io0, nrst, tdi, odir, dir, swclk, swdio, tdo_pin;
    reg  swo = 1'b1;

    archet_top dut (
`ifdef ECP5
        .fmc_clk(fmc_clk), .fmc_ne(f_ne), .fmc_nl(f_nl), .fmc_noe(f_noe), .fmc_nwe(f_nwe),
        .fmc_ad(f_ad), .fmc_nwait(f_nwait),
        .shield_uart_tx(s_utx), .shield_uart_rx(1'b1), .shield_sda(s_sda), .shield_scl(s_scl),
        .shield_swclk(s_swclk), .shield_swdio(s_swdio), .shield_reset_n(s_rst_n),
        .shield_present_n(1'b0), .led_status(led_status), .led_pass(led_pass), .buzzer(buzzer),
        .go(1'b0),
`else
        .qspi_clk(qclk), .qspi_ncs(ncs), .qspi_io(qio),
        .shield_uart_tx(1'b1), .shield_uart_rx(1'b1),
        .pmod_io(pmod), .pmod_en(pmod_en), .pmod_flt_n(pmod_flt_n),
`endif
        .fpga_irq(irq), .pps(pps), .refclk(refclk),
        .sync_out(sync_out), .sync_in(sync_in), .shield_io(sio), .shield_oe_n(shield_oe_n),
        .field_rx(1'b1), .field_tx(1'b1), .rs485_de(1'b0),
        .handler_in(h_in), .handler_out(h_out),
        .tgt_uart_rx(u_rx), .tgt_uart_tx(u_tx), .tgt_uart_dir(udir), .tgt_io0(io0), .tgt_nrst(nrst),
        .tgt_nrst_in(nrst_in), .tgt_swo(tdo_pin), .tgt_tdo(tdo_pin), .tgt_rtck(1'b0), .tgt_tdi(tdi),
        .tgt_out_dir(odir), .tgt_swdio_dir(dir), .tgt_swclk(swclk), .tgt_swdio(swdio),
        .tgt_detect_n(1'b0), .led_link(led_link), .led_spare(led_spare));
`ifdef ECP5
    // no Pmod: the checks see it released
    assign pmod = 16'hzzzz;
    assign pmod_en = 1'b0;
    localparam [15:0] PM_ARMED = 16'hzzzz;
    localparam        PM_ON = 1'b0;
`else
    localparam [15:0] PM_ARMED = 16'hA55A;
    localparam        PM_ON = 1'b1;
`endif
    localparam [NSH-17:0] SH_ARMED = 16'hA5C3;     // levels of IO16 and above when armed
`ifdef ECP5
    // a register write reaches the system clock some 250 ns after the end of its burst
    // (synchronisers both ways); the QSPI transaction itself lasts longer
    localparam real WDLY = 400.0;
`else
    localparam real WDLY = 100.0;
`endif

    // --- Translators (5 ns each way). U19 (SWCLK, TDI) and U21 (UART TX) drive the target
    // while their DIR is high; DIR low, they drive the FPGA side. ---------------------------
    reg  jtag_sel = 1'b0;               // which target model is on the cable
    wire t_swclk, t_tdi, t_swdio, dir_t, fwd, back, t_tdo;
    assign #5 t_swclk = odir ? swclk : 1'b1;
    assign #5 t_tdi = odir ? tdi : 1'b1;
    assign #5 dir_t = dir;
    assign #5 fwd = swdio;
    assign t_swdio = dir_t ? fwd : 1'bz;
    pullup (t_swdio);                                      // R49, SWDIO idle high
    assign #5 back = t_swdio;
    assign swdio = dir ? 1'bz : back;
    assign #30 u_rx = udir ? u_tx : 1'b1;                  // target UART echo
    swd_target #(.TCO(5.0)) tgt (.swclk(jtag_sel ? 1'b1 : t_swclk), .swdio(t_swdio));
    jtag_target #(.TCO(5.0), .CJTAG(0)) jt (.tck_in(jtag_sel ? t_swclk : 1'b1), .tms_in(t_swdio),
        .tdi_in(t_tdi), .tdo_out(t_tdo), .tmsc());
    wire tdo_d;
    assign #5 tdo_d = t_tdo;
    assign tdo_pin = jtag_sel ? tdo_d : swo;               // SWO and TDO: one net, two pins
    // No cycle where the FPGA and a translator drive the FPGA side of a port line: the
    // translator may drive it from DIR falling until 20 ns after DIR rising (tPHZ).
    wire odir_late, udir_late;
    assign #(20, 0) odir_late = odir;
    assign #(20, 0) udir_late = udir;
    integer n_conflict = 0;
    always @(odir_late or swclk or tdi)
        if (!odir_late && (swclk !== 1'bz || tdi !== 1'bz) && refclk_run) begin
            if (n_conflict < 5) $display("%0t: SWCLK/TDI driven by the FPGA while U19 drives them", $time);
            n_conflict = n_conflict + 1;
        end
    always @(udir_late or u_tx)
        if (!udir_late && u_tx !== 1'bz && refclk_run) begin
            if (n_conflict < 5) $display("%0t: UART TX driven by the FPGA while U21 drives it", $time);
            n_conflict = n_conflict + 1;
        end

    // --- SWO trace: UART 50 MBd, bytes 0, 1, 2 ... back to back ---------------------------
    integer swo_sent = 0;
    reg swo_run = 1'b0;
    always begin : swo_gen
        integer b;
        wait (swo_run);
        b = swo_sent & 8'hFF;
        swo = 1'b0; #20;
        for (k = 0; k < 8; k = k + 1) begin swo = b[k]; #20; end
        swo = 1'b1; #20;
        swo_sent = swo_sent + 1;
    end

    // --- Firmware helpers -----------------------------------------------------------------
    task wreg(input [7:0] a, input [31:0] v); mcu.write_reg(a, v); endtask
    task rreg(input [7:0] a, output [31:0] v); mcu.read_reg(a, v); endtask
    // SWD command words, queued then sent in one stream write
    integer nq = 0;
`ifdef ECP5
`define WB mcu.sbuf
`else
`define WB mcu.wbuf
`endif
    task q(input [31:0] w);
        begin
            `WB[nq] = w[7:0]; `WB[nq + 1] = w[15:8];
            `WB[nq + 2] = w[23:16]; `WB[nq + 3] = w[31:24];
            nq = nq + 4;
        end
    endtask
    task send_q; begin mcu.write_stream(0, nq); nq = 0; end endtask
    function [31:0] xfer(input ap, input rnw, input [1:0] a, input [15:0] n);
        xfer = {n, 4'd0, a, rnw, ap, 8'h01};
    endfunction
    function [31:0] rule(input [5:0] src, input [1:0] ed, input en, input rep, input [5:0] tg,
                         input [1:0] op, input us);
        rule = {13'd0, us, op, tg, rep, en, ed, src};
    endfunction

    // --- Uplink parser -----------------------------------------------------------------------
    reg [31:0] swd_res [0:4095];
    integer n_swd = 0;                  // 32-bit result words
    reg [15:0] half_swd;
    reg        have_half = 1'b0;
    integer n_swo_b = 0, n_swo_rec = 0, swo_bad = 0, n_evt = 0, n_evt_ev = 0, n_urx = 0, urx_bad = 0;
    reg [15:0] swo_w [0:65535];
    integer n_swo_w = 0;
    reg [15:0] evt_w [0:65535];
    integer n_evt_w = 0;
    integer nblk = 0, seqs [0:3];
    integer blk_bytes = 0, n_empty = 0, n0 = 0;
    reg [7:0] flags_seen = 0;
    reg [7:0] bk [0:527];               // one block
    task parse_block;
        integer st, len, j;
        reg [15:0] w;
        begin
            if (bk[0] === 8'h00) n_empty = n_empty + 1;   // no block ready
            else if (bk[0] !== 8'hA5) begin
                $display("%0t: bad block sync %02x", $time, bk[0]); errors = errors + 1;
            end else begin
                st  = bk[1];
                len = {bk[3], bk[2]};
                if (bk[4] != (seqs[st] & 255)) begin
                    $display("stream %0d: sequence %0d, want %0d", st, bk[4], seqs[st] & 255);
                    errors = errors + 1;
                end
                seqs[st] = seqs[st] + 1;
                flags_seen = flags_seen | bk[5];
                nblk = nblk + 1;
                blk_bytes = blk_bytes + len;
                for (j = 0; j < len / 2; j = j + 1) begin
                    w = {bk[17 + 2 * j], bk[16 + 2 * j]};
                    case (st)
                    0: if (have_half) begin
                           swd_res[n_swd] = {w, half_swd}; n_swd = n_swd + 1; have_half = 1'b0;
                       end else begin half_swd = w; have_half = 1'b1; end
                    1: begin swo_w[n_swo_w] = w; n_swo_w = n_swo_w + 1; end
                    2: begin evt_w[n_evt_w] = w; n_evt_w = n_evt_w + 1; end
                    default: begin
                        if (w[7:0] !== (n_urx & 8'hFF) || w[15:8] != 0) urx_bad = urx_bad + 1;
                        n_urx = n_urx + 1;
                    end
                    endcase
                end
            end
        end
    endtask
`ifdef ECP5
    // FMC ring (upstream.v): WR_PTR, lots of up to 64 half-words, RD_PTR; segments (raw:
    // compression off) into a byte queue, blocks out of it
    reg  [7:0]  ub [0:262143];
    integer     uh = 0, ut = 0, rdp = 0, seg_left = 0, n_seg = 0;
    task read_blocks;
        reg [31:0] v;
        integer wrp, n, j, len;
        begin
            while (irq) begin
                mcu.read_link(3'd2, v);
                wrp = v[15:1];
                while (rdp != wrp) begin
                    n = (wrp - rdp) & 16'h3FFF;
                    if (n > 64) n = 64;
                    mcu.read(rdp & 16'h1FFF, n);
                    for (j = 0; j < n; j = j + 1) begin
                        if (seg_left == 0) begin
                            seg_left = mcu.rbuf[j][10:0];
                            if (mcu.rbuf[j][15] !== 1'b1) begin
                                $display("%0t: ring: compressed segment with compression off", $time);
                                errors = errors + 1;
                            end
                            n_seg = n_seg + 1;
                        end else begin
                            ub[ut] = mcu.rbuf[j][7:0]; ut = ut + 1; seg_left = seg_left - 1;
                            if (seg_left) begin ub[ut] = mcu.rbuf[j][15:8]; ut = ut + 1; seg_left = seg_left - 1; end
                        end
                    end
                    rdp = (rdp + n) & 16'h3FFF;
                end
                mcu.write_link(3'd4, {rdp, 1'b0});
                // whole blocks out of the queue
                while (ut - uh >= 16 && ut - uh >= 16 + {ub[uh + 3], ub[uh + 2]}) begin
                    len = 16 + {ub[uh + 3], ub[uh + 2]};
                    for (j = 0; j < len; j = j + 1) bk[j] = ub[uh + j];
                    uh = uh + len;
                    parse_block;
                end
            end
        end
    endtask
`else
    task read_blocks;
        integer j;
        begin
            while (irq) begin
                mcu.read_block(528);
                for (j = 0; j < 528; j = j + 1) bk[j] = mcu.rbuf[j];
                parse_block;
            end
        end
    endtask
`endif

    // MCU main loop for a while: read blocks on IRQ, kick the watchdog
    task run_for(input integer ns);
        integer t0;
        begin
            t0 = $time;
            while ($time - t0 < ns) begin
                if (irq) read_blocks;
                else #500;
                if (($time / 50000) % 2 == 0) wreg(8'h0C, 0);          // kick
            end
        end
    endtask

    // Events stream: 32-bit records, low word first. Counts event records (types 0-3),
    // sync records (type 5, four records) and checks that the parse ends on a record.
    integer ev_n, ev_sync, ev_p;
    task parse_events;
        begin
            ev_p = 0; ev_n = 0; ev_sync = 0;
            while (ev_p + 1 < n_evt_w) begin
                case (evt_w[ev_p + 1][15:13])
                3'b101: begin ev_sync = ev_sync + 1; ev_p = ev_p + 8; end
                3'b100: ev_p = ev_p + 2;
                3'b110, 3'b111: begin $display("events: bad record type"); errors = errors + 1; ev_p = ev_p + 2; end
                default: begin ev_n = ev_n + 1; ev_p = ev_p + 2; end
                endcase
            end
        end
    endtask

    // --- Scenario ---------------------------------------------------------------------------
    reg [31:0] v, t_pps, t_sync;
    integer p, typ, cnt, b, t_rule, nev;
    real tt, lat;
    initial begin
        for (i = 0; i < 4; i = i + 1) seqs[i] = 0;
        // first contact, FPGA_REFCLK still stopped: only the link clock is needed (QSPI: in
        // SDR; FMC: LINK_ID, a link register)
        #200;
`ifdef ECP5
        mcu.read_link(3'd0, v);
        if (v !== 32'h4843_5241) begin $display("LINK_ID without FPGA_REFCLK: %08x", v); errors = errors + 1; end
`else
        mcu.read_id_sdr(40.0, v);
        if (v !== 32'h4843_5241 || mcu.sdr_err) begin
            $display("SDR ID without FPGA_REFCLK: %08x, %0d unstable nibbles", v, mcu.sdr_err); errors = errors + 1;
        end
`endif
        refclk_run = 1'b1;
        #3000;
        // safe state at power-up: shield drivers and every output off, Pmod supply off,
        // target port released, LEDs off
        if (shield_oe_n !== 1'b1 || sio[NSH-1:4] !== {(NSH-4){1'bz}} || pmod !== 16'hzzzz || h_out !== 4'hz ||
            pmod_en !== 1'b0 || led_link !== 1'bz) begin
            $display("power-up: OE_N %b IO %b Pmod %b handler %b PMOD_EN %b LED %b", shield_oe_n, sio, pmod,
                     h_out, pmod_en, led_link);
            errors = errors + 1;
        end
        // (the SWDIO direction is read at its register: the yosys model of an unregistered
        // output stays x until its input changes once)
        if (swclk !== 1'bz || tdi !== 1'bz || u_tx !== 1'bz || odir !== 1'b0 || udir !== 1'b0 || dut.dir_q !== 1'b0) begin
            $display("power-up: port not released: SWCLK %b TDI %b UART TX %b DIR %b %b %b", swclk, tdi, u_tx, odir,
                     udir, dut.dir_q);
            errors = errors + 1;
        end
        rreg(8'h00, v); if (v !== 32'h4843_5241) begin $display("ID %08x", v); errors = errors + 1; end
        rreg(8'h01, v); if (v !== 32'h0002_0000) begin $display("VERSION %08x", v); errors = errors + 1; end
        rreg(8'h02, v); if (!v[8] || !v[10]) begin $display("PLL not locked or lock-lost flag clear: status %08x", v); errors = errors + 1; end
`ifndef ECP5
        mcu.read_id_sdr(100.0, v);                         // SDR between DTR transactions
        if (v !== 32'h4843_5241 || mcu.sdr_err) begin $display("SDR ID: %08x", v); errors = errors + 1; end
`endif
        // configuration
        wreg(8'h0D, 50);                                   // block timeout 50 us
        wreg(8'h10, 1);                                    // SWCLK 50 MHz
        wreg(8'h11, {2'd0, 6'd0, 8'd8, 5'd0, 1'b0, 2'd0, 2'd0, 6'd2 + SDLY_IO});
        wreg(8'h19, 15'd352);                              // SWO 50 MBd: 5.5 samples/bit
        wreg(8'h18, {8'd0, 8'd200, 8'd50, 5'd0, 1'b0, 2'd1});  // UART mode, gap 50 cycles
        wreg(8'h1C, 20'd80);                               // target UART 5 Mbaud (40 ns cycles)
        wreg(8'h40 + 8'h31, 32'h0000_000F);                // events on IO0..3
        wreg(8'h40 + 8'h32, 32'h0);
        wreg(8'h40 + 8'h02, 32'h0001_0000);
        // outputs written while disarmed stay off; the Pmod supply follows its register
        wreg(8'h40 + 8'h00, 32'hA5C3_0000);                // shield IO16..31 levels
        wreg(8'h40 + 8'h01, 32'hFFFF_0000);                // and enables
        wreg(8'h40 + 8'h03, 32'hFFFF_A55A);                // Pmod levels and enables
        wreg(8'h40 + 8'h35, 32'h5);                        // handler outputs 0 and 2 on
        wreg(8'h40 + 8'h36, 32'h1);                        // PMOD_EN
        #100;
        if (sio[NSH-1:16] !== {(NSH-16){1'bz}} || pmod !== 16'hzzzz || h_out !== 4'hz || pmod_en !== PM_ON) begin
            $display("disarmed: IO %b Pmod %b handler %b PMOD_EN %b", sio[31:16], pmod, h_out, pmod_en);
            errors = errors + 1;
        end
        // a rule enabled before arming stays off
        wreg(8'h40 + 8'h20, rule(6'd0, 2'b01, 1, 1, 6'd8, 2'd2, 0));
        rreg(8'h40 + 8'h22, v); if (v[25]) begin $display("rule enabled while disarmed"); errors = errors + 1; end
        wreg(8'h0A, 200);                                  // watchdog 200 us
        wreg(8'h0B, 32'h2131_4D41);                        // arm
        rreg(8'h0B, v); if (v[2:0] !== 3'b001) begin $display("not armed: ARM %b", v[2:0]); errors = errors + 1; end
        rreg(8'h02, v); if (v[10]) begin $display("lock-lost flag not cleared by arming"); errors = errors + 1; end
        wreg(8'h40 + 8'h21, 32'd10);                       // rule 0: 11 x 40 ns
        wreg(8'h40 + 8'h20, rule(6'd0, 2'b01, 1, 1, 6'd8, 2'd2, 0)); // IO0 rising -> IO8 toggles
        #100;
        if (shield_oe_n !== 1'b0) begin $display("OE_N not driven low when armed"); errors = errors + 1; end
        if (sio[NSH-1:16] !== SH_ARMED || pmod !== PM_ARMED || h_out !== 4'bz1z1) begin
            $display("armed: IO %h Pmod %h handler %b", sio[31:16], pmod, h_out); errors = errors + 1;
        end
        wreg(8'h0F, 2'b01);                                // LED_LINK on
        #(WDLY);
        if (led_link !== 1'b0 || led_spare !== 1'bz) begin $display("LEDs %b %b", led_link, led_spare); errors = errors + 1; end
        wreg(8'h0E, 1);                                    // SYNC_OUT by register
        #(WDLY);
        if (sync_out !== 1'b1) begin $display("SYNC_OUT %b", sync_out); errors = errors + 1; end
        wreg(8'h0E, 0);
        // PPS and SYNC_IN: three pulses 5 us apart, SYNC_IN 3 ns after PPS (20 ns units)
        tt = $realtime;
        for (i = 0; i < 3; i = i + 1) begin
            #(tt + 5000.0 * (i + 1) - $realtime) pps = 1'b1; #3 sync_in = 1'b1; #200 pps = 1'b0; sync_in = 1'b0;
            if (i == 1) begin rreg(8'h06, v); t_pps = v; rreg(8'h08, v); t_sync = v; end
        end
        rreg(8'h07, v); if (v != 3) begin $display("PPS count %0d", v); errors = errors + 1; end
        rreg(8'h09, v); if (v != 3) begin $display("SYNC_IN count %0d", v); errors = errors + 1; end
        rreg(8'h06, v); if (v - t_pps < 249 || v - t_pps > 251) begin $display("PPS period %0d x 20 ns", v - t_pps); errors = errors + 1; end
        if (t_sync - t_pps > 1) begin $display("PPS to SYNC_IN %0d x 20 ns for 3 ns", t_sync - t_pps); errors = errors + 1; end

        // take the target port: directions first, then the FPGA outputs
        wreg(8'h13, 1);
        #1000;
        rreg(8'h13, v);
        if (v[2:0] !== 3'b011 || odir !== 1'b1 || udir !== 1'b1 || swclk !== 1'b1 || u_tx !== 1'b1) begin
            $display("port taken: TGT_PORT %b DIR %b %b SWCLK %b UART TX %b", v[2:0], odir, udir, swclk, u_tx);
            errors = errors + 1;
        end

        // everything at once
        swo_run = 1'b1;
        `WB[0] = 0;
        // SWD queue: line reset, IDCODE, memory block write then read, marker
        q({16'd51, 8'd0, 8'h02}); q(32'hFFFF_FFFF); q(32'hFFFF_FFFF);
        q({16'd16, 8'd0, 8'h02}); q(32'h0000_E79E);
        q({16'd51, 8'd0, 8'h02}); q(32'hFFFF_FFFF); q(32'hFFFF_FFFF);
        q({16'd8, 8'd0, 8'h02});  q(32'h0);
        q(xfer(0, 1, 2'd0, 1));                            // IDCODE
        q(xfer(0, 0, 2'd2, 1)); q(32'h0);                  // SELECT
        q(xfer(1, 0, 2'd0, 1)); q(32'h2300_0012);          // CSW
        q(xfer(1, 0, 2'd1, 1)); q(32'h0000_0000);          // TAR
        q(xfer(1, 0, 2'd3, 200));
        for (i = 0; i < 200; i = i + 1) q(32'h5A00_0000 + i * 32'h0001_0003);
        send_q;
        q(xfer(1, 0, 2'd1, 1)); q(32'h0000_0000);          // TAR
        q(xfer(1, 1, 2'd3, 200));                          // block read (posted)
        q(xfer(0, 1, 2'd3, 1));                            // RDBUFF
        q({16'hCAFE, 8'd0, 8'h3F});                        // marker
        send_q;
        for (i = 0; i < 100; i = i + 1) `WB[i] = i;
        mcu.write_stream(1, 100);                          // UART, echoed by the target

        // raw IO edges and the UART, while the MCU reads blocks
        fork
            begin
                for (i = 0; i < 60; i = i + 1) begin : edges
                    #(500 + $urandom(seed) % 1500);
                    sio_drv[i % 4] = ~sio_drv[i % 4];
                    if (i % 4 == 0 && sio_drv[0]) begin
                        tt = $realtime;
                        @(sio[8]);
                        lat = $realtime - tt;
                        if (lat < 500 || lat > 700) begin
                            $display("rule latency %0.1f ns", lat); errors = errors + 1;
                        end
                    end
                end
            end
            run_for(400000);
        join
        // the SWD queue (about 0.5 ms at 50 MHz) and the last blocks
        while (n_swd < 211 && $time < 2500000) run_for(10000);
        swo_run = 1'b0;
        run_for(120000);                                   // beyond the 50 us block timeout

        // --- checks ---------------------------------------------------------------------------
        // SWD results: IDCODE + status, 3 write statuses, block write status, TAR status,
        // 200 read words + status, RDBUFF + status, marker
        if (n_swd != 2 + 3 + 1 + 1 + 201 + 2 + 1) begin
            $display("SWD results: %0d words", n_swd); errors = errors + 1;
        end else begin
            if (swd_res[0] !== 32'h6BA0_2477) begin $display("IDCODE %08x", swd_res[0]); errors = errors + 1; end
            if (swd_res[5] !== 32'h00C8_0001) begin $display("block write status %08x", swd_res[5]); errors = errors + 1; end
            for (i = 1; i < 200; i = i + 1)
                if (swd_res[7 + i] !== 32'h5A00_0000 + (i - 1) * 32'h0001_0003) begin
                    if (errors < 10) $display("read word %0d: %08x", i - 1, swd_res[7 + i]);
                    errors = errors + 1;
                end
            if (swd_res[208] !== 32'h5A00_0000 + 199 * 32'h0001_0003) begin
                $display("RDBUFF %08x", swd_res[208]); errors = errors + 1;
            end
            if (swd_res[210] !== 32'hCAFE_003F) begin $display("marker %08x", swd_res[210]); errors = errors + 1; end
        end
        // SWO: records of bytes 0, 1, 2 ...
        p = 0;
        while (p + 1 < n_swo_w) begin
            typ = swo_w[p + 1][15:14]; cnt = swo_w[p + 1][13:9] + 1; p = p + 2;
            n_swo_rec = n_swo_rec + 1;
            if (typ != 0) begin swo_bad = swo_bad + 1; cnt = 0; end
            for (k = 0; k < cnt; k = k + 1) begin
                b = k % 2 ? swo_w[p + k / 2][15:8] : swo_w[p + k / 2][7:0];
                if (b != (n_swo_b & 255)) swo_bad = swo_bad + 1;
                n_swo_b = n_swo_b + 1;
            end
            p = p + (cnt + 1) / 2;
        end
        if (swo_bad || n_swo_b != swo_sent) begin
            $display("SWO: %0d bytes received of %0d, %0d bad", n_swo_b, swo_sent, swo_bad); errors = errors + 1;
        end
        // events: one sync record then one record per edge (60 edges on IO0..3)
        parse_events;
        nev = ev_n;
        if (nev != 60 || ev_sync != 1) begin
            $display("events: %0d records for 60 edges, %0d sync", nev, ev_sync); errors = errors + 1;
        end
        if (n_urx != 100 || urx_bad) begin $display("UART echo: %0d bytes, %0d bad", n_urx, urx_bad); errors = errors + 1; end
        $display("blocks %0d (%0d payload bytes, %0d empty reads): SWD %0d words, SWO %0d bytes in %0d records, events %0d, UART %0d",
                 nblk, blk_bytes, n_empty, n_swd, n_swo_b, n_swo_rec, nev, n_urx);

        // +stall: the MCU stops reading blocks while SWD results and events pile up beyond
        // the stream FIFOs (run with a small SPRAM_AW). The engine must wait and lose
        // nothing; the event capture must drop records, flag it and resynchronise.
        if ($test$plusargs("stall")) begin
            n0 = n_swd;
            for (i = 0; i < 3; i = i + 1) begin
                q(xfer(1, 0, 2'd1, 1)); q(32'h0000_0000);  // TAR
                q(xfer(1, 1, 2'd3, 200));                  // block read (posted)
                q(xfer(0, 1, 2'd3, 1));                    // RDBUFF
            end
            q({16'hBEEF, 8'd0, 8'h3F});
            send_q;
            for (i = 0; i < 30; i = i + 1) begin           // 1.5 ms, 1,200 edges, no block read
                for (k = 0; k < 40; k = k + 1) begin #1250 sio_drv[k % 4] = ~sio_drv[k % 4]; end
                wreg(8'h0C, 0);
            end
            rreg(8'h02, v);
            if (v[1] !== 1'b1 || v[3] !== 1'b0 || v[4] !== 1'b0) begin
                $display("stall: status %08x (want events lost, engine waiting without error)", v);
                errors = errors + 1;
            end
            while (n_swd < n0 + 613 && $time < 11000000) run_for(10000);
            run_for(120000);
            if (n_swd != n0 + 613) begin
                $display("stall: %0d SWD result words of 613", n_swd - n0); errors = errors + 1;
            end else begin
                for (b = 0; b < 3; b = b + 1) begin
                    for (i = 1; i < 200; i = i + 1)
                        if (swd_res[n0 + 204 * b + 1 + i] !== 32'h5A00_0000 + (i - 1) * 32'h0001_0003) begin
                            if (errors < 10) $display("stall: read %0d word %0d: %08x", b, i - 1, swd_res[n0 + 204 * b + 1 + i]);
                            errors = errors + 1;
                        end
                    if (swd_res[n0 + 204 * b + 202] !== 32'h5A00_0000 + 199 * 32'h0001_0003) errors = errors + 1;
                end
                if (swd_res[n0 + 612] !== 32'hBEEF_003F) begin $display("stall: marker %08x", swd_res[n0 + 612]); errors = errors + 1; end
            end
            parse_events;
            if (ev_p != n_evt_w || ev_sync < 2 || ev_n >= 60 + 1200 || !flags_seen[1]) begin
                $display("stall: events %0d of 1260, %0d sync records, %0d words parsed of %0d, flags %02x",
                         ev_n, ev_sync, ev_p, n_evt_w, flags_seen);
                errors = errors + 1;
            end
            $display("stall: 613 SWD words kept, %0d events of 1260 with %0d sync records", ev_n, ev_sync);
        end

        // watchdog: stop kicking, every output must be released; PMOD_EN stays on
        #300000;
        rreg(8'h0B, v);
        if (v[1:0] !== 2'b10 || shield_oe_n !== 1'b1 || sio[NSH-1:4] !== {(NSH-4){1'bz}} || pmod !== 16'hzzzz ||
            h_out !== 4'hz || pmod_en !== PM_ON) begin
            $display("watchdog: arm/expired %b, OE_N %b, IO %b, Pmod %b, handler %b, PMOD_EN %b", v[1:0],
                     shield_oe_n, sio[31:4], pmod, h_out, pmod_en);
            errors = errors + 1;
        end
        // re-armed, the enables cleared by the expiry stay off until written again
        wreg(8'h0A, 1000);
        wreg(8'h0B, 32'h2131_4D41);
        #200;
        if (sio[NSH-1:4] !== {(NSH-4){1'bz}} || pmod !== 16'hzzzz || h_out !== 4'hz) begin
            $display("re-armed: IO %b Pmod %b handler %b (enables not cleared)", sio[31:4], pmod, h_out);
            errors = errors + 1;
        end

        // JTAG at 50 MHz, TDO on its own pin (TPD 5 ns each way, TCO 5 ns: delay 3)
        // (the TAP model took an x -> 1 TCK edge at time 0 with TMS unknown and cannot
        // leave X by itself; a real TAP leaves any state with the 5 x TMS 1 below)
        jt.ts = 0;
        jtag_sel = 1'b1;
        wreg(8'h11, {2'd0, 6'd0, 8'd8, 5'd0, 1'b0, 2'd1, 2'd0, 6'd3 + SDLY_IO});
        n0 = n_swd;
        q({16'd5, 8'h04, 8'h10}); q(32'h0);                // 5 x TMS 1
        q({16'd1, 8'h00, 8'h10}); q(32'h0);                // Run-Test/Idle
        q({16'd5, 8'h02, 8'h11}); q(32'h01);               // IR = IDCODE
        q({16'd32, 8'h01, 8'h11}); q(32'h0);               // DR scan, captured
        q({16'd32, 8'h01, 8'h11}); q(32'h0);
        q({16'hF00D, 8'd0, 8'h3F});
        send_q;
        while (n_swd < n0 + 3 && $time < 20000000) run_for(10000);
        if (n_swd != n0 + 3 || swd_res[n0] !== 32'h1000_0E31 || swd_res[n0 + 1] !== 32'h1000_0E31) begin
            $display("JTAG 50 MHz through the top: %0d words, IDCODE %08x %08x", n_swd - n0, swd_res[n0], swd_res[n0 + 1]);
            errors = errors + 1;
        end else $display("JTAG 50 MHz through the top: IDCODE %08x", swd_res[n0]);
        jtag_sel = 1'b0;

        // release the target port: FPGA outputs high-Z first, directions after
        wreg(8'h13, 0);
        #1000;
        rreg(8'h13, v);
        if (v[2:0] !== 3'b100 || odir !== 1'b0 || udir !== 1'b0 || swclk !== 1'bz || tdi !== 1'bz || u_tx !== 1'bz) begin
            $display("port released: TGT_PORT %b DIR %b %b SWCLK %b TDI %b UART TX %b", v[2:0], odir, udir, swclk, tdi, u_tx);
            errors = errors + 1;
        end
        // take and release back to back: the sequence must not overlap
        wreg(8'h13, 1); wreg(8'h13, 0); wreg(8'h13, 1);
        #1000;
        wreg(8'h13, 0);
        #1000;
        if (n_conflict) begin $display("port: %0d conflicts", n_conflict); errors = errors + 1; end

        // PLL lock lost with the reference clock stopped (MCU in reset): the outputs must
        // be released at once, without a clock edge
        wreg(8'h40 + 8'h01, 32'hFFFF_0000);
        wreg(8'h40 + 8'h03, 32'hFFFF_A55A);
        wreg(8'h40 + 8'h35, 32'hF);
        wreg(8'h0C, 0);
        #200;
        if (shield_oe_n !== 1'b0 || sio[NSH-1:16] !== SH_ARMED || pmod !== PM_ARMED || h_out !== 4'b1111) begin
            $display("before the lock loss: OE_N %b IO %h Pmod %h handler %b", shield_oe_n, sio[31:16], pmod, h_out);
            errors = errors + 1;
        end
        refclk_run = 1'b0;
        #100;
        dut.pll.LOCK = 1'b0;
        #20;
        if (shield_oe_n !== 1'b1 || sio[NSH-1:16] !== {(NSH-16){1'bz}} || pmod !== 16'hzzzz || h_out !== 4'hz || pmod_en !== PM_ON) begin
            $display("lock lost, no clock: OE_N %b IO %b Pmod %b handler %b PMOD_EN %b", shield_oe_n, sio[31:16], pmod,
                     h_out, pmod_en);
            errors = errors + 1;
        end
        #2000;
        refclk_run = 1'b1;
        #1000;
        dut.pll.LOCK = 1'b1;
        #1000;
        rreg(8'h0B, v);
        if (v[2:0] !== 3'b100) begin $display("after the lock loss: ARM %b", v[2:0]); errors = errors + 1; end
        rreg(8'h02, v);
        if (!v[10] || !v[5]) begin $display("after the lock loss: STATUS %08x", v); errors = errors + 1; end
        wreg(8'h0B, 32'h2131_4D41);
        #200;
        if (sio[NSH-1:16] !== {(NSH-16){1'bz}} || pmod !== 16'hzzzz || h_out !== 4'hz || pmod_en !== PM_ON) begin
            $display("re-armed after the lock loss: IO %b Pmod %b handler %b PMOD_EN %b (enables not cleared)",
                     sio[31:16], pmod, h_out, pmod_en);
            errors = errors + 1;
        end
        rreg(8'h0B, v); if (v[2:0] !== 3'b001) begin $display("re-arm: ARM %b", v[2:0]); errors = errors + 1; end
        // arming refused while the PLL is not locked
        dut.pll.LOCK = 1'b0;
        #100;
        dut.pll.LOCK = 1'b1;
        #100;
        wreg(8'h0B, 0);
        dut.pll.LOCK = 1'b0;
        wreg(8'h0B, 32'h2131_4D41);
        rreg(8'h0B, v); if (v[0]) begin $display("armed without the PLL lock"); errors = errors + 1; end
        dut.pll.LOCK = 1'b1;

        $display("tb_top: %0d errors", errors);
        if (errors) $display("FAIL"); else $display("PASS");
        $finish;
    end
    initial begin #30000000; $display("timeout"); $display("FAIL"); $finish; end
endmodule
