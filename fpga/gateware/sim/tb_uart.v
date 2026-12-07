// Test bench of the target UART bridge: TX checked by a line receiver model, RX fed
// by a line transmitter model with a rate offset, at several baud rates.
`timescale 1ns/1ps
module tb_uart;
    integer errors = 0, seed = 3, i, k;
    reg clk = 1'b0;
    always #10 clk = ~clk;
    real baud, eps;
    reg  [19:0] div;
    reg  [7:0] tq [0:1023];
    integer tq_w = 0, tq_r = 0;
    wire t_empty = tq_w == tq_r;
    wire t_re;
    reg  [7:0] t_rd;
    always @(posedge clk) if (t_re) begin t_rd <= tq[tq_r]; tq_r <= tq_r + 1; end
    wire tx, r_we;
    wire [15:0] r_wd;
    reg  rx = 1'b1;
    uart dut (.clk(clk), .rst(1'b0), .div(div), .t_empty(t_empty), .t_re(t_re), .t_rd(t_rd),
              .tx(tx), .rx_pin(rx), .r_we(r_we), .r_wd(r_wd));

    // TX checker: samples the middle of each bit of the nominal rate
    reg [7:0] exp_tx [0:1023];
    integer ntx = 0;
    real tb;
    always @(negedge tx) begin : rcv
        reg [7:0] b;
        integer j;
        #(tb * 1.5);
        for (j = 0; j < 8; j = j + 1) begin b[j] = tx; #(tb); end
        if (b !== exp_tx[ntx] || tx !== 1'b1) begin
            if (errors < 10) $display("TX byte %0d: got %02x want %02x stop %b", ntx, b, exp_tx[ntx], tx);
            errors = errors + 1;
        end
        ntx = ntx + 1;
    end
    // RX expected
    reg [7:0] exp_rx [0:1023];
    integer nrx = 0;
    always @(posedge clk) if (r_we) begin
        if (r_wd !== {8'h00, exp_rx[nrx]}) begin
            if (errors < 10) $display("RX byte %0d: got %04x want %02x", nrx, r_wd, exp_rx[nrx]);
            errors = errors + 1;
        end
        nrx = nrx + 1;
    end
    task send_rx(input [7:0] b, input real t);
        begin
            rx = 0; #(t);
            for (k = 0; k < 8; k = k + 1) begin rx = b[k]; #(t); end
            rx = 1; #(t);
        end
    endtask

    integer r;
    real rates [0:3];
    initial begin
        rates[0] = 0.1152; rates[1] = 0.9216; rates[2] = 3.0; rates[3] = 10.0;
        for (r = 0; r < 4; r = r + 1) begin
            baud = rates[r];
            tb = 1000.0 / baud;
            div = $rtoi(50.0 / baud * 16.0 + 0.5);
            tq_w = 0; tq_r = 0; ntx = 0; nrx = 0;
            for (i = 0; i < 64; i = i + 1) begin exp_tx[i] = $random(seed); tq[i] = exp_tx[i]; end
            tq_w = 64;
            for (i = 0; i < 64; i = i + 1) begin
                exp_rx[i] = $random(seed);
                send_rx(exp_rx[i], tb * (i % 2 ? 1.02 : 0.98));
            end
            #(tb * 700);
            if (ntx != 64 || nrx != 64) begin
                $display("%0.4f Mbaud: tx %0d rx %0d of 64", baud, ntx, nrx); errors = errors + 1;
            end
            $display("%0.4f Mbaud (div %0d/16): errors so far %0d", baud, div, errors);
        end
        $display("tb_uart: %0d errors", errors);
        if (errors) $display("FAIL"); else $display("PASS");
        $finish;
    end
endmodule
