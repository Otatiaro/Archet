// FIFO of 16-bit words in NB (1 or 2) single-port SPRAM blocks (16 k words each),
// system clock.
//
// One access per cycle: a pop has priority, a write waits (`wready` low). The block
// former pops at most once per cycle and only what `level` shows, so writers see at
// worst one block (264 words) of back-pressure and must buffer it.
//
// Reserved writes: a writer can reserve 2 words (header slots) at the current write
// position, write data after them, then fill the reserved slots (`wslot_we`, slot
// index `wslot`) and commit. Only committed words are visible in `level`. Writers
// that never reserve commit each word (`wcommit` with `we`).
module spram_fifo #(
    parameter NB = 1,
    parameter RES = 0           // reserved writes and free space (SWO packer)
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
    localparam AW = (NB == 1) ? 14 : 15;
    localparam [AW:0] SZ = NB * 16384;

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
    always @(posedge clk) begin
        rvalid <= pop;
        if (rst) begin
            wp <= 0; cp <= 0; rp <= 0; resv <= 0; level <= 0; wfree <= SZ;
        end else begin
            rp <= rp_n;
            wp <= wp_n;
            cp <= cp_n;
            if (RES && wreserve) resv <= wp;
            level <= cp_n - rp_n;
            if (RES) wfree <= SZ - (wp_n - rp_n);
        end
    end

    // SPRAM blocks, selected by the top address bit; read data muxed by the
    // registered selection.
    generate if (NB == 1) begin : g_one
        SB_SPRAM256KA ram (
            .ADDRESS(addr[13:0]), .DATAIN(wd), .MASKWREN(4'b1111),
            .WREN(do_w), .CHIPSELECT(do_w || pop), .CLOCK(clk),
            .STANDBY(1'b0), .SLEEP(1'b0), .POWEROFF(1'b1), .DATAOUT(rd));
    end else begin : g_two
        wire [15:0] d0, d1;
        reg rsel = 1'b0;
        wire hi = addr[AW-1];
        SB_SPRAM256KA ram0 (
            .ADDRESS(addr[13:0]), .DATAIN(wd), .MASKWREN(4'b1111),
            .WREN(do_w), .CHIPSELECT(!hi && (do_w || pop)), .CLOCK(clk),
            .STANDBY(1'b0), .SLEEP(1'b0), .POWEROFF(1'b1), .DATAOUT(d0));
        SB_SPRAM256KA ram1 (
            .ADDRESS(addr[13:0]), .DATAIN(wd), .MASKWREN(4'b1111),
            .WREN(do_w), .CHIPSELECT(hi && (do_w || pop)), .CLOCK(clk),
            .STANDBY(1'b0), .SLEEP(1'b0), .POWEROFF(1'b1), .DATAOUT(d1));
        always @(posedge clk) if (pop) rsel <= hi;
        assign rd = rsel ? d1 : d0;
    end endgenerate
endmodule
