module smoke_test;
    wire configuration_clock;
    wire clock;

    STARTUPE2 startup (
        .CFGMCLK(configuration_clock),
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

    BUFG clock_buffer (.I(configuration_clock), .O(clock));

    // Keep the counter in the netlist even though the test has no external pins.
    (* DONT_TOUCH = "yes" *) reg [7:0] counter = 8'd0;
    always @(posedge clock)
        counter <= counter + 8'd1;
endmodule
