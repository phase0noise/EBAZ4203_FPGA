module fpga_clock_reset #(
    parameter USE_FABRIC_CLOCK = 0
) (
    input wire fabric_clock,
    output wire clock,
    output wire resetn
);
    wire configuration_clock;
    wire startup_complete;

    STARTUPE2 startup (
        .CFGCLK(),
        .CFGMCLK(configuration_clock),
        .EOS(startup_complete),
        .PREQ(),
        .CLK(1'b0),
        .GSR(1'b0),
        .GTS(1'b0),
        .KEYCLEARB(1'b1),
        .PACK(1'b0),
        .USRCCLKO(1'b0),
        .USRCCLKTS(1'b1),
        .USRDONEO(1'b1),
        .USRDONETS(1'b1)
    );

    generate
        if (USE_FABRIC_CLOCK) begin : use_ps_clock
            assign clock = fabric_clock;
        end else begin : use_configuration_clock
            BUFG clock_buffer (.I(configuration_clock), .O(clock));
        end
    endgenerate

    // Release reset only after configuration completes and the clock advances.
    (* ASYNC_REG = "TRUE" *) reg [1:0] reset_release = 2'b00;
    always @(posedge clock)
        reset_release <= {reset_release[0], startup_complete};
    assign resetn = reset_release[1];
endmodule
