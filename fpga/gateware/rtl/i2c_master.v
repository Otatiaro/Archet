// I2C master, system clock, one operation per command (protocol: docs/protocol.md,
// "Shield services"). Open drain: the outputs pull low when their enable is set; clock
// stretching by the slave is honoured.
//   op 1 START (repeated START if the bus is ours), 2 STOP, 3 WRITE data (the slave's
//   ACK in `ack`), 4 READ (`nack` sent after the byte, the byte in `rx`)
// The SCL period is 4 x `qdiv` cycles (qdiv >= 2).
module i2c_master (
    input  wire        clk,
    input  wire        rst,
    input  wire [15:0] qdiv,
    input  wire        cmd,              // strobe
    input  wire [2:0]  op,
    input  wire [7:0]  data,
    input  wire        nack,
    output reg         busy = 1'b0,
    output reg         ack = 1'b0,       // 1: the slave acknowledged
    output reg  [7:0]  rx = 0,
    output reg         scl_oe = 1'b0,    // 1: pull SCL low
    output reg         sda_oe = 1'b0,
    input  wire        scl_in,
    input  wire        sda_in
);
    reg [2:0] scl_s = 3'b111, sda_s = 3'b111;
    always @(posedge clk) begin scl_s <= {scl_s[1:0], scl_in}; sda_s <= {sda_s[1:0], sda_in}; end
    wire scl = scl_s[2], sda = sda_s[2];

    // quarter-period ticks
    reg  [15:0] qc = 0;
    wire        q = qc == 0;
    always @(posedge clk) qc <= (q || !busy) ? qdiv - 1'b1 : qc - 1'b1;

    reg  [2:0]  cop = 0;
    reg  [3:0]  bitn = 0;                // 8 data bits, then the acknowledge
    reg  [1:0]  ph = 0;                  // quarter within the bit
    reg  [8:0]  sh = 0;
    always @(posedge clk) begin
        if (!busy) begin
            if (cmd) begin
                busy <= 1'b1; cop <= op; ph <= 0; bitn <= 0;
                sh <= op == 3'd4 ? {8'hFF, nack} : {data, 1'b1};
            end
        end else if (q) begin
            ph <= ph + 1'b1;
            case (cop)
            3'd1: case (ph)                  // START: SDA released, SCL released, SDA low, SCL low
                0: begin sda_oe <= 1'b0; end
                1: begin scl_oe <= 1'b0; end
                2: if (scl) sda_oe <= 1'b1; else ph <= ph;     // stretched
                3: begin scl_oe <= 1'b1; busy <= 1'b0; end
                endcase
            3'd2: case (ph)                  // STOP: SDA low, SCL released, SDA released
                0: begin sda_oe <= 1'b1; end
                1: begin scl_oe <= 1'b0; end
                2: if (scl) sda_oe <= 1'b0; else ph <= ph;
                3: busy <= 1'b0;
                endcase
            default: case (ph)               // a bit: SDA set, SCL high, sample, SCL low
                0: sda_oe <= !sh[8];
                1: scl_oe <= 1'b0;
                2: if (!scl) ph <= ph;       // stretched
                   else begin
                       sh <= {sh[7:0], sda};
                       if (bitn == 4'd8) begin
                           if (cop == 3'd3) ack <= !sda;
                           else rx <= sh[7:0];
                       end
                   end
                3: begin
                    scl_oe <= 1'b1;
                    if (bitn == 4'd8) begin busy <= 1'b0; sda_oe <= 1'b0; end
                    bitn <= bitn + 1'b1;
                end
                endcase
            endcase
        end
        if (rst) begin busy <= 1'b0; scl_oe <= 1'b0; sda_oe <= 1'b0; end
    end
endmodule
