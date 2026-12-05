module gpio_probe (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 clock CLK" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME clock, FREQ_HZ 100000000, ASSOCIATED_RESET resetn" *)
    output wire clock,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 resetn RST" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME resetn, POLARITY ACTIVE_LOW" *)
    output wire resetn,
    input wire [2:0] control,
    input wire data3_19,
    input wire data3_20,
    output wire [31:0] status
);
    fpga_clock_reset clock_reset (.fabric_clock(1'b0), .clock(clock), .resetn(resetn));

    (* ASYNC_REG = "TRUE" *) reg [1:0] probe_meta = 2'b00;
    (* ASYNC_REG = "TRUE" *) reg [1:0] probe_sync = 2'b00;
    always @(posedge clock) begin
        probe_meta <= {data3_20, data3_19};
        probe_sync <= probe_meta;
    end

    // Control bits are run, clear, and invert the internal receive signal.
    wire run = control[0];
    wire clear = control[1];
    wire inject_error = control[2];
    reg [15:0] divider = 16'd0;
    reg [15:0] pattern = 16'h0001;
    reg [14:0] samples = 15'd0;
    reg [14:0] errors = 15'd0;
    wire feedback = pattern[15] ^ pattern[13] ^ pattern[12] ^ pattern[10];
    wire expected_bit = pattern[15];
    reg [1:0] receive_pipe = 2'b00;
    always @(posedge clock)
        receive_pipe <= {receive_pipe[0], expected_bit ^ inject_error};

    always @(posedge clock) begin
        if (!resetn || clear) begin
            divider <= 16'd0;
            pattern <= 16'h0001;
            samples <= 15'd0;
            errors <= 15'd0;
        end else if (run && samples != 15'h7fff) begin
            divider <= divider + 16'd1;
            if (&divider) begin
                pattern <= {pattern[14:0], feedback};
                samples <= samples + 15'd1;
                if (receive_pipe[1] != expected_bit)
                    errors <= errors + 15'd1;
            end
        end else begin
            divider <= 16'd0;
        end
    end

    // Bits 31:30 are the two sampled pads, then 15 errors and 15 samples.
    assign status = {probe_sync, errors, samples};
endmodule
