// Test bench of the SWO path: pin IO cell (yosys model) sampled at 275 MS/s, the three
// decoders (UART, Manchester, run lengths), the clock-domain FIFO and the packer into
// a SPRAM FIFO, whose records are parsed and checked (bytes and timestamps).
//
// Plusargs: +mode=1|2|3 +rate=<Mbit/s> +eps=<rate offset> +n=<bytes>
`timescale 1ns/1ps
module tb_swo;
    integer mode, n, seed = 7, errors = 0;
    real rate, eps;
    reg sclk = 1'b0, clk_s = 1'b0, clk_r = 1'b0;
    always #10 sclk = ~sclk;
    initial begin
        #2.1;
        forever begin
            #3.63636 clk_s = 1'b1; clk_r = ~clk_r;
            #3.63636 clk_s = 1'b0;
        end
    end
    reg [31:0] now = 0;
    always @(posedge sclk) now <= now + 1;
    wire [15:0] tgray = now[15:0] ^ (now[15:0] >> 1);

    reg line = 1'b1;
    wire d_rise, d_fall;
    wire pin = line;
    SB_IO #(.PIN_TYPE(6'b0000_00)) io (.PACKAGE_PIN(pin), .INPUT_CLK(clk_s),
        .CLOCK_ENABLE(1'b1), .D_IN_0(d_rise), .D_IN_1(d_fall));

    reg  [1:0]  cfg_mode = 0;
    reg  [14:0] period;
    reg  [11:0] t15, t25;
    wire        re, rempty, ovf, tdo;
    wire [31:0] rd;
    swo_path dut (.clk_s(clk_s), .clk_r(clk_r), .locked(1'b1), .d_rise(d_rise), .d_fall(d_fall),
        .tdo_q(tdo), .sclk(sclk), .mode(cfg_mode), .period(period), .m_t15(t15), .m_t25(t25),
        .m_pol(1'b0), .runs_max(8'd200), .tgray(tgray), .re(re), .rd(rd), .rempty(rempty),
        .ovf(ovf), .flush(1'b0));

    wire        we, wslot_we, wready, wreserve, wcommit, lost;
    wire [1:0]  wslot;
    wire [15:0] wd, wfree, level, frd;
    reg         pop = 1'b0;
    wire        rvalid;
    swo_packer pk (.clk(sclk), .rst(1'b0), .now(now), .gap(8'd50), .re(re), .rd(rd),
        .rempty(rempty), .we(we), .wslot_we(wslot_we), .wslot(wslot), .wd(wd), .wready(wready),
        .wreserve(wreserve), .wcommit(wcommit), .wfree(wfree), .lost(lost));
    spram_fifo #(.NB(2), .RES(1)) sf (.clk(sclk), .rst(1'b0), .we(we), .wslot_we(wslot_we), .wslot(wslot),
        .wd(wd), .wready(wready), .wreserve(wreserve), .wcommit(wcommit), .wfree(wfree),
        .pop(pop), .rvalid(rvalid), .rd(frd), .level(level));

    // Stream drain into an array.
    reg [15:0] words [0:200000];
    integer nw = 0;
    always @(posedge sclk) begin
        pop <= level != 0 && !pop;
        if (rvalid) begin words[nw] = frd; nw = nw + 1; end
    end

    // --- Line generators ------------------------------------------------------------------
    reg [7:0] tx [0:100000];
    real      t_end [0:100000];      // end of each byte (ns)
    task nrz_byte(input [7:0] b, input real tb);
        integer k;
        begin
            line = 1'b0; #(tb);
            for (k = 0; k < 8; k = k + 1) begin line = b[k]; #(tb); end
            line = 1'b1; #(tb);
        end
    endtask
    // Manchester: a 1 is high then low; packets of 1..8 bytes, idle low between
    task man_bit(input b, input real h);
        begin line = b; #(h); line = ~b; #(h); end
    endtask
    task man_packet(input integer first, input integer cnt, input real h);
        integer k, j;
        begin
            man_bit(1'b1, h);                               // start bit
            for (j = 0; j < cnt; j = j + 1) begin
                for (k = 0; k < 8; k = k + 1) man_bit(tx[first + j][k], h);
                t_end[first + j] = $realtime;
            end
            line = 1'b0; #(4 * h);                          // idle
        end
    endtask

    // --- Record parser ---------------------------------------------------------------------
    integer p, nb, typ, cnt, k, nrec, runs, rmin, i;
    reg [24:0] ts;
    real dtmax, dtv, tsum;
    task parse;
        begin
            p = 0; nb = 0; nrec = 0; runs = 0; dtmax = 0; rmin = 99999; tsum = 0;
            while (p + 1 < nw) begin
                ts  = {words[p + 1][8:0], words[p]};
                typ = words[p + 1][15:14];
                cnt = words[p + 1][13:9] + 1;
                p = p + 2;
                nrec = nrec + 1;
                if (typ == 0) begin
                    // time of the record = arrival of its first byte; compare with the end
                    // of that byte on the line
                    dtv = ts * 20.0 - t_end[nb];
                    if (dtv < 0) dtv = -dtv;
                    if (dtv > dtmax) dtmax = dtv;
                    for (k = 0; k < cnt; k = k + 1) begin
                        if ((k % 2 ? words[p + k / 2][15:8] : words[p + k / 2][7:0]) !== tx[nb]) begin
                            if (errors < 10) $display("byte %0d: got %02x want %02x", nb,
                                k % 2 ? words[p + k / 2][15:8] : words[p + k / 2][7:0], tx[nb]);
                            errors = errors + 1;
                        end
                        nb = nb + 1;
                    end
                    p = p + (cnt + 1) / 2;
                end else if (typ == 1) begin
                    for (k = 0; k < cnt; k = k + 1) begin
                        i = words[p + k][12:0];
                        if (i < rmin) rmin = i;
                        tsum = tsum + i;
                        runs = runs + 1;
                    end
                    p = p + cnt;
                end else begin
                    if (errors < 10) $display("record type %0d", typ);
                    errors = errors + 1;
                end
            end
        end
    endtask

    real tb, h, est, bits;
    reg [7:0] lastbit;
    initial begin
        if (!$value$plusargs("mode=%d", mode)) mode = 1;
        if (!$value$plusargs("rate=%f", rate)) rate = 50.0;
        if (!$value$plusargs("eps=%f", eps)) eps = 0.03;
        if (!$value$plusargs("n=%d", n)) n = 3000;
        for (i = 0; i < n; i = i + 1) tx[i] = $random(seed);
        tb = 1000.0 / (rate * (1.0 + eps));
        h  = tb / 2.0;
        period = $rtoi(275.0 / rate * 64.0 + 0.5);
        t15 = $rtoi(1.5 * 275.0 / (2.0 * rate) + 0.5);
        t25 = $rtoi(2.5 * 275.0 / (2.0 * rate) + 0.5);
        #500;
        cfg_mode = mode;
        #2000;
        if (mode == 1) begin
            for (i = 0; i < n; i = i + 1) begin
                nrz_byte(tx[i], tb);
                t_end[i] = $realtime - tb;   // after the sample of bit 7 (stop bit start)
                if (i % 97 == 96) #(3000);   // gaps: records close on silence
            end
        end else if (mode == 2) begin
            line = 1'b0; #200;
            i = 0;
            while (i < n) begin
                k = 1 + $random(seed) % 8; if (k < 1) k = -k + 1; if (k > 8) k = 8;
                if (i + k > n) k = n - i;
                man_packet(i, k, h);
                i = i + k;
                if (i % 5 == 0) #(2000);
            end
        end else begin
            // runs: NRZ bytes at `rate`, the firmware estimate is checked
            for (i = 0; i < 40; i = i + 1) nrz_byte(tx[i], tb);
        end
        #20000;
        parse;
        if (mode == 3) begin
            // firmware estimate: start from the shortest run, then refine 4 times:
            // bits per run = round(run / period), period = total / bits
            est = rmin;
            repeat (4) begin
                bits = 0; tsum = 0; p = 0;
                while (p + 1 < nw) begin
                    cnt = words[p + 1][13:9] + 1; p = p + 2;
                    for (k = 0; k < cnt; k = k + 1) begin
                        i = words[p + k][12:0];
                        bits = bits + $rtoi(1.0 * i / est + 0.5);
                        tsum = tsum + i;
                    end
                    p = p + cnt;
                end
                est = tsum / bits;
            end            est = 275.0 / est;
            $display("runs %0d, shortest %0d samples, estimated %0.3f Mbit/s for %0.3f (%0.3f %%)",
                     runs, rmin, est, rate * (1.0 + eps), 100.0 * (est / (rate * (1.0 + eps)) - 1.0));
            if (runs < 100 || (est / (rate * (1.0 + eps)) - 1.0) > 0.003 ||
                (est / (rate * (1.0 + eps)) - 1.0) < -0.003) errors = errors + 1;
        end else begin
            if (nb != n) begin $display("received %0d of %0d bytes", nb, n); errors = errors + 1; end
            $display("records %0d, bytes %0d, largest time error %0.0f ns", nrec, nb, dtmax);
            if (dtmax > 400) errors = errors + 1;
        end
        if (ovf) begin $display("FIFO overflow"); errors = errors + 1; end
        $display("tb_swo mode %0d rate %0.2f eps %0.3f: %0d errors", mode, rate, eps, errors);
        if (errors) $display("FAIL"); else $display("PASS");
        $finish;
    end
endmodule
