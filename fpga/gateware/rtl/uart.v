// Target UART bridge, system clock. 8N1, LSB first. Bit period `div` in system
// cycles with 4 fractional bits (>= 4 cycles: 6.25 Mbaud at 25 MHz).
// RX words for the uplink stream: {flags[7:0], data[7:0]}, flags[0] = framing
// error (stop bit low), flags[1] = break (data 0 and stop low).
module uart (
    input  wire        clk,
    input  wire        rst,
    input  wire [19:0] div,      // 16.4 fixed point
    // TX: bytes from the downlink FIFO
    input  wire        t_empty,
    output wire        t_re,
    input  wire [7:0]  t_rd,
    output reg         tx = 1'b1,
    // RX
    input  wire        rx_pin,
    output reg         r_we = 1'b0,
    output reg  [15:0] r_wd
);
    // Each cycle the accumulators lose one whole cycle (16); at a bit boundary they gain
    // the period too: one adder of -16 or div - 16 (precomputed, shared by TX and RX).
    // Boundary when acc[19:4] <= 1, that is acc[19:5] == 0.
    reg [19:0] div_m16 = 0;
    always @(posedge clk) div_m16 <= div - 20'h10;

    // --- TX ----------------------------------------------------------------------------
    reg        t_busy = 1'b0, t_pend = 1'b0;
    reg [9:0]  t_sh;
    reg [3:0]  t_n;
    reg [19:0] t_acc;
    wire       t_hit = t_acc[19:5] == 0;
    assign t_re = !t_busy && !t_pend && !t_empty;
    always @(posedge clk) begin
        t_pend <= t_re;
        if (t_pend) begin
            t_sh   <= {1'b1, t_rd, 1'b0};
            t_n    <= 0;
            t_acc  <= div;
            t_busy <= 1'b1;
            tx     <= 1'b0;
        end else if (t_busy) begin
            t_acc <= t_acc + (t_hit ? div_m16 : 20'hFFFF0);
            if (t_hit) begin
                // next bit boundary: carry the fraction
                if (t_n == 4'd9) begin
                    t_busy <= 1'b0;
                    tx     <= 1'b1;
                end else begin
                    t_n <= t_n + 1'b1;
                    tx  <= t_sh[t_n + 1];
                end
            end
        end
        if (rst) begin t_busy <= 1'b0; tx <= 1'b1; end
    end

    // --- RX ----------------------------------------------------------------------------
    reg [2:0]  rs = 3'b111;               // synchroniser
    always @(posedge clk) rs <= {rs[1:0], rx_pin};
    wire       rxs = rs[2];
    reg        r_busy = 1'b0;
    reg [3:0]  r_n;
    reg [19:0] r_acc;
    reg [8:0]  r_sh;
    wire       r_hit = r_acc[19:5] == 0;
    always @(posedge clk) begin
        r_we <= 1'b0;
        if (!r_busy) begin
            if (!rxs) begin
                // falling edge seen: the middle of the start bit is half a period away
                r_busy <= 1'b1;
                r_n    <= 0;
                r_acc  <= {1'b0, div[19:1]};
            end
        end else begin
            r_acc <= r_acc + (r_hit ? div_m16 : 20'hFFFF0);
        end
        if (r_busy && r_hit) begin
            r_sh  <= {rxs, r_sh[8:1]};
            r_n   <= r_n + 1'b1;
            if (r_n == 4'd0 && rxs) r_busy <= 1'b0;          // false start
            if (r_n == 4'd9) begin
                r_busy <= 1'b0;
                r_we   <= 1'b1;
                r_wd   <= {6'd0, !rxs && r_sh[8:1] == 0, !rxs, r_sh[8:1]};
            end
        end
        if (rst) r_busy <= 1'b0;
    end
endmodule
