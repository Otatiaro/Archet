// Captures alone (build_ecp5.py scope / la): sample clock on `clk`, system side on `sclk`;
// inputs from a shift register, outputs folded into one pin.
module wrap_scope (input wire clk, input wire sclk, input wire din, output reg dout = 1'b0);
    reg [63:0] sr = 0;
    always @(posedge sclk) sr <= {sr[62:0], din};
    reg [15:0] adc = 0;
    always @(posedge clk) adc <= {adc[14:0], din};
    wire [31:0] rd;
    wire [15:0] level, rdata;
    wire rv, lost;
    scope_cap #(.DA(12)) cap (.aclk(clk), .adc_a(adc[7:0]), .adc_b(adc[15:8]), .clk(sclk), .rst(sr[0]),
        .wr_stb(sr[1]), .wr_addr(sr[9:2]), .wr_data(sr[41:10]), .rd_addr(sr[49:42]), .rd_data(rd),
        .level(level), .pop(sr[50]), .rvalid(rv), .rdata(rdata), .lost(lost));
    always @(posedge sclk) dout <= ^{rd, level, rdata, rv, lost};
endmodule

module wrap_la (input wire clk, input wire sclk, input wire din, output reg dout = 1'b0);
    reg [63:0] sr = 0;
    always @(posedge sclk) sr <= {sr[62:0], din};
    reg [15:0] smp = 0;
    always @(posedge clk) smp <= {smp[14:0], din};
    wire [31:0] rd;
    wire [15:0] level, rdata;
    wire rv;
    la_cap #(.NCH(16), .DA(11)) cap (.sclk(clk), .smp(smp), .clk(sclk), .rst(sr[0]),
        .wr_stb(sr[1]), .wr_addr(sr[9:2]), .wr_data(sr[41:10]), .rd_addr(sr[49:42]), .rd_data(rd),
        .level(level), .pop(sr[50]), .rvalid(rv), .rdata(rdata));
    always @(posedge sclk) dout <= ^{rd, level, rdata, rv};
endmodule
