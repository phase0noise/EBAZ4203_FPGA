// On-chip sensors, read straight from the XADC in its default (monitor) mode.
//   0x0B0 TEMP    ro  raw 16-bit: deg C  = raw * 503.975 / 65536 - 273.15
//   0x0B4 VCCINT  ro  raw 16-bit: volts  = raw * 3 / 65536
//   0x0B8 VCCAUX  ro
//   0x0BC VCCBRAM ro
module ebaz_xadc (
    input  wire        clk,                  // 125 MHz; ADCCLK = clk/5 = 25 MHz
    input  wire        rst_n,
    input  wire [9:0]  ra,
    output reg  [31:0] rd
);
    reg         den;
    reg  [1:0]  idx;
    reg         waiting;
    reg  [15:0] val [0:3];
    wire [6:0]  daddr = (idx == 2'd0) ? 7'h00 : (idx == 2'd1) ? 7'h01 : (idx == 2'd2) ? 7'h02 : 7'h06;
    wire [15:0] dout;
    wire        drdy;

    XADC #(
        .INIT_40(16'h0000), .INIT_41(16'h0000), .INIT_42(16'h0500)
    ) xadc (
        .DCLK(clk), .DEN(den), .DWE(1'b0), .DADDR(daddr), .DI(16'h0000), .DO(dout), .DRDY(drdy),
        .RESET(!rst_n), .CONVST(1'b0), .CONVSTCLK(1'b0), .VP(1'b0), .VN(1'b0),
        .VAUXP(16'h0000), .VAUXN(16'h0000),
        .ALM(), .BUSY(), .CHANNEL(), .EOC(), .EOS(), .JTAGBUSY(), .JTAGLOCKED(), .JTAGMODIFIED(), .MUXADDR(), .OT()
    );

    always @(posedge clk) begin
        den <= 1'b0;
        if (!rst_n) begin
            idx <= 2'd0; waiting <= 1'b0;
        end else if (!waiting) begin
            den <= 1'b1; waiting <= 1'b1;
        end else if (drdy) begin
            val[idx] <= dout; idx <= idx + 2'd1; waiting <= 1'b0;
        end
    end

    always @(posedge clk) rd <= (ra[9:2] == 8'h0B) ? {16'd0, val[ra[1:0]]} : 32'd0;
endmodule
