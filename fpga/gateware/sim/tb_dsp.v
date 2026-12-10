// Test bench of dsp_cnt as built for the Spartan-6 (-DXC6S): the DSP48A1 counter (yosys
// Xilinx cell model) against a reference counter, under random loads and enables: a
// 25-bit down counter (rule delays) and a 48-bit up counter (time base), plus the wrap of
// the 48-bit counter and the borrow of the 25-bit one.
`timescale 1ns/1ps
module tb_dsp;
    integer errors = 0, seed = 3, i;
    reg clk = 1'b0;
    always #10 clk = ~clk;
    reg         ld = 1'b0, en = 1'b0, ld48 = 1'b0, en48 = 1'b0;
    reg  [24:0] d = 0;
    reg  [47:0] d48 = 0;
    wire [24:0] q;
    wire [47:0] q48;
    dsp_cnt #(.W(25), .DOWN(1)) c25 (.clk(clk), .load(ld), .d(d), .en(en), .q(q));
    dsp_cnt #(.W(48), .DOWN(0)) c48 (.clk(clk), .load(ld48), .d(d48), .en(en48), .q(q48));
    reg [24:0] r = 0;
    reg [47:0] r48 = 0;
    always @(posedge clk) begin
        if (ld) r <= d; else if (en) r <= r - 1'b1;
        if (ld48) r48 <= d48; else if (en48) r48 <= r48 + 1'b1;
    end
    always @(negedge clk) begin
        if (q !== r || q48 !== r48) begin
            if (errors < 10) $display("%0t: q %h want %h, q48 %h want %h", $time, q, r, q48, r48);
            errors = errors + 1;
        end
    end
    initial begin
        for (i = 0; i < 20000; i = i + 1) begin
            @(posedge clk) #1;
            ld = $urandom(seed) % 50 == 0;
            en = $urandom(seed) % 3 != 0;
            d  = {1'b0, $urandom(seed)} & 25'h0FF_FFFF;
            ld48 = $urandom(seed) % 500 == 0;
            en48 = $urandom(seed) % 8 != 0;
            d48 = i == 100 ? 48'hFFFF_FFFF_FFF0 : {$urandom(seed), $urandom(seed)};
            if (i == 100) ld48 = 1'b1;
            if (i == 200) begin ld = 1'b1; d = 25'd3; end
        end
        @(posedge clk) #1 ld = 1'b0; ld48 = 1'b0;
        repeat (4) @(posedge clk);
        $display("tb_dsp: %0d errors", errors);
        if (errors) $display("FAIL"); else $display("PASS");
        $finish;
    end
endmodule
