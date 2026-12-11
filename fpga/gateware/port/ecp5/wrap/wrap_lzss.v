// LZSS compressor alone, for area and timing (build_ecp5.py lzss): inputs from a shift
// register, outputs folded into one pin.
module wrap_lzss (input wire clk, input wire din, output reg dout = 1'b0);
    reg [11:0] sr = 0;
    always @(posedge clk) sr <= {sr[10:0], din};
    wire        i_ready, o_valid, o_last;
    wire [15:0] o_data;
    wire [1:0]  o_nb;
    lzss_enc enc (.clk(clk), .rst(sr[11]), .i_valid(sr[10]), .i_end(sr[9] & sr[8]),
        .i_data(sr[7:0]), .i_ready(i_ready), .o_valid(o_valid), .o_data(o_data), .o_nb(o_nb),
        .o_last(o_last), .o_ready(sr[8]));
    always @(posedge clk) dout <= ^{i_ready, o_valid, o_last, o_data, o_nb};
endmodule
