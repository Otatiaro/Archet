// Wide counter: q <= load ? d : en ? q + 1 (q - 1 with DOWN) : q, starting at 0.
// On the Spartan-6 (XC6S) it is the P register of a DSP48A1, whose adder does the
// counting and the loading (OPMODE set every cycle): the fabric keeps none of its LUTs,
// flip-flops or carry chain (16 DSP48A1 in the XC6SLX9, none used otherwise).
// Elsewhere (iCE40 simulation models) it is the same counter in the fabric.
//   X = D:A:B (the load value) or 0; Z = P or 0; P = Z + (X + CIN), or Z - (X + CIN)
//   load: X = D:A:B, Z = 0, CIN = 0;  count: X = 0, Z = P, CIN = 1, add or subtract.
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
`ifdef XC6S
    wire [47:0] dab = {{(48 - W){1'b0}}, d};
    wire [47:0] p;
    wire [7:0]  opmode = load ? 8'b0000_0011 : {DOWN ? 1'b1 : 1'b0, 1'b0, 1'b1, 1'b0, 2'b10, 2'b00};
    DSP48A1 #(
        .A0REG(0), .A1REG(0), .B0REG(0), .B1REG(0), .CARRYINREG(0), .CARRYINSEL("OPMODE5"),
        .CARRYOUTREG(0), .CREG(0), .DREG(0), .MREG(0), .OPMODEREG(0), .PREG(1), .RSTTYPE("SYNC")
    ) dsp (
        .CLK(clk), .A(dab[35:18]), .B(dab[17:0]), .D({6'd0, dab[47:36]}), .C(48'd0), .PCIN(48'd0),
        .CARRYIN(1'b0), .OPMODE(opmode),
        .CEA(1'b0), .CEB(1'b0), .CEC(1'b0), .CED(1'b0), .CEM(1'b0), .CECARRYIN(1'b0),
        .CEOPMODE(1'b0), .CEP(load || en),
        .RSTA(1'b0), .RSTB(1'b0), .RSTC(1'b0), .RSTD(1'b0), .RSTM(1'b0), .RSTCARRYIN(1'b0),
        .RSTOPMODE(1'b0), .RSTP(1'b0),
        .P(p), .M(), .BCOUT(), .PCOUT(), .CARRYOUT(), .CARRYOUTF());
    assign q = p[W-1:0];
`else
    reg [W-1:0] r = 0;
    always @(posedge clk)
        if (load) r <= d;
        else if (en) r <= DOWN ? r - 1'b1 : r + 1'b1;
    assign q = r;
`endif
endmodule
