// SWO line model shared by the test benches: NRZ 8N1, LSB first, frames back to back.
// Requires in the including module: reg [7:0] stim[], integer gmax, seed;
// real t0, tb_bit, jit, asym. Edges: t0 + g * tb_bit, plus uniform jitter (jit peak to
// peak) and asymmetry (rising edges asym / 2 late, falling edges asym / 2 early).
real    next_edge;
integer g;
reg     next_level;

function bit_at(input integer gi);   // line level during bit gi of the stream
    integer byte_i, pos;
    begin
        if (gi < 0 || gi >= gmax) bit_at = 1'b1;
        else begin
            byte_i = gi / 10;
            pos = gi % 10;
            if (pos == 0) bit_at = 1'b0;
            else if (pos == 9) bit_at = 1'b1;
            else bit_at = stim[byte_i][pos - 1];
        end
    end
endfunction

// Next level change after bit boundary g (start with g = -1).
task advance;
    integer jp;
    begin
        g = g + 1;
        while (g < gmax + 1 && bit_at(g) == bit_at(g - 1)) g = g + 1;
        if (g > gmax) next_edge = 1.0e30;
        else begin
            next_level = bit_at(g);
            jp = $dist_uniform(seed, -500, 500);
            next_edge = t0 + g * tb_bit + jit * jp / 1000.0
                      + (next_level ? asym / 2.0 : -asym / 2.0);
        end
    end
endtask
