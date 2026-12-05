module axi_counter (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 clock CLK" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME clock, FREQ_HZ 100000000, ASSOCIATED_RESET resetn" *)
    output wire clock,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 resetn RST" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME resetn, POLARITY ACTIVE_LOW" *)
    output wire resetn,
    input wire [1:0] control,
    output reg [31:0] count = 32'd0
);
    fpga_clock_reset clock_reset (.fabric_clock(1'b0), .clock(clock), .resetn(resetn));

    always @(posedge clock) begin
        if (!resetn || control[1])
            count <= 32'd0;
        else if (control[0])
            count <= count + 32'd1;
    end
endmodule
