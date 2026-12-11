// Test bench of the oscilloscope capture (scope_cap.v): an ADC model at 100 MS/s (channel A
// a sawtooth, B a slower triangle), a single capture with pre-trigger on the rising edge
// of A through a level, read out through the uplink stream interface (every sample
// checked, the trigger at its place), then the decimated stream (min/max per window).
`timescale 1ns/1ps
module tb_scope;
    integer errors = 0, i, k, w;
    reg aclk = 1'b0, clk = 1'b0;
    always #5 aclk = ~aclk;                    // 100 MHz
    always #20 clk = ~clk;                     // 25 MHz
    reg rst = 1'b1;
    reg  [7:0] a = 0, b = 0;
    reg        bdir = 1'b0;
    always @(posedge aclk) begin
        a <= a + 8'd1;
        if (bdir) begin b <= b - 8'd2; if (b == 8'd2) bdir <= 1'b0; end
        else begin b <= b + 8'd2; if (b == 8'd252) bdir <= 1'b1; end
    end
    reg         wr_stb = 1'b0;
    reg  [7:0]  wr_addr = 0, rd_addr = 0;
    reg  [31:0] wr_data = 0;
    wire [31:0] rd_data;
    wire [15:0] level, rdata;
    reg         pop = 1'b0;
    wire        rvalid, lost;
    scope_cap #(.DA(12)) dut (.aclk(aclk), .adc_a(a), .adc_b(b), .clk(clk), .rst(rst),
        .wr_stb(wr_stb), .wr_addr(wr_addr), .wr_data(wr_data), .rd_addr(rd_addr), .rd_data(rd_data),
        .level(level), .pop(pop), .rvalid(rvalid), .rdata(rdata), .lost(lost));
    task wreg(input [7:0] r, input [31:0] v);
        begin @(posedge clk); wr_stb <= 1'b1; wr_addr <= r; wr_data <= v; @(posedge clk); wr_stb <= 1'b0; end
    endtask
    // read n words as the block former does: pop while the level shows them
    reg [15:0] got [0:8191];
    integer ng;
    task drain(input integer n);
        integer t0;
        begin
            ng = 0; t0 = 0;
            while (ng < n && t0 < 200000) begin
                @(posedge clk);
                pop <= level != 0 && !pop;
                if (rvalid) begin got[ng] = rdata; ng = ng + 1; end
                t0 = t0 + 1;
            end
            pop <= 1'b0;
            @(posedge clk); if (rvalid) begin got[ng] = rdata; ng = ng + 1; end
        end
    endtask
    initial begin
        repeat (4) @(posedge clk);
        rst = 1'b0;
        // single capture: 1000 samples before the trigger, A rising through 0x80
        wreg(8'h31, 8'h80);
        wreg(8'h32, 1000);
        wreg(8'h30, 32'b00001);                // arm, channel A, rising
        drain(4096);
        if (ng != 4096) begin $display("capture: %0d samples of 4096", ng); errors = errors + 1; end
        $display("first samples %04x %04x %04x %04x, last %04x %04x", got[0], got[1], got[2], got[3], got[4094], got[4095]);
        for (i = 1; i < ng; i = i + 1)
            if (got[i][7:0] !== got[i - 1][7:0] + 8'd1) begin
                if (errors < 10) $display("sample %0d: A %02x after %02x", i, got[i][7:0], got[i - 1][7:0]);
                errors = errors + 1;
            end
        // the trigger: A crosses 0x80 near sample 1000
        k = -1;
        for (i = 990; i < 1010; i = i + 1) if (got[i][7:0] == 8'h80) k = i;
        if (k < 998 || k > 1003) begin $display("trigger at sample %0d, want ~1000", k); errors = errors + 1; end
        // B: the triangle, steps of 2
        for (i = 1; i < ng; i = i + 1)
            if (got[i][15:8] - got[i - 1][15:8] != 8'd2 && got[i - 1][15:8] - got[i][15:8] != 8'd2 &&
                got[i][15:8] != got[i - 1][15:8]) begin
                if (errors < 10) $display("sample %0d: B %02x after %02x", i, got[i][15:8], got[i - 1][15:8]);
                errors = errors + 1;
            end
        // decimated stream: windows of 16 samples, min and max of each channel
        wreg(8'h33, 16);
        wreg(8'h30, 32'b00100);
        drain(400);
        wreg(8'h30, 32'b00000);
        w = 0;
        for (i = 0; i + 1 < ng; i = i + 2) begin
            // A: 16 consecutive values, max - min = 15 unless the window wraps
            if (got[i][15:8] - got[i][7:0] != 8'd15 && got[i][15:8] != 8'hFF) w = w + 1;
            if (got[i + 1][15:8] < got[i + 1][7:0]) w = w + 1;
        end
        if (ng < 400 || w > ng / 32) begin
            $display("stream: %0d words, %0d bad windows", ng, w); errors = errors + 1;
        end
        $display("tb_scope: capture of %0d samples, trigger at %0d; stream %0d words, %0d lost", 4096, k, ng, lost);
        $display("tb_scope: %0d errors", errors);
        if (errors) $display("FAIL"); else $display("PASS");
        $finish;
    end
    initial begin #5000000; $display("timeout"); $display("FAIL"); $finish; end
endmodule
