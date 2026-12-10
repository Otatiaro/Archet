// Behavioural model of the STM32H723 OCTOSPI2 as the firmware will drive it: quad DTR,
// clock mode 0, opcode and address bytes, DUMMY cycles before read data, one pad byte
// after write data (protocol: docs/protocol.md).
//
// Timing model (one cycle = rising edge at t0, falling edge at t0 + T/2):
//   - the MCU launches each nibble TLAUNCH after the edge it belongs to (DHQC = 0);
//     the testbench delays the clock seen by the FPGA by about 4 ns (fabric routing to
//     the global buffer, nextpnr), so the FPGA samples the nibble of its own edge;
//   - the MCU samples read nibbles TSAMPLE after the edge they belong to (DLYB).
// NCS stays high at least TCSH between transactions (OCTOSPI CSHT).
module octospi_model #(
    parameter real    T       = 20.0,
    parameter real    TLAUNCH = 1.0,
    parameter real    TSAMPLE = 9.0,
    parameter real    TCSH    = 60.0,
    parameter integer DUMMY   = 8
) (
    output reg       clk = 1'b0,
    output reg       ncs = 1'b1,
    inout  wire [3:0] io
);
    reg [3:0] io_o = 4'h0;
    reg       io_oe = 1'b0;
    assign io = io_oe ? io_o : 4'bzzzz;

    // Samples of the bus, TSAMPLE after each edge of a read transaction.
    reg [3:0] s_hi [0:1023];
    reg [3:0] s_lo [0:1023];
    integer ncyc = 0;

    reg [7:0] rbuf [0:1023];   // bytes of the last read
    integer   nread = 0;
    integer   ntrans = 0;

    task automatic cyc_out(input [7:0] b);
        begin
            clk = 1'b1;
            #(TLAUNCH) begin io_o = b[7:4]; io_oe = 1'b1; end
            #(T / 2 - TLAUNCH) clk = 1'b0;
            #(TLAUNCH) io_o = b[3:0];
            #(T / 2 - TLAUNCH);
        end
    endtask

    task automatic cyc_in;
        begin
            clk = 1'b1;
            #(T / 2) clk = 1'b0;
            #(T / 2);
        end
    endtask

    task automatic start(input [7:0] op, input [7:0] addr);
        begin
            ncyc = 0;
            ncs  = 1'b0;
            #(T / 2);
            cyc_out(op);
            cyc_out(addr);
        end
    endtask

    task automatic stop;
        begin
            #(TLAUNCH) io_oe = 1'b0;
            #(T / 2) ncs = 1'b1;
            #(TCSH);
            ntrans = ntrans + 1;
        end
    endtask

    task automatic release_bus;
        #(TLAUNCH) io_oe = 1'b0;
    endtask

    task automatic write_reg(input [7:0] addr, input [31:0] v);
        begin
            start(8'h57, addr);
            cyc_out(v[7:0]); cyc_out(v[15:8]); cyc_out(v[23:16]); cyc_out(v[31:24]);
            cyc_out(8'h00);                 // pad
            stop;
        end
    endtask

    task automatic read(input [7:0] op, input [7:0] addr, input integer n);
        integer k, j;
        begin
            ncs = 1'b0;
            #(T / 2);
            fork
                begin
                    cyc_out(op);
                    cyc_out(addr);
                    io_oe = 1'b0;           // released after the address byte
                    for (k = 0; k < DUMMY + n; k = k + 1) cyc_in;
                end
                begin
                    #(TSAMPLE);
                    for (j = 0; j < 2 + DUMMY + n; j = j + 1) begin
                        s_hi[j] = io;
                        #(T / 2) s_lo[j] = io;
                        #(T / 2);
                    end
                end
            join
            for (k = 0; k < n; k = k + 1)
                rbuf[k] = {s_hi[2 + DUMMY + k], s_lo[2 + DUMMY + k]};
            nread = n;
            stop;
        end
    endtask

    task automatic read_reg(input [7:0] addr, output [31:0] v);
        begin
            read(8'h52, addr, 4);
            v = {rbuf[3], rbuf[2], rbuf[1], rbuf[0]};
        end
    endtask

    task automatic read_block(input integer n);
        read(8'h42, 8'h00, n);
    endtask

    // READ_ID_SDR (0x9F), quad SDR at period ts, no delay block: the MCU changes its
    // nibbles on falling edges and samples read nibbles on rising edges, with the setup
    // and hold of DS13313 table 76 (ts(IN) 3.0 ns, th(IN) 1.5 ns): a nibble that is not
    // stable from 3 ns before to 1.5 ns after its rising edge counts in sdr_err.
    integer sdr_err = 0;
    task automatic read_id_sdr(input real ts, output [31:0] v);
        integer j;
        reg [3:0] a, b;
        reg [31:0] r;
        begin
            ncs = 1'b0; io_o = 4'h9; io_oe = 1'b1;
            #(ts / 2);
            clk = 1'b1; #(ts / 2); clk = 1'b0;            // cycle 0: nibble 9
            #(TLAUNCH) io_o = 4'hF; #(ts / 2 - TLAUNCH);
            clk = 1'b1; #(ts / 2); clk = 1'b0;            // cycle 1: nibble F
            #(TLAUNCH) io_oe = 1'b0; #(ts / 2 - TLAUNCH);
            clk = 1'b1; #(ts / 2); clk = 1'b0; #(ts / 2);  // two dummy cycles
            clk = 1'b1; #(ts / 2); clk = 1'b0; #(ts / 2 - 3.0);
            r = 0;
            for (j = 0; j < 8; j = j + 1) begin
                a = io;                                     // 3 ns before the rising edge
                #3.0 clk = 1'b1;
                #1.5 b = io;                                // 1.5 ns after
                if (a !== b || ^a === 1'bx) sdr_err = sdr_err + 1;
                r = r | ({28'd0, a} << (4 * (j ^ 1)));
                #(ts / 2 - 1.5) clk = 1'b0;
                #(ts / 2 - 3.0);
            end
            v = r;
            #(3.0 + ts / 2) ncs = 1'b1;
            #(TCSH);
            ntrans = ntrans + 1;
        end
    endtask

    // Bytes to send are taken from wbuf[0 .. n-1].
    reg [7:0] wbuf [0:4095];
    task automatic write_stream(input [7:0] id, input integer n);
        integer k;
        begin
            start(8'h53, id);
            for (k = 0; k < n; k = k + 1) cyc_out(wbuf[k]);
            cyc_out(8'h00);                 // pad
            stop;
        end
    endtask
endmodule
