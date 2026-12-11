// FIFO of 16-bit words in NB (1 or 2) single-port SPRAM blocks, system clock. A block
// holds 2^SPRAM_AW words: 16 k on the iCE40 (default), 4 k on the Spartan-6, where the
// SPRAM is made of block RAM (port/xc6s).
//
// No write is refused: the writer checks `wfree` (registered, counts uncommitted words
// too) before it writes, or data not read yet is overwritten.
//
// One access per cycle: a pop has priority, a write waits (`wready` low). The block
// former pops at most once per cycle and only what `level` shows, so writers see at
// worst one block (264 words) of back-pressure and must buffer it.
//
// Reserved writes: a writer can reserve 2 words (header slots) at the current write
// position, write data after them, then fill the reserved slots (`wslot_we`, slot
// index `wslot`) and commit. Only committed words are visible in `level`. Writers
// that never reserve commit each word (`wcommit` with `we`).
`ifndef SPRAM_AW
`define SPRAM_AW 14
`endif
// The Spartan-6 stand-in of the SPRAM (port/xc6s/cells.v) takes its depth as a parameter.
`ifdef XC6S
`define SPRAM_CELL SB_SPRAM256KA #(.AW(BW))
`else
`define SPRAM_CELL SB_SPRAM256KA
`endif
module spram_fifo #(
    parameter NB = 1,
    parameter RES = 0,          // reserved writes (SWO packer)
    parameter BW = `SPRAM_AW    // address bits of one block
) (
    input  wire        clk,
    input  wire        rst,
    // write side
    input  wire        we,         // write wd at the write pointer (advances it)
    input  wire        wslot_we,   // write wd at the reservation + wslot (no advance)
    input  wire [1:0]  wslot,
    input  wire [15:0] wd,
    output wire        wready,     // a write requested this cycle happens
    input  wire        wreserve,   // reserve 2 slots at the write pointer (no write)
    input  wire        wcommit,    // make everything written so far visible
    output reg  [15:0] wfree = 0,  // free words
    // read side
    input  wire        pop,
    output reg         rvalid = 1'b0,
    output wire [15:0] rd,
    output reg  [15:0] level = 0
);
    localparam AW = (NB == 1) ? BW : BW + 1;
    localparam [AW:0] SZ = NB << BW;

    reg [AW:0] wp = 0, cp = 0, rp = 0, resv = 0;
    wire do_w = (we || wslot_we) && !pop;
    assign wready = !pop;
    wire [AW:0]   waddr = (RES && wslot_we) ? resv + wslot : wp;
    wire [AW-1:0] addr  = pop ? rp[AW-1:0] : waddr[AW-1:0];

    // A commit issued with a write only counts when the write happens.
    wire [AW:0] wp_n = (RES && wreserve) ? wp + 2'd2 : (we && !pop) ? wp + 1'b1 : wp;
    wire        commit = wcommit && (!(we || wslot_we) || !pop);
    wire [AW:0] cp_n = commit ? wp_n : cp;
    wire [AW:0] rp_n = rp + pop;
    // Differences on AW + 1 bits (modulo twice the size), then widened: computed
    // straight into 16 bits they go wrong once the pointers have wrapped. Free words:
    // SZ - (wp - rp) = (rp + SZ) - wp, SZ being 2^AW: one subtraction.
    wire [AW:0] level_n = cp_n - rp_n;
    wire [AW:0] free_n  = {~rp_n[AW], rp_n[AW-1:0]} - wp_n;
    always @(posedge clk) begin
        rvalid <= pop;
        if (rst) begin
            wp <= 0; cp <= 0; rp <= 0; resv <= 0; level <= 0; wfree <= SZ;
        end else begin
            rp <= rp_n;
            wp <= wp_n;
            cp <= cp_n;
            if (RES && wreserve) resv <= wp;
            level <= level_n;
            wfree <= free_n;
        end
    end
    wire [13:0] a14 = addr[BW-1:0];

    // SPRAM blocks, selected by the top address bit; read data muxed by the
    // registered selection.
    generate if (NB == 1) begin : g_one
        `SPRAM_CELL ram (
            .ADDRESS(a14), .DATAIN(wd), .MASKWREN(4'b1111),
            .WREN(do_w), .CHIPSELECT(do_w || pop), .CLOCK(clk),
            .STANDBY(1'b0), .SLEEP(1'b0), .POWEROFF(1'b1), .DATAOUT(rd));
    end else begin : g_two
        wire [15:0] d0, d1;
        reg rsel = 1'b0;
        wire hi = addr[AW-1];
        `SPRAM_CELL ram0 (
            .ADDRESS(a14), .DATAIN(wd), .MASKWREN(4'b1111),
            .WREN(do_w), .CHIPSELECT(!hi && (do_w || pop)), .CLOCK(clk),
            .STANDBY(1'b0), .SLEEP(1'b0), .POWEROFF(1'b1), .DATAOUT(d0));
        `SPRAM_CELL ram1 (
            .ADDRESS(a14), .DATAIN(wd), .MASKWREN(4'b1111),
            .WREN(do_w), .CHIPSELECT(hi && (do_w || pop)), .CLOCK(clk),
            .STANDBY(1'b0), .SLEEP(1'b0), .POWEROFF(1'b1), .DATAOUT(d1));
        always @(posedge clk) if (pop) rsel <= hi;
        assign rd = rsel ? d1 : d0;
    end endgenerate
endmodule
