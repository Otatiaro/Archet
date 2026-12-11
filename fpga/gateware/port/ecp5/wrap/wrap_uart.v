// UART bridge alone (build_ecp5.py uart): its maximum clock on the LFE5U-25F-6, hence its
// maximum baud rate (4 cycles per bit at least).
module wrap_uart (input wire clk, input wire din, input wire rx, output reg dout = 1'b0, output wire tx);
    reg [29:0] sr = 0;
    always @(posedge clk) sr <= {sr[28:0], din};
    wire        t_re, r_we;
    wire [15:0] r_wd;
    uart u (.clk(clk), .rst(sr[29]), .div(sr[19:0]), .t_empty(sr[20]), .t_re(t_re), .t_rd(sr[28:21]),
        .tx(tx), .rx_pin(rx), .r_we(r_we), .r_wd(r_wd));
    always @(posedge clk) dout <= ^{t_re, r_we, r_wd};
endmodule
