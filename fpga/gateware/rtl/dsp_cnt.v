// Wide counter: q <= load ? d : en ? q + 1 (q - 1 with DOWN) : q, starting at 0.
// Fabric counter. It held a DSP48A1 variant for the Spartan-6, dropped with that FPGA.
module dsp_cnt #(
    parameter W = 25,       // <= 48
    parameter DOWN = 0
) (
    input  wire         clk,
    input  wire         load,
    input  wire [W-1:0] d,
    input  wire         en,
    output wire [W-1:0] q
);
    reg [W-1:0] r = 0;
    always @(posedge clk)
        if (load) r <= d;
        else if (en) r <= DOWN ? r - 1'b1 : r + 1'b1;
    assign q = r;
endmodule
