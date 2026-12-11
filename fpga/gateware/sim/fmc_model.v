// Model of the FMC of the STM32H723 in synchronous multiplexed PSRAM mode, 16 bits, as the
// firmware will set it (fmc_slave.v): continuous FMC_CLK (CCLKEN), burst reads and writes,
// WAITEN with WAITCFG = 0, DATLAT.
//
// The outputs change TD after a falling edge (DS13313 tables 68 and 69: at most 3 ns);
// data and NWAIT are sampled on the rising edges. Timing checks at the pins of the MCU
// (the bench adds the board and the clock-to-out of the FPGA): read data set up TSU
// before the edge, NWAIT set up TSU_W and held TH_W after it (DS13313 table 68: 3, 3 and
// 2.5 ns); violations are counted in `t_err`.
//
// Reads: NOE low after the address phase; with WAITCFG = 0 NWAIT low on an edge makes
// the next beat a wait state. After the last wanted beat the model reads PARA more beats
// (ES0491 2.7.1: two spurious reads at the end of each synchronous burst), then NE rises.
// Writes: NWE low from the address phase on; a beat in a wait state is presented again.
`timescale 1ns/1ps
module fmc_model #(
    parameter real    T = 15.0,             // FMC_CLK period
    parameter integer DATLAT = 4,
    parameter real    TD = 2.0,             // outputs after the falling edge
    parameter real    TSU = 3.0,
    parameter real    TSU_W = 3.0,
    parameter real    TH_W = 2.5,
    parameter integer PARA = 2,
    parameter integer BUSTURN = 4           // FMC_CLK cycles with NE high between bursts
) (
    output reg         clk = 1'b0,
    output reg         ne = 1'b1,
    output reg         nl = 1'b1,
    output reg         noe = 1'b1,
    output reg         nwe = 1'b1,
    output reg  [15:0] ad_o = 0,            // AD driven by the MCU while ad_e
    output reg         ad_e = 1'b0,
    input  wire [15:0] ad,                  // AD as seen by the MCU
    input  wire        nwait
);
    always #(T / 2) clk = ~clk;

    reg  [15:0] rbuf [0:4095];
    reg  [15:0] wbuf [0:4095];
    integer t_err = 0, beats_waited = 0;

    // timing checks
    realtime ad_t = 0, nw_t = 0, last_s = -100;
    always @(ad) ad_t = $realtime;
    always @(nwait) begin
        if (!ne && $realtime - last_s < TH_W) begin
            if (t_err < 10) $display("%0t: FMC: NWAIT hold %0.2f ns", $time, $realtime - last_s);
            t_err = t_err + 1;
        end
        nw_t = $realtime;
    end
    task check_nwait;
        begin
            if ($realtime - nw_t < TSU_W) begin
                if (t_err < 10) $display("%0t: FMC: NWAIT setup %0.2f ns", $time, $realtime - nw_t);
                t_err = t_err + 1;
            end
            last_s = $realtime;
        end
    endtask
    task check_data;
        begin
            if ($realtime - ad_t < TSU) begin
                if (t_err < 10) $display("%0t: FMC: data setup %0.2f ns", $time, $realtime - ad_t);
                t_err = t_err + 1;
            end
        end
    endtask

    task fall; begin @(negedge clk); #(TD); end endtask

    // address phase: NE and NL low, the address on AD, through one rising edge
    task addr_phase(input [15:0] a, input w);
        begin
            fall;
            ne = 1'b0; nl = 1'b0; nwe = !w; ad_o = a; ad_e = 1'b1;
            @(posedge clk);                 // the address edge
            fall;
            nl = 1'b1;
            if (!w) begin ad_e = 1'b0; noe = 1'b0; end
        end
    endtask
    task end_burst;
        begin
            fall;
            ne = 1'b1; noe = 1'b1; nwe = 1'b1; ad_e = 1'b0;
            repeat (BUSTURN) @(posedge clk);
        end
    endtask

    // burst read of n half-words from address a into rbuf
    task read(input [15:0] a, input integer n);
        integer got, e, wait_next;
        begin
            addr_phase(a, 1'b0);
            got = 0; e = 0; wait_next = 0;
            // edges after the address edge: the first beat on edge DATLAT + 2; NWAIT
            // sampled from the edge before it
            while (got < n + PARA) begin
                @(posedge clk);
                e = e + 1;
                if (e >= DATLAT + 2) begin
                    if (wait_next) beats_waited = beats_waited + 1;
                    else begin
                        check_data;
                        if (got < n) rbuf[got] = ad;
                        got = got + 1;
                    end
                end
                if (e >= DATLAT + 1) begin
                    check_nwait;
                    wait_next = !nwait;
                end
            end
            end_burst;
        end
    endtask

    // burst write of n half-words from wbuf to address a
    task write(input [15:0] a, input integer n);
        integer sent, e, wait_next;
        begin
            addr_phase(a, 1'b1);
            sent = 0; e = 1; wait_next = 0;
            // data of beat 0 before edge DATLAT + 2; NWAIT sampled from the edge before
            while (sent < n) begin
                if (e >= DATLAT + 1) ad_o = wbuf[sent];
                @(posedge clk);
                if (e >= DATLAT + 2) begin
                    if (wait_next) beats_waited = beats_waited + 1;
                    else sent = sent + 1;
                end
                if (e >= DATLAT + 1) begin
                    check_nwait;
                    wait_next = !nwait;
                end
                e = e + 1;
                if (sent < n) fall;
            end
            end_burst;
        end
    endtask

    // firmware helpers: registers (32 bits as two half-words), link registers, streams
    task write_reg(input [7:0] r, input [31:0] v);
        begin wbuf[0] = v[15:0]; wbuf[1] = v[31:16]; write({7'b1000000, r, 1'b0}, 2); end
    endtask
    task read_reg(input [7:0] r, output [31:0] v);
        begin read({7'b1000000, r, 1'b0}, 2); v = {rbuf[1], rbuf[0]}; end
    endtask
    task read_link(input [2:0] r, output [31:0] v);
        begin read({13'h1800, r}, 2); v = {rbuf[1], rbuf[0]}; end
    endtask
    task write_link(input [2:0] r, input [31:0] v);
        begin wbuf[0] = v[15:0]; wbuf[1] = v[31:16]; write({13'h1800, r}, 2); end
    endtask
    // n bytes of stream id from wbuf as bytes (low byte first in each half-word)
    reg [7:0] sbuf [0:8191];
    task write_stream(input [1:0] id, input integer n);
        integer i, m;
        begin
            m = n / 2;
            for (i = 0; i < m; i = i + 1) wbuf[i] = {sbuf[2 * i + 1], sbuf[2 * i]};
            if (m) write({2'b01, 1'b0, id, 1'b0, 10'd0}, m);
            if (n % 2) begin wbuf[0] = {8'd0, sbuf[n - 1]}; write({2'b01, 1'b0, id, 1'b1, 10'd0}, 1); end
        end
    endtask
endmodule
