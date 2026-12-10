// Behavioural SWD target: ADIv5 DP and one MEM-AP over a 4 KB memory.
//
// Line protocol as seen at the target pins: the target samples SWDIO on the rising
// edge of SWCLK and launches its own bits TCO after the rising edge. Request (start,
// APnDP, RnW, A2, A3, parity, stop, park), TRN turnaround cycles, ACK, then 32 data
// bits and parity, then a turnaround when the target drove the data.
//
// DP: IDCODE / ABORT (0x0), CTRL/STAT (0x4), SELECT (0x8, write), RDBUFF (0xC, read).
// MEM-AP: CSW (0x00, AddrInc bits 5:4), TAR (0x04), DRW (0x0C). AP reads are posted:
// the read returns the previous AP read result, the new one is in RDBUFF.
// Fault injection: `wait_n` requests answered WAIT, `fault_next` answers FAULT once,
// `mute_next` does not answer once (protocol error), `bad_par` corrupts one parity.
// At least 50 ones on SWDIO reset the line state.
//
// Overrun detection (CTRL/STAT.ORUNDETECT, bit 0): a WAIT or FAULT answer is followed by a
// data phase anyway (ADIv5, "Sticky overrun behavior"). Read: 33 cycles that nobody drives
// right after the ACK, then the turnaround. Write: the turnaround, then 33 host bits that
// are ignored. `n_dph` counts those data phases; the model checks that the host leaves the
// line alone during a read data phase (SWDIO must stay at the pull-up level).
module swd_target #(
    parameter real TCO = 5.0,
    parameter integer TRN = 1
) (
    input  wire swclk,
    inout  wire swdio
);
    reg out = 1'b1, oe = 1'b0;
    assign #(TCO) swdio = oe ? out : 1'bz;
    pullup (swdio);

    reg [31:0] mem [0:1023];
    reg [31:0] csw = 32'h0000_0010, tar = 0, sel = 0, ctrl = 0, rdbuf = 0, ap_last = 0;
    integer wait_n = 0;
    reg fault_next = 1'b0, mute_next = 1'b0, bad_par = 1'b0;
    integer n_req = 0, n_wait = 0, n_fault = 0, n_err = 0, n_reset = 0, n_dph = 0, n_dph_err = 0;
    wire orun = ctrl[0];
    integer i;
    initial for (i = 0; i < 1024; i = i + 1) mem[i] = 32'hDEAD_0000 | i;

    localparam IDLE = 0, REQ = 1, TRN1 = 2, ACK = 3, RDATA = 4, WTRN = 5, WDATA = 6, RTRN = 7,
               RDPH = 8, WDPH = 9;   // data phases after WAIT / FAULT (overrun detection)
    reg        dph = 1'b0;            // the current WTRN leads to an ignored data phase
    integer st = IDLE, cnt = 0, ones = 0;
    reg [7:0]  rq;
    reg [2:0]  ack;
    reg [32:0] sh;
    reg        apndp, rnw;
    reg [1:0]  a;

    function [31:0] ap_read(input [1:0] ad);
        begin
            case (ad)
            2'd0: ap_read = csw;
            2'd1: ap_read = tar;
            2'd3: begin
                ap_read = mem[tar[11:2]];
                if (csw[5:4] == 2'b01) tar = tar + 4;
            end
            default: ap_read = 0;
            endcase
        end
    endfunction

    task ap_write(input [1:0] ad, input [31:0] v);
        case (ad)
        2'd0: csw = v;
        2'd1: tar = v;
        2'd3: begin
            mem[tar[11:2]] = v;
            if (csw[5:4] == 2'b01) tar = tar + 4;
        end
        default: ;
        endcase
    endtask

    always @(posedge swclk) begin
        // line reset on any host-driven run of ones
        if (!oe) begin
            ones = (swdio === 1'b1) ? ones + 1 : 0;
            if (ones == 50) begin st = IDLE; n_reset = n_reset + 1; end
        end
        case (st)
        IDLE: if (swdio === 1'b1 && ones < 50) begin
            rq = 8'b1; cnt = 1; st = REQ;
        end
        REQ: begin
            rq[cnt] = swdio;
            cnt = cnt + 1;
            if (cnt == 8) begin
                apndp = rq[1]; rnw = rq[2]; a = rq[4:3];
                if (rq[5] != ^rq[4:1] || rq[6] != 1'b0 || rq[7] != 1'b1) st = IDLE;
                else begin
                    n_req = n_req + 1;
                    if (mute_next) begin mute_next = 1'b0; st = IDLE; end
                    else begin
                        cnt = 0;
                        st = TRN1;
                    end
                end
            end
        end
        TRN1: begin
            cnt = cnt + 1;
            if (cnt == TRN) begin
                // decide the answer, drive ACK[0]
                if (wait_n > 0) begin ack = 3'b010; wait_n = wait_n - 1; n_wait = n_wait + 1; end
                else if (fault_next) begin ack = 3'b100; fault_next = 1'b0; n_fault = n_fault + 1; end
                else ack = 3'b001;
                oe <= 1'b1; out <= ack[0];
                cnt = 1;
                st = ACK;
            end
        end
        ACK: begin
            if (cnt < 3) begin out <= ack[cnt]; cnt = cnt + 1; end
            else if (ack != 3'b001 && orun) begin
                // data phase anyway
                oe <= 1'b0; cnt = 0; n_dph = n_dph + 1;
                if (rnw) st = RDPH;
                else begin dph = 1'b1; st = WTRN; end
            end
            else if (ack != 3'b001) begin oe <= 1'b0; cnt = 0; st = RTRN; end
            else if (rnw) begin
                if (apndp) begin
                    sh[31:0] = ap_last;
                    ap_last = ap_read(a);
                    rdbuf = ap_last;
                end else case (a)
                    2'd0: sh[31:0] = 32'h6BA0_2477;
                    2'd1: sh[31:0] = ctrl | 32'hF000_0000;
                    2'd3: sh[31:0] = rdbuf;
                    default: sh[31:0] = 0;
                endcase
                sh[32] = ^sh[31:0] ^ bad_par;
                bad_par = 1'b0;
                out <= sh[0];
                cnt = 1;
                st = RDATA;
            end else begin
                oe <= 1'b0;
                cnt = 0;
                st = WTRN;
            end
        end
        RDATA: begin
            if (cnt < 33) begin out <= sh[cnt]; cnt = cnt + 1; end
            else begin oe <= 1'b0; cnt = 0; st = RTRN; end
        end
        RTRN: begin
            cnt = cnt + 1;
            if (cnt == TRN) st = IDLE;
        end
        WTRN: begin
            cnt = cnt + 1;
            if (cnt == TRN) begin cnt = 0; st = dph ? WDPH : WDATA; dph = 1'b0; end
        end
        RDPH: begin
            // nobody drives: the line stays at the pull-up level
            if (swdio !== 1'b1) n_dph_err = n_dph_err + 1;
            cnt = cnt + 1;
            if (cnt == 33) begin cnt = 0; st = RTRN; end
        end
        WDPH: begin
            cnt = cnt + 1;
            if (cnt == 33) st = IDLE;
        end
        WDATA: begin
            sh[cnt] = swdio;
            cnt = cnt + 1;
            if (cnt == 33) begin
                if (sh[32] !== ^sh[31:0]) n_err = n_err + 1;
                else if (apndp) ap_write(a, sh[31:0]);
                else case (a)
                    2'd1: ctrl = sh[31:0];
                    2'd2: sel = sh[31:0];
                    default: ;
                endcase
                st = IDLE;
            end
        end
        endcase
    end
endmodule
