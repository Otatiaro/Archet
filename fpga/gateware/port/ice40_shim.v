// Behavioural stand-ins for the iCE40 primitives used by the gateware, so that it can
// be synthesised for another family to estimate its size (yosys synth_xilinx). Not a
// port: IO timing, PLL and current sinks are not modelled.
(* keep_hierarchy = 0 *)
module SB_IO #(
    parameter [5:0] PIN_TYPE = 6'b000000,
    parameter [0:0] PULLUP = 1'b0,
    parameter [0:0] NEG_TRIGGER = 1'b0,
    parameter IO_STANDARD = "SB_LVCMOS"
) (
    inout  PACKAGE_PIN,
    input  LATCH_INPUT_VALUE,
    input  CLOCK_ENABLE,
    input  INPUT_CLK,
    input  OUTPUT_CLK,
    input  OUTPUT_ENABLE,
    input  D_OUT_0,
    input  D_OUT_1,
    output D_IN_0,
    output D_IN_1
);
    reg i0, i1, o0, o1, oe;
    always @(posedge INPUT_CLK) i0 <= PACKAGE_PIN;
    always @(negedge INPUT_CLK) i1 <= PACKAGE_PIN;
    always @(posedge OUTPUT_CLK) begin o0 <= D_OUT_0; oe <= OUTPUT_ENABLE; end
    always @(negedge OUTPUT_CLK) o1 <= D_OUT_1;
    assign D_IN_0 = PIN_TYPE[0] ? PACKAGE_PIN : i0;
    assign D_IN_1 = i1;
    wire dout = PIN_TYPE[3] ? D_OUT_0 : (PIN_TYPE[5:2] == 4'b0100 || PIN_TYPE[5:2] == 4'b1000 || PIN_TYPE[5:2] == 4'b1100) ? (OUTPUT_CLK ? o0 : o1) : o0;
    wire en  = PIN_TYPE[5:4] == 2'b01 ? 1'b1 : PIN_TYPE[5:4] == 2'b10 ? OUTPUT_ENABLE : PIN_TYPE[5:4] == 2'b11 ? oe : 1'b0;
    assign PACKAGE_PIN = en ? dout : 1'bz;
endmodule

module SB_GB (input USER_SIGNAL_TO_GLOBAL_BUFFER, output GLOBAL_BUFFER_OUTPUT);
    assign GLOBAL_BUFFER_OUTPUT = USER_SIGNAL_TO_GLOBAL_BUFFER;
endmodule

(* blackbox *)
module SB_PLL40_CORE (input REFERENCECLK, input RESETB, input BYPASS, output PLLOUTGLOBAL, output LOCK);
    parameter FEEDBACK_PATH = "SIMPLE";
    parameter PLLOUT_SELECT = "GENCLK";
    parameter DIVR = 0, DIVF = 0, DIVQ = 0, FILTER_RANGE = 0;
endmodule

(* blackbox *)
module SB_RGBA_DRV (input CURREN, input RGBLEDEN, input RGB0PWM, input RGB1PWM, input RGB2PWM,
                    output RGB0, output RGB1, output RGB2);
    parameter CURRENT_MODE = "0b0";
    parameter RGB0_CURRENT = "0b000000", RGB1_CURRENT = "0b000000", RGB2_CURRENT = "0b000000";
endmodule

module SB_SPRAM256KA (
    input [13:0] ADDRESS, input [15:0] DATAIN, input [3:0] MASKWREN,
    input WREN, CHIPSELECT, CLOCK, STANDBY, SLEEP, POWEROFF,
    output reg [15:0] DATAOUT
);
    // 8 KB instead of 32 KB: the Spartan-6 LX9 has 72 KB of block RAM in all
    reg [15:0] mem [0:4095];
    always @(posedge CLOCK) if (CHIPSELECT) begin
        if (WREN) mem[ADDRESS[11:0]] <= DATAIN;
        DATAOUT <= mem[ADDRESS[11:0]];
    end
endmodule

module SB_LUT4 #(parameter [15:0] LUT_INIT = 0) (input I0, I1, I2, I3, output O);
    assign O = LUT_INIT[{I3, I2, I1, I0}];
endmodule

module SB_DFF (input C, D, output reg Q);
    always @(posedge C) Q <= D;
endmodule
