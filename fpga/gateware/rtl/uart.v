// Target UART bridge, system clock. 8N1, LSB first. Bit period `div` in system
// cycles with 4 fractional bits (>= 4 cycles: 12.5 Mbaud at 50 MHz).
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
    // --- TX ----------------------------------------------------------------------------
    reg        t_busy = 1'b0, t_pend = 1'b0;
    reg [9:0]  t_sh;
    reg [3:0]  t_n;
    reg [19:0] t_acc;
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
            if (t_acc[19:4] <= 16'd1) begin
                // next bit boundary: carry the fraction
                t_acc <= t_acc - 20'h10 + div;
                if (t_n == 4'd9) begin
                    t_busy <= 1'b0;
                    tx     <= 1'b1;
                end else begin
                    t_n <= t_n + 1'b1;
                    tx  <= t_sh[t_n + 1];
                end
            end else
                t_acc <= t_acc - 20'h10;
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
    always @(posedge clk) begin
        r_we <= 1'b0;
        if (!r_busy) begin
            if (!rxs) begin
                // falling edge seen: the middle of the start bit is half a period away
                r_busy <= 1'b1;
                r_n    <= 0;
                r_acc  <= {1'b0, div[19:1]};
            end
        end else if (r_acc[19:4] <= 16'd1) begin
            r_acc <= r_acc - 20'h10 + div;
            r_sh  <= {rxs, r_sh[8:1]};
            r_n   <= r_n + 1'b1;
            if (r_n == 4'd0 && rxs) r_busy <= 1'b0;          // false start
            if (r_n == 4'd9) begin
                r_busy <= 1'b0;
                r_we   <= 1'b1;
                r_wd   <= {6'd0, !rxs && r_sh[8:1] == 0, !rxs, r_sh[8:1]};
            end
        end else
            r_acc <= r_acc - 20'h10;
        if (rst) r_busy <= 1'b0;
    end
endmodule
