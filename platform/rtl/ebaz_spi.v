// Byte-wide SPI master (MSB first), driven from software.
//   0x0A0 CTRL   rw  bit0 CPOL, bit1 CPHA, [15:8] DIV: SCK = clk / (2*(DIV+1))
//   0x0A4 CS     rw  bit0: 1 asserts chip select (the pin goes low)
//   0x0A8 DATA   w: send a byte (ignored while busy)   r: byte received by the last transfer
//   0x0AC STATUS ro  bit0 busy
module ebaz_spi (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        wr,
    input  wire [9:0]  wa,
    input  wire [31:0] wd,
    input  wire [9:0]  ra,
    output reg  [31:0] rd,
    output reg         sck,
    output reg         mosi,
    input  wire        miso,
    output wire        cs_n
);
    reg        cpol, cpha, cs, busy;
    reg [7:0]  div, tick, tx, rx;
    reg [4:0]  edges;                        // 16 SCK edges per byte
    assign cs_n = !cs;
    (* ASYNC_REG = "TRUE" *) reg [1:0] miso_s = 2'b00;
    always @(posedge clk) miso_s <= {miso_s[0], miso};

    always @(posedge clk) begin
        if (!rst_n) begin
            cpol <= 0; cpha <= 0; cs <= 0; busy <= 0; div <= 8'd62; sck <= 0; mosi <= 0; rx <= 0;
        end else begin
            if (wr && wa == 10'h28) begin cpol <= wd[0]; cpha <= wd[1]; div <= (wd[15:8] < 8'd3) ? 8'd3 : wd[15:8]; end
            if (wr && wa == 10'h29) cs <= wd[0];
            if (!busy) begin
                sck <= cpol;
                if (wr && wa == 10'h2A) begin
                    busy <= 1; tick <= 0; edges <= 0; tx <= wd[7:0];
                    if (!cpha) mosi <= wd[7];        // mode 0/2: first bit is out before the first edge
                end
            end else if (tick != div) begin
                tick <= tick + 8'd1;
            end else begin
                tick <= 0;
                if (edges == 5'd16) begin
                    busy <= 0;
                end else begin
                    sck <= !sck;
                    edges <= edges + 5'd1;
                    if (edges[0] == cpha) begin
                        rx <= {rx[6:0], miso_s[1]};          // sampling edge
                    end else if (!cpha) begin
                        tx <= {tx[6:0], 1'b0}; mosi <= tx[6]; // mode 0/2 shifts on the trailing edge
                    end else begin
                        mosi <= tx[7]; tx <= {tx[6:0], 1'b0}; // mode 1/3 shifts on the leading edge
                    end
                end
            end
        end
    end

    always @(posedge clk)
        rd <= (ra == 10'h28) ? {16'd0, div, 6'd0, cpha, cpol} :
              (ra == 10'h29) ? {31'd0, cs} :
              (ra == 10'h2A) ? {24'd0, rx} :
              (ra == 10'h2B) ? {31'd0, busy} : 32'd0;
endmodule
