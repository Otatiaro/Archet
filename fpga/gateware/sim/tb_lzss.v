// Test bench of the LZSS compressor (rtl/lzss_enc.v) against its reference model: the
// input chunks and the expected heatshrink bytes come from sim/lzss_model.py --vectors
// (run.py writes them before the run, +vec=<dir>): lzss_in.hex and lzss_out.hex, one
// item per line, 1xx a byte, 200 the end of a chunk. The input has random gaps, the
// output random stalls; every byte and every chunk end must match. Throughput is
// measured on a run without gaps or stalls (+fast).
`timescale 1ns/1ps
module tb_lzss;
    integer errors = 0, seed = 11;
    reg clk = 1'b0;
    always #7.27 clk = ~clk;                   // 68.75 MHz
    reg rst = 1'b1;

    reg  [9:0] vin  [0:1999999];
    reg  [9:0] vout [0:1999999];
    integer n_in, n_out, k;
    reg [8*200-1:0] dir;
    initial begin
        for (k = 0; k < 2000000; k = k + 1) begin vin[k] = 10'h3FF; vout[k] = 10'h3FF; end
        if (!$value$plusargs("vec=%s", dir)) dir = "build/vectors";
        $readmemh($sformatf("%0s/lzss_in.hex", dir), vin);
        $readmemh($sformatf("%0s/lzss_out.hex", dir), vout);
        n_in = 0; while (vin[n_in] !== 10'h3FF) n_in = n_in + 1;
        n_out = 0; while (vout[n_out] !== 10'h3FF) n_out = n_out + 1;
    end

    reg         i_valid = 1'b0;
    wire        i_ready;
    reg  [9:0]  cur = 0;
    wire        o_valid, o_last;
    wire [15:0] o_data;
    wire [1:0]  o_nb;
    reg         o_ready = 1'b0;
    lzss_enc dut (.clk(clk), .rst(rst), .i_valid(i_valid), .i_end(cur == 10'h200),
        .i_data(cur[7:0]), .i_ready(i_ready), .o_valid(o_valid), .o_data(o_data), .o_nb(o_nb),
        .o_last(o_last), .o_ready(o_ready));

    // input: next item when taken, random gaps unless +fast
    integer ip = 0, fast = 0;
    always @(posedge clk) begin
        if (!rst) begin
            if (i_valid && i_ready) ip = ip + 1;
            if (ip < n_in && (fast || $urandom(seed) % 4 != 0)) begin
                i_valid <= 1'b1; cur <= vin[ip];
            end else
                i_valid <= 1'b0;
            o_ready <= fast || $urandom(seed) % 5 != 0;
        end
    end

    // output: bytes and chunk ends compared with the model
    integer op = 0, chunks = 0, bytes_out = 0;
    task expect_item(input [9:0] got);
        begin
            if (op >= n_out || vout[op] !== got) begin
                if (errors < 10) $display("%0t: item %0d: got %03x, want %03x", $time, op, got,
                                          op < n_out ? vout[op] : 10'h3FF);
                errors = errors + 1;
            end
            op = op + 1;
        end
    endtask
    always @(posedge clk) if (o_valid && o_ready) begin
        if (o_nb >= 1) begin expect_item({2'b01, o_data[7:0]}); bytes_out = bytes_out + 1; end
        if (o_nb == 2) begin expect_item({2'b01, o_data[15:8]}); bytes_out = bytes_out + 1; end
        if (o_last) begin expect_item(10'h200); chunks = chunks + 1; end
        if (!o_last && o_nb != 2) begin $display("%0t: short word before the end", $time); errors = errors + 1; end
    end

    integer t0, t1, n_bytes;
    initial begin
        fast = $test$plusargs("fast");
        repeat (5) @(posedge clk);
        rst = 1'b0;
        t0 = $time;
        while (op < n_out && $time < 400000000) @(posedge clk);
        t1 = $time;
        repeat (20) @(posedge clk);
        n_bytes = 0;
        for (k = 0; k < n_in; k = k + 1) if (vin[k] != 10'h200) n_bytes = n_bytes + 1;
        if (op != n_out) begin $display("output: %0d items of %0d", op, n_out); errors = errors + 1; end
        $display("tb_lzss%0s: %0d chunks, %0d bytes in, %0d out (ratio %0.2f), %0.3f cycles per input byte",
                 fast ? " +fast" : "", chunks, n_bytes, bytes_out, 1.0 * n_bytes / bytes_out,
                 (t1 - t0) / 14.54 / n_bytes);
        $display("tb_lzss: %0d errors", errors);
        if (errors) $display("FAIL"); else $display("PASS");
        $finish;
    end
endmodule
