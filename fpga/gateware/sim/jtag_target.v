// Behavioural JTAG target: IEEE 1149.1 TAP with a 5-bit IR, IDCODE (IR 0x01, the
// RISC-V default), a 32-bit test data register (IR 0x08, captures its last update),
// a 41-bit register shaped like the RISC-V DMI (IR 0x11) and BYPASS (IR 0x1F).
// TDO changes TCO after the falling edge of TCK.
//
// With CJTAG = 1 the TAP sits behind an IEEE 1149.7 adapter on two wires (TCKC,
// TMSC): a selection escape (6 or 7 TMSC edges with TCKC high), then the activation
// packet OAC 1100, EC 1000, CP 0000 (sent LSB first, sampled on TCKC rising) puts it
// in OScan1: three TCKC cycles per TCK: nTDI, TMS (host), TDO (target drives TMSC from
// the falling edge that starts the slot until the next falling edge).
module jtag_target #(
    parameter real    TCO = 5.0,
    parameter integer CJTAG = 0,
    parameter [31:0]  IDCODE = 32'h1000_0E31
) (
    input  wire tck_in,     // TCK, or TCKC
    input  wire tms_in,     // TMS (4-wire)
    input  wire tdi_in,
    output wire tdo_out,
    inout  wire tmsc        // TMSC (2-wire)
);
    // ---------------------------------------------------------------- TAP ---------------
    localparam TLR = 0, RTI = 1, SDR = 2, CDR = 3, SHDR = 4, E1DR = 5, PDR = 6, E2DR = 7,
               UDR = 8, SIR = 9, CIR = 10, SHIR = 11, E1IR = 12, PIR = 13, E2IR = 14, UIR = 15;
    integer ts = TLR;
    reg [4:0]  ir = 5'h01, irs;
    reg [40:0] dr;
    reg [31:0] test_reg = 32'h0;
    reg [40:0] dmi_reg = 41'h0;
    reg        tdo_r = 1'b0;
    integer    n_tck = 0;

    reg  tck, tms, tdi;
    task tap_clock;           // one rising edge of the inner TCK
        begin
            n_tck = n_tck + 1;
            case (ts)
            CDR: dr = (ir == 5'h01) ? {9'd0, IDCODE} : (ir == 5'h08) ? {9'd0, test_reg} :
                      (ir == 5'h11) ? dmi_reg : 41'd0;
            SHDR: dr = (ir == 5'h01 || ir == 5'h08) ? {9'd0, tdi, dr[31:1]} :
                       (ir == 5'h11) ? {tdi, dr[40:1]} : {40'd0, tdi};
            CIR: irs = 5'b00001;
            SHIR: irs = {tdi, irs[4:1]};
            UDR: ;
            default: ;
            endcase
            if (ts == UDR) begin
                if (ir == 5'h08) test_reg = dr[31:0];
                if (ir == 5'h11) dmi_reg = dr ^ 41'h155_5555_5555;
            end
            if (ts == UIR) ir = irs;
            case (ts)
            TLR:  ts = tms ? TLR : RTI;
            RTI:  ts = tms ? SDR : RTI;
            SDR:  ts = tms ? SIR : CDR;
            CDR:  ts = tms ? E1DR : SHDR;
            SHDR: ts = tms ? E1DR : SHDR;
            E1DR: ts = tms ? UDR : PDR;
            PDR:  ts = tms ? E2DR : PDR;
            E2DR: ts = tms ? UDR : SHDR;
            UDR:  ts = tms ? SDR : RTI;
            SIR:  ts = tms ? TLR : CIR;
            CIR:  ts = tms ? E1IR : SHIR;
            SHIR: ts = tms ? E1IR : SHIR;
            E1IR: ts = tms ? UIR : PIR;
            PIR:  ts = tms ? E2IR : PIR;
            E2IR: ts = tms ? UIR : SHIR;
            UIR:  ts = tms ? SDR : RTI;
            endcase
            if (ts == TLR) ir = 5'h01;
        end
    endtask
    // TDO for the current state: low bit of the shift register
    wire tdo_now = (ts == SHDR) ? dr[0] : (ts == SHIR) ? irs[0] : 1'b0;

    generate if (CJTAG == 0) begin : g_4w
        always @(posedge tck_in) begin tms = tms_in; tdi = tdi_in; tap_clock; end
        always @(negedge tck_in) tdo_r <= tdo_now;
        assign #(TCO) tdo_out = tdo_r;
        assign tmsc = 1'bz;
    end else begin : g_2w
        // ------------------------------------------------------------ 1149.7 adapter -----
        // drive TCO after the falling edge, release at the falling edge itself
        reg oe = 1'b0, out = 1'b0;
        assign tmsc = oe ? out : 1'bz;
        pullup (tmsc);
        assign tdo_out = 1'b0;
        integer edges = 0, slot = 0, nb = 0;
        reg online = 1'b0, oac = 1'b0;
        reg [11:0] pkt;
        reg        prev;
        integer n_esc = 0;
        always @(tmsc) if (tck_in === 1'b1 && !oe) edges = edges + 1;
        always @(negedge tck_in) begin
            if (edges == 6 || edges == 7) begin
                oac = 1'b1; online = 1'b0; nb = 0; n_esc = n_esc + 1;
            end else if (edges >= 4 && edges <= 5) begin
                online = 1'b0; oac = 1'b0;    // deselection
            end
            edges = 0;
            // OScan1 TDO slot: drive from this falling edge
            if (online && slot == 2) begin oe <= #(TCO) 1'b1; out <= #(TCO) tdo_now; end
            else oe <= 1'b0;
        end
        always @(posedge tck_in) begin
            if (oac) begin
                pkt[nb] = tmsc;
                nb = nb + 1;
                if (nb == 12) begin
                    oac = 1'b0;
                    online = pkt == 12'b0000_0001_0011;   // CP 0000, EC 1000, OAC 1100
                    slot = 0;
                end
            end else if (online) begin
                case (slot)
                0: begin tdi = ~tmsc; slot = 1; end
                1: begin tms = tmsc; slot = 2; end
                default: begin tap_clock; slot = 0; end
                endcase
            end
        end
    end endgenerate
endmodule
