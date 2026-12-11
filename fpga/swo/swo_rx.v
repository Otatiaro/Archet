// SWO NRZ (UART 8N1, LSB first, idle high) receiver working on an oversampled line.
//
// Every clock cycle brings a window of S consecutive samples of the line, smp[0] being
// the oldest. The bit period is any number of samples >= S, in fixed point with FB
// fractional bits (fractional NCO): any baud rate from a fixed sampling clock.
//
// Timing: the start edge is located to the sample (first low sample after a high one,
// the edge being half a sample before it on average). Bit i is sampled at the sample
// nearest to edge + (i + 1.5) * period: the position of the first low sample plus
// 1.5 period, truncated. No stop bit check: the edge search resumes right after the
// sample of bit 7, which leaves the whole stop bit as margin for a fast transmitter.
//
// Built for the iCE40 fabric (about 2.5 ns per LUT level with routing), so the loop that
// runs every cycle is kept short:
//   - the time of the next sample is held as whole windows to wait (cyc, a down
//     counter whose zero and one flags are registered) plus a position inside the
//     window (off). The sum off + period modulo one window is computed one sample
//     ahead (nxt), so a hit only selects registered values;
//   - the falling edges of each window are found one stage ahead, independently of the
//     state, and the start of a frame loads precomputed constants (one table entry per
//     possible edge position, read by the index of the edge) instead of adding.
// The tables come from swo_rx_cfg, in the same clock domain.
module swo_rx #(
    parameter S  = 4,    // samples per clock cycle (power of two, >= 2)
    parameter FB = 6,    // fractional bits of the period
    parameter CB = 7     // bits of the whole-window counter
) (
    input  wire              clk,
    input  wire              rst,
    input  wire [S-1:0]      smp,       // smp[0] oldest
    // Configuration from swo_rx_cfg, static while receiving
    input  wire [FB+$clog2(S)-1:0]                  plo,    // period modulo one window
    input  wire [2*CB+3:0]                          phi,    // {o1, z1, o0, z0, cyc1, cyc0}
    output reg  [$clog2(S):0]                       sidx,   // start table entry to read
    input  wire [2*(FB+$clog2(S))+CB+2:0]           sent,   // {o, z, cyc, nxt, off} of entry sidx
    output reg  [7:0]        data,
    output reg               valid
);
    localparam SB = $clog2(S);
    localparam OB = FB + SB;            // width of off
    localparam TB = 2 * OB + CB + 3;    // width of a start table entry

    // --- Samples and falling edges: window a, then window b one cycle later --------------
    reg [S-1:0] a, b;
    reg [S-1:0] fall_a, fall_b;         // falling edges (low sample after a high one)
    reg [S-1:0] first_a;                // first falling edge of window a, one-hot
    wire [S:0]  line_s = {smp, a[S-1]};
    reg  [S-1:0] fall_s, first_s;
    integer k;
    always @* begin
        for (k = 0; k < S; k = k + 1) fall_s[k] = line_s[k] & ~line_s[k + 1];
        for (k = 0; k < S; k = k + 1) first_s[k] = fall_s[k] && !(fall_s & ((1 << k) - 1));
    end
    always @(posedge clk) begin
        a       <= smp;
        b       <= a;
        fall_a  <= fall_s;
        fall_b  <= fall_a;
        first_a <= first_s;
    end

    // --- State (relative to window b) ------------------------------------------------------
    reg          busy;
    reg [OB-1:0] off;                   // sampling point inside the window, when cyc = 0
    reg [OB:0]   nxt;                   // off + plo, carry included
    reg [CB-1:0] cyc;                   // whole windows to wait
    reg          z, o;                  // cyc == 0, cyc == 1
    reg [2:0]    bitn;
    reg          l7;                    // bitn == 7
    reg [2*S-1:0] cand;                 // one-hot start edge, for an idle cycle

    wire [CB-1:0] cyc0 = phi[CB-1:0];
    wire [CB-1:0] cyc1 = phi[2*CB-1:CB];
    wire z0 = phi[2*CB], o0 = phi[2*CB+1], z1 = phi[2*CB+2], o1 = phi[2*CB+3];
    wire [SB-1:0] idx = off[OB-1:FB];

    // Edges of window b after the sample of bit 7, one-hot, first only.
    reg [S-1:0] after, first_after;
    always @* begin
        for (k = 0; k < S; k = k + 1) after[k] = fall_b[k] && (k > idx);
        for (k = 0; k < S; k = k + 1) first_after[k] = after[k] && !(after & ((1 << k) - 1));
    end

    // Start table entry selected by the one-hot candidate: its index (OR of the candidate
    // bits whose index has that bit set) reads the table.
    wire [TB-1:0] tsel = sent;
    integer j;
    always @* begin
        sidx = 0;
        for (j = 0; j < 2 * S; j = j + 1)
            if (cand[j]) sidx = sidx | j;
    end

    // Control: the only registers reset. The datapath below follows it without reset.
    reg cand_any;                       // |cand
    wire load = !busy && cand_any;
    always @(posedge clk) begin
        valid <= busy && z && l7;
        if (rst) begin
            busy     <= 1'b0;
            cand     <= 0;
            cand_any <= 1'b0;
        end else if (!busy) begin
            // Idle. Candidates: bits S..2S-1 the first edge of window b, bits 0..S-1 an
            // edge of the window before it, after the last sample of a frame.
            cand     <= {first_a, {S{1'b0}}};
            cand_any <= |first_a;
            busy     <= cand_any;
        end else if (z && l7) begin
            busy     <= 1'b0;
            cand     <= |after ? {{S{1'b0}}, first_after} : {first_a, {S{1'b0}}};
            cand_any <= |after || |first_a;
        end
    end

    always @(posedge clk) begin
        if (load) begin
            bitn <= 3'd0;
            l7   <= 1'b0;
            {o, z, cyc, nxt, off} <= tsel;
        end else if (z) begin
            // Sampling point in this window (when busy; harmless when idle).
            data <= {b[idx], data[7:1]};
            bitn <= bitn + 3'd1;
            l7   <= (bitn == 3'd6);
            off  <= nxt[OB-1:0];
            nxt  <= {1'b0, nxt[OB-1:0]} + {1'b0, plo};
            cyc  <= nxt[OB] ? cyc1 : cyc0;
            z    <= nxt[OB] ? z1 : z0;
            o    <= nxt[OB] ? o1 : o0;
        end else begin
            cyc <= cyc - 1'b1;
            z   <= o;
            o   <= (cyc == 2);
        end
    end
endmodule

// Configuration tables of swo_rx, computed from the bit period (samples, FB fractional
// bits), in the receiver clock domain. The period may come from another clock domain: it
// is static while receiving.
//
// Start table, entry j (one-hot candidate bit j): the candidate edge is at position
// j - S of the window seen by the idle cycle (j < S: the window before, the frame's last
// one). The entry gives the first sampling point relative to the next window:
// j - 2S + 1.5 period, as {cyc == 1, cyc == 0, cyc, off + plo, off}.
//
// One adder pair fills the 2S entries in turn, without end (entry j every 2S cycles), into
// a small RAM read by the receiver (LUT RAM on the Spartan-6). `ready` falls for as long
// as the period changes and rises once every entry has been rewritten from the new one:
// the receiver is held in reset meanwhile.
module swo_rx_cfg #(
    parameter S  = 4,
    parameter FB = 6,
    parameter CB = 7
) (
    input  wire                                     clk,
    input  wire [CB+FB+$clog2(S)-1:0]               period,
    output reg  [FB+$clog2(S)-1:0]                  plo,
    output reg  [2*CB+3:0]                          phi,
    input  wire [$clog2(S):0]                       sidx,
    output wire [2*(FB+$clog2(S))+CB+2:0]           sent,
    output wire                                     ready
);
    localparam SB = $clog2(S);
    localparam OB = FB + SB;
    localparam PW = CB + OB;
    localparam TB = 2 * OB + CB + 3;
    localparam JB = SB + 1;                      // entry index bits (2S entries)
    localparam HW = PW + 2 - FB;                 // width of t above the fraction

    // Period, then the values that do not depend on the entry
    reg [PW-1:0] pq;
    reg [PW+1:0] p15;
    reg [CB-1:0] ph, ph0;
    always @(posedge clk) begin
        pq  <= period;
        p15 <= pq + (pq >> 1);
        ph  <= pq[PW-1:OB];                      // whole windows in a period, >= 1
        ph0 <= pq[PW-1:OB] - 1'b1;               // after a hit without carry
        plo <= pq[OB-1:0];
        phi <= {ph == 1, ph == 0, ph0 == 1, ph0 == 0, ph, ph0};
    end

    // Settling: every entry is rewritten from a stable period within 2S + 3 cycles of
    // pq settling (p15, t, then the write)
    reg [3:0] settle = 4'd0;
    assign ready = settle == 4'd15;
    always @(posedge clk)
        if (pq != period) settle <= 4'd0;
        else if (!ready) settle <= settle + 1'b1;

    // Entry j: t = p15 + (j - 2S) << FB, the fraction is that of p15 (j - 2S is {1..1, j}
    // in two's complement, S being a power of two)
    reg  [JB-1:0] j = 0, jw = 0;
    reg  [PW+1:0] t;
    always @(posedge clk) begin
        j  <= j + 1'b1;
        jw <= j;
        t  <= {p15[PW+1:FB] + {{(HW-JB){1'b1}}, j}, p15[FB-1:0]};   // >= 0 when period >= S
    end
    wire [CB-1:0] c = t[PW-1:OB];
    wire [OB:0]   n = {1'b0, t[OB-1:0]} + {1'b0, plo};
    reg  [TB-1:0] tab [0:2*S-1];
    always @(posedge clk) tab[jw] <= {c == 1, c == 0, c, n, t[OB-1:0]};
    assign sent = tab[sidx];
endmodule
