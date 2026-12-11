// FMC slave, for the FMC of the STM32H723 in synchronous multiplexed PSRAM mode, 16 bits
// (MTYP PSRAM, MUXEN, MWID 16, BURSTEN and CBURSTRW, WAITEN with WAITCFG = 0, CCLKEN:
// FMC_CLK runs continuously). Protocol: docs/protocol.md, "FMC link".
//
// Bus (RM0468 24.7.5, figures "Synchronous multiplexed read/write mode"): the MCU puts
// the half-word address on AD[15:0] while NL (NADV) is low with NE low, a rising edge in
// the middle of that pulse; NWE is low from the address phase on for a write. The first
// data beat is L = DATLAT + 2 rising edges after the address edge (the FMC does not
// count the NADV cycle), then one beat per edge, the address incrementing, until NE
// rises. NWAIT, active low, is sampled on the rising edges: with WAITCFG = 0 a low level
// means that the next beat is a wait state, the MCU keeps (write) or does not take
// (read) that beat and tries it again on the following edge.
//
// Address map (half-word address A, MCU byte address 2 x A from the bank base):
//   A[15:14] 00  uplink ring, read only: word (A + beat) mod ring size, fixed latency
//            01  downlink streams, write only: A[12:11] stream, A[10] = 1 for a single
//                byte (low byte of the beat), otherwise two bytes, low byte first;
//                NWAIT holds a beat while the stream FIFO is nearly full
//            10  system registers (regs.v, system clock): register A[8:1], A[0] = 0
//                low half, 1 high half. A read fetches the 32-bit register across the
//                clock domains as soon as the address is seen, NWAIT holds the first
//                beat until it is back; the next beat returns the high half, the
//                following ones 0 (the ES0491 2.7.1 erratum adds two reads at the end of
//                each burst: they have no effect). A write of the high half commits the
//                register (the low half is held); NWAIT holds it while the previous
//                commit is in flight.
//            11  link registers (FMC clock, fixed latency): A[2:0] 0-1 LINK_ID, 2-3
//                WR_PTR (ring byte pointer, read), 4-5 RD_PTR (ring byte pointer: a
//                write of the low half releases the ring up to it)
//
// Timing in the fabric (FMC clock): the pins are sampled by the input registers of the
// IO cells, seen by the fabric IL edges after the edge that sampled them. Every output
// leaves an output register of its pin on a rising edge. For a beat on edge r:
//   - NWAIT, sampled by the MCU on edge r - 1, leaves on edge r - 2: `nwait` is decided
//     on edge r - 3 (stage W);
//   - the data leaves on edge r - 1: `ad_out` is set on edge r - 2 (stage D), from the
//     decision of stage W;
//   - a ring word is read from block RAM on edge r - 3 (address set on edge r - 4).
// So L >= IL + 4 (L = 6, DATLAT = 4, with the ECP5 input cells, IL = 2). On the rising
// edge, NWAIT has T - (tCO + board) for the setup of the MCU (3 ns) and relies on the
// minimum clock-to-out of the FPGA for its hold (2.5 ns).
module fmc_slave #(
    parameter L = 6,
    parameter IL = 2,
    parameter RAW = 13,                     // ring: 2^RAW half-words
    parameter [31:0] ID = 32'h4843_5241     // "ARCH"
) (
    input  wire         fclk,
    // pins, as seen by the fabric
    input  wire         ne,
    input  wire         nl,
    input  wire         nwe,
    input  wire [15:0]  ad_in,
    output reg  [15:0]  ad_out = 0,
    output reg          ad_oe = 1'b0,
    output reg          nwait = 1'b1,       // 1: beat valid
    // ring read port (block RAM, registered read)
    output reg  [RAW-1:0] ring_ra = 0,
    input  wire [15:0]  ring_rd,
    input  wire [RAW:0] wr_ptr,             // ring write pointer, half-words, FMC clock
    output reg  [RAW:0] rd_ptr = 0,         // ring read pointer, half-words
    // downlink streams: {single byte, data}
    output reg          ds_we = 1'b0,
    output reg  [1:0]   ds_id = 0,
    output reg  [16:0]  ds_wd = 0,
    input  wire [3:0]   ds_full,            // per stream: no room for a few more words
    // system registers, system clock
    input  wire         sclk,
    output reg          rw_stb = 1'b0,
    output wire [7:0]   rw_addr,
    output wire [31:0]  rw_data,
    output reg          rr_stb = 1'b0,
    output wire [7:0]   rr_addr,
    input  wire         rr_valid,
    input  wire [31:0]  rr_data
);
    localparam [1:0] R_RING = 2'b00, R_DOWN = 2'b01, R_REG = 2'b10, R_LINK = 2'b11;

    // --- Transaction ---------------------------------------------------------------------
    // t counts the edges since the address edge (saturating): the address edge is seen at
    // t = IL. Stage W works for the beat 3 edges later, from t = L - 3.
    reg  [4:0]  t = 0;
    reg         act = 1'b0, wr = 1'b0;
    reg  [15:0] a = 0;
    reg  [1:0]  rg = 0;
    wire        start = !ne && !nl;
    always @(posedge fclk) begin
        if (ne) begin
            act <= 1'b0;
            t   <= 0;
        end else if (start) begin
            act <= 1'b1;
            t   <= IL + 1;
            a   <= ad_in;
            rg  <= ad_in[15:14];
            wr  <= !nwe;
        end else if (act && t != 5'd31)
            t <= t + 1'b1;
    end

    // --- Clock-domain crossings with the system registers ------------------------------
    reg        rtog = 1'b0, wtog = 1'b0;
    reg  [7:0] raddr_h = 0, waddr_h = 0;
    reg [31:0] whold = 0;
    reg [15:0] wlo = 0;
    wire       rback_f, wack_f;
    reg [31:0] rhold = 0;                   // system clock, stable when the toggle is back
    reg        rback = 1'b0, wack = 1'b0;   // system clock
    sync2 #(1) s_rb (.clk(fclk), .d(rback), .q(rback_f));
    sync2 #(1) s_wa (.clk(fclk), .d(wack), .q(wack_f));
    wire       rdy  = rback_f == rtog;      // last read is back
    wire       wbusy = wack_f != wtog;      // last write not taken yet
    assign rr_addr = raddr_h;
    assign rw_addr = waddr_h;
    assign rw_data = whold;
    wire rtog_s, wtog_s;
    sync2 #(1) s_rt (.clk(sclk), .d(rtog), .q(rtog_s));
    sync2 #(1) s_wt (.clk(sclk), .d(wtog), .q(wtog_s));
    reg rtog_q = 1'b0, wtog_q = 1'b0, rpend = 1'b0;
    always @(posedge sclk) begin
        rtog_q <= rtog_s;
        wtog_q <= wtog_s;
        rr_stb <= rtog_s ^ rtog_q;
        rw_stb <= wtog_s ^ wtog_q;
        if (rw_stb) wack <= ~wack;          // whold was stable for two cycles
        if (rr_stb) rpend <= 1'b1;
        if (rr_valid && rpend) begin rhold <= rr_data; rback <= ~rback; rpend <= 1'b0; end
    end

    // --- Beats ---------------------------------------------------------------------------
    // Reads: stage W counts the beats it lets through (kw), stage D the beats it puts on
    // the bus (k); the ring runs one edge ahead of D, never waits.
    reg  [15:0] kw = 0, k = 0;
    reg         dv = 1'b0;                  // stage D: the beat decided by W is valid
    wire        w_rd = act && !wr && t >= L - 3;
    wire        w_go = w_rd && !(rg == R_REG && kw == 0 && !rdy);   // W lets a read beat through
    wire [15:0] da = a + k;                 // address of the beat D puts out
    wire [15:0] wr_b = {wr_ptr, 1'b0}, rd_b = {rd_ptr, 1'b0};      // byte pointers
    reg  [15:0] link_q;
    always @* case (da[2:0])
        3'd0: link_q = ID[15:0];
        3'd1: link_q = ID[31:16];
        3'd2: link_q = wr_b[15:0];
        3'd4: link_q = rd_b[15:0];
        default: link_q = 16'd0;
    endcase
    // Writes: the beat of edge r arrives on edge r + IL, it counts if W let it through
    // on edge r - 3: the decisions are delayed by IL + 3.
    localparam DW = IL + 3;
    reg  [DW-1:0] go = 0;
    reg  [15:0]   kin = 0;                  // write beats taken
    wire          wbeat = act && wr && go[DW-1] && !ne;
    wire [15:0]   ww = a + kin;
    wire [15:0]   wwd = a + kw;             // address of the write beat W decides

    always @(posedge fclk) begin
        ds_we <= 1'b0;
        nwait <= 1'b1;
        dv    <= 1'b0;
        go    <= {go[DW-2:0], 1'b0};
        // ring address: read on each edge, its word is there for D one edge later; it
        // moves with the beats W lets through
        if (start) ring_ra <= ad_in[RAW-1:0];
        else if (w_go) ring_ra <= ring_ra + 1'b1;
        // end of a transaction: the decisions still in flight belong to beats the MCU
        // did not make
        if (!act || ne) begin
            kw <= 0; k <= 0; kin <= 0; ad_oe <= 1'b0; go <= 0;
        end
        // register read: fetched as soon as the address is seen
        if (start && nwe && ad_in[15:14] == R_REG) begin
            raddr_h <= ad_in[8:1];
            rtog    <= ~rtog;
        end
        // stage W, read: only the first beat of a register read waits
        if (w_rd) begin
            if (!w_go) nwait <= 1'b0;
            else begin dv <= 1'b1; kw <= kw + 1'b1; end
        end
        // stage D, read
        if (act && !wr && t >= L - 2) begin
            ad_oe <= 1'b1;
            if (dv) begin
                k <= k + 1'b1;
                case (rg)
                R_RING: ad_out <= ring_rd;
                R_LINK: ad_out <= link_q;
                R_REG:  ad_out <= k == 0 ? (da[0] ? rhold[31:16] : rhold[15:0])
                                : k == 1 && !a[0] ? rhold[31:16] : 16'd0;
                default: ad_out <= 16'd0;
                endcase
            end
        end
        // stage W, write
        if (act && wr && t >= L - 3) begin
            if ((rg == R_REG && wbusy) || (rg == R_DOWN && ds_full[wwd[12:11]]))
                nwait <= 1'b0;
            else begin go[0] <= 1'b1; kw <= kw + 1'b1; end
        end
        // write beats in
        if (wbeat) begin
            kin <= kin + 1'b1;
            case (rg)
            R_DOWN: begin ds_we <= 1'b1; ds_id <= ww[12:11]; ds_wd <= {ww[10], ad_in}; end
            R_REG:  if (!ww[0]) wlo <= ad_in;
                    else begin whold <= {ad_in, wlo}; waddr_h <= ww[8:1]; wtog <= ~wtog; end
            R_LINK: if (ww[2:0] == 3'd4) rd_ptr <= ad_in[RAW+1:1];
            default: ;
            endcase
        end
    end
endmodule
