// Test bench of the logic analyser (la_cap.v): 16 channels at 137.5 MS/s (fast periodic
// channels, slow random ones, quiet spells longer than the timer), a capture with
// pre-trigger on an edge of channel 5, read out through the uplink stream interface; the
// levels rebuilt from the records (times summed) must equal the samples generated.
`timescale 1ns/1ps
module tb_la;
    integer errors = 0, seed = 9, i, j, n, t, k;
    reg sclk = 1'b0, clk = 1'b0;
    always #3.6364 sclk = ~sclk;               // 137.5 MHz
    always #20 clk = ~clk;
    reg rst = 1'b1;
    // generated samples, logged by sample index
    reg  [15:0] smp = 0;
    reg  [15:0] hist [0:2000000];
    integer ns = 0, quiet = 0;
    always @(posedge sclk) begin
        hist[ns] = smp; ns = ns + 1;
        if (quiet) quiet = quiet - 1;
        else begin
            smp[0] <= ns % 7 == 0 ? ~smp[0] : smp[0];
            smp[1] <= ns % 13 == 0 ? ~smp[1] : smp[1];
            if ($urandom(seed) % 50 == 0) smp[15:2] <= smp[15:2] ^ (14'h1 << ($urandom(seed) % 14));
            if ($urandom(seed) % 3000 == 0) quiet = 20000;      // beyond the 2^14 timer
        end
    end
    reg         wr_stb = 1'b0;
    reg  [7:0]  wr_addr = 0, rd_addr = 0;
    reg  [31:0] wr_data = 0;
    wire [31:0] rd_data;
    wire [15:0] level, rdata;
    reg         pop = 1'b0;
    wire        rvalid;
    la_cap #(.NCH(16), .DA(11)) dut (.sclk(sclk), .smp(smp), .clk(clk), .rst(rst), .wr_stb(wr_stb),
        .wr_addr(wr_addr), .wr_data(wr_data), .rd_addr(rd_addr), .rd_data(rd_data), .level(level),
        .pop(pop), .rvalid(rvalid), .rdata(rdata));
    task wreg(input [7:0] r, input [31:0] v);
        begin @(posedge clk); wr_stb <= 1'b1; wr_addr <= r; wr_data <= v; @(posedge clk); wr_stb <= 1'b0; end
    endtask
    reg [15:0] got [0:8191];
    integer ng;
    // which sample does the dut see at its record: the levels in a record are those of
    // `cur`, two sclk edges after the sample was generated
    reg [31:0] r;
    integer t_first, ntrig, ntimer;
    reg [15:0] lv;
    initial begin
        repeat (4) @(posedge clk);
        rst = 1'b0;
        #20000;
        wreg(8'h3B, 16'h0020);                 // any edge of channel 5
        wreg(8'h3C, 200);
        wreg(8'h38, 1);                        // arm
        ng = 0;
        while (ng < 4096 && $time < 60000000) begin
            @(posedge clk);
            pop <= level != 0 && !pop;
            if (rvalid) begin got[ng] = rdata; ng = ng + 1; end
        end
        pop <= 0;
        if (ng != 4096) begin $display("read out %0d words of 4096", ng); errors = errors + 1; end
        // rebuild: find the first record in the history (its levels and the sample count
        // to the next), then walk the records
        ntrig = 0; ntimer = 0;
        r = {got[1], got[0]};
        t_first = -1;
        for (t = 0; t < ns && t_first < 0; t = t + 1)
            if (hist[t] == r[15:0] && (t == 0 || hist[t - 1] != r[15:0])) begin
                // check the next 8 records from here
                k = t; n = 1;
                for (j = 1; j < 9 && n; j = j + 1) begin
                    r = {got[2 * j + 1], got[2 * j]};
                    k = k + r[29:16] + 1;
                    if (hist[k] !== r[15:0]) n = 0;
                end
                if (n) t_first = t;
                r = {got[1], got[0]};
            end
        if (t_first < 0) begin $display("first record not found in the history"); errors = errors + 1; end
        else begin
            k = t_first;
            for (j = 1; j < 2048; j = j + 1) begin
                r = {got[2 * j + 1], got[2 * j]};
                k = k + r[29:16] + 1;
                if (r[31:30] == 2'd2) begin
                    ntrig = ntrig + 1;
                    // after the 200 pre-trigger records, on an edge of channel 5
                    if (j != 200 || hist[k][5] == hist[k - 1][5]) begin
                        $display("trigger record %0d at sample %0d (want record 200, on an edge of channel 5)", j, k);
                        errors = errors + 1;
                    end
                end
                if (r[31:30] == 2'd1) ntimer = ntimer + 1;
                if (hist[k] !== r[15:0]) begin
                    if (errors < 10) $display("record %0d (type %0d): levels %04x at sample %0d, want %04x",
                                              j, r[31:30], r[15:0], k, hist[k]);
                    errors = errors + 1;
                end
                // between records the levels do not change
                for (i = k - r[29:16]; i < k; i = i + 1)
                    if (hist[i] !== hist[k - r[29:16] - 1] && r[31:30] != 2'd2) begin
                        if (errors < 10) $display("record %0d: a change inside %0d samples", j, r[29:16]);
                        errors = errors + 1; i = k;
                    end
            end
        end
        if (ntrig != 1) begin $display("%0d trigger records", ntrig); errors = errors + 1; end
        $display("tb_la: 2048 records over %0d samples, %0d timer records, trigger record %0d", k - t_first, ntimer, ntrig);
        $display("tb_la: %0d errors", errors);
        if (errors) $display("FAIL"); else $display("PASS");
        $finish;
    end
endmodule
