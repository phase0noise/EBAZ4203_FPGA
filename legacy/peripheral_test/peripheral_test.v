module peripheral_test (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 fabric_clock CLK" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME fabric_clock, FREQ_HZ 125000000, ASSOCIATED_RESET resetn" *)
    input wire fabric_clock,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 resetn RST" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME resetn, POLARITY ACTIVE_LOW" *)
    output wire resetn,
    input wire [5:0] control,
    input wire data3_20,
    input wire uart_tx,
    output wire uart_rx,
    output wire [31:0] status,
    output wire data3_19,
    output wire led_green_n,
    output wire led_red_n
);
    fpga_clock_reset #(.USE_FABRIC_CLOCK(1)) clock_reset (
        .fabric_clock(fabric_clock), .clock(), .resetn(resetn)
    );

    reg [26:0] ticks = 27'd0;
    reg phase = 1'b0;
    always @(posedge fabric_clock) begin
        if (!resetn) begin
            ticks <= 27'd0;
            phase <= 1'b0;
        end else if (ticks == 27'd124999999) begin
            ticks <= 27'd0;
            phase <= !phase;
        end else begin
            ticks <= ticks + 27'd1;
        end
    end

    (* ASYNC_REG = "TRUE" *) reg [1:0] receive_sync = 2'b11;
    always @(posedge fabric_clock)
        receive_sync <= {receive_sync[0], data3_20};
    assign uart_rx = receive_sync[1];

    // Control bits enable DATA3 TX, select UART, select manual LEDs,
    // set green and red independently, and enable the LED outputs.
    wire tx_enabled = resetn && control[0];
    wire tx_level = control[1] ? uart_tx : phase;
    wire leds_enabled = resetn && control[5];
    wire green_on = control[2] ? control[3] : !phase;
    wire red_on = control[2] ? control[4] : phase;

    OBUFT tx_buffer (.I(tx_level), .T(!tx_enabled), .O(data3_19));
    OBUFT green_buffer (.I(!green_on), .T(!leds_enabled), .O(led_green_n));
    OBUFT red_buffer (.I(!red_on), .T(!leds_enabled), .O(led_red_n));

    assign status = {25'd0, leds_enabled, leds_enabled && red_on,
                     leds_enabled && green_on, control[1], tx_enabled,
                     uart_rx, phase};
endmodule
