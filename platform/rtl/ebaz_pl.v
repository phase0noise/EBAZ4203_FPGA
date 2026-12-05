// EBAZ4203 PL peripheral block. One AXI4-Lite slave (4 KiB) in front of:
//   * 4 dithered-PWM channels with duty meters               (this file)
//   * pin router/mux for the 44 header and LED pads          (this file)
//   * SPI master                                             (ebaz_spi.v,    0x0A0)
//   * on-chip temperature/voltage sensors                    (ebaz_xadc.v,   0x0B0)
//   * passive Ethernet tap on the MII wires                  (ebaz_nettap.v, 0x100)
//   * packet engine: match rules, trigger, commands, log     (ebaz_pktengine.v, 0x200-0x5FF)
//   * network node: own MAC/IP, ARP, ping, UDP echo/registers (ebaz_netnode.v, 0x600-0x6FF)
// UARTs and I2C live outside (AXI UARTLite, PS I2C1) and only pass through the pin mux.
//
// Register map (byte offsets):
//   0x000 ID        ro  0xEBA24203
//   0x004 VERSION   ro  0x00040000
//   0x008 SCRATCH   rw
//   0x00C CYCLES    ro  free-running cycle counter (FCLK0)
//   0x010+0x10*k  k=0..3, one block per PWM channel:
//        +0 CTRL   rw  bit0 enable, bit1 dither enable
//        +4 DUTY   rw  Q0.24 unsigned fraction, 0x1000000 = 100 %  (float f -> round(f * 2^24))
//        +8 RES    rw  PWM counter bits N (4..16, default 10): period = 2^N cycles
//        +C MEAS   ro  measured high cycles over the last completed 2^WIN_BITS-cycle window
//   0x050+8*k ROUTE_LO / +4 ROUTE_HI  rw  pad mask (0-31 / 32-43) driven by PWM channel k
//   0x070 INV_LO, 0x074 INV_HI        rw  per-pad inversion of routed signals (reset: LED pads 42,43)
//   0x078 PAD_IN_LO, 0x07C PAD_IN_HI  ro  live pad levels
//   0x080/0x084 ROUTE_RXACT LO/HI     rw  pads that flash on received frames
//   0x088/0x08C ROUTE_TXACT LO/HI     rw  pads that flash on transmitted frames
//   0x0C0/0x0C4 ROUTE_TRIG LO/HI      rw  pads driven by the packet-engine trigger
//   0x0C8/0x0CC ROUTE_NETPWM LO/HI    rw  pads driven by the network-controlled PWM
//   0x090 PERIPH_EN rw  bit0 UART0 pins, bit1 UART1 pins, bit2 I2C pins, bit3 SPI pins,
//                       bit8 UART0 internal loopback, bit9 UART1 loopback, bit11 SPI loopback
//
// Peripheral pins (pad index = connector pin):
//   UART0 TX 40 = DATA3-19 (V20)   RX 41 = DATA3-20 (U19)
//   UART1 TX 38 = DATA3-17 (U20)   RX 39 = DATA3-18 (T19)
//   I2C  SCL 36 = DATA3-15 (P19)  SDA 37 = DATA3-16 (T20)
//   SPI  SCK 28 = DATA3-5  (M19)  MOSI 29 = DATA3-6 (N20)  MISO 30 = DATA3-7 (P18)  CS 31 = DATA3-8 (M17)
//
// A pad is, in priority order: an enabled peripheral, else a routed PWM/activity source, else PS EMIO GPIO.
module ebaz_pl #(
    parameter WIN_BITS = 24,           // meter window = 2^WIN_BITS cycles
    parameter WITH_XADC = 1            // 0 in simulation (the XADC model needs a stimulus file)
) (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 s_axi_aclk CLK" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME s_axi_aclk, ASSOCIATED_BUSIF s_axi, ASSOCIATED_RESET s_axi_aresetn, FREQ_HZ 125000000" *)
    input  wire        s_axi_aclk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 s_axi_aresetn RST" *)
    (* X_INTERFACE_PARAMETER = "XIL_INTERFACENAME s_axi_aresetn, POLARITY ACTIVE_LOW" *)
    input  wire        s_axi_aresetn,
    input  wire [11:0] s_axi_awaddr,
    input  wire        s_axi_awvalid,
    output reg         s_axi_awready,
    input  wire [31:0] s_axi_wdata,
    input  wire [3:0]  s_axi_wstrb,
    input  wire        s_axi_wvalid,
    output reg         s_axi_wready,
    output wire [1:0]  s_axi_bresp,
    output reg         s_axi_bvalid,
    input  wire        s_axi_bready,
    input  wire [11:0] s_axi_araddr,
    input  wire        s_axi_arvalid,
    output reg         s_axi_arready,
    output reg [31:0]  s_axi_rdata,
    output wire [1:0]  s_axi_rresp,
    output reg         s_axi_rvalid,
    input  wire        s_axi_rready,

    input  wire [43:0] gpio_o,         // from PS EMIO GPIO
    input  wire [43:0] gpio_t,         // 1 = PS wants input
    output wire [43:0] gpio_i,         // back to PS
    inout  wire [43:0] pad,

    input  wire        uart0_tx,
    output wire        uart0_rx,
    input  wire        uart1_tx,
    output wire        uart1_rx,

    input  wire        i2c_scl_o,      // PS I2C1 over EMIO (t = 1 releases the line)
    input  wire        i2c_scl_t,
    output wire        i2c_scl_i,
    input  wire        i2c_sda_o,
    input  wire        i2c_sda_t,
    output wire        i2c_sda_i,

    input  wire        mii_rxc,        // MII wires, observed only (names avoid BD clock inference)
    input  wire        eth_rx_dv,
    input  wire [3:0]  eth_rxd,
    input  wire        mii_txc,        // also clocks the transmit merge logic of the network node
    input  wire [0:0]  gem_tx_en,      // from the PS MAC
    input  wire [3:0]  gem_txd,
    output wire [0:0]  phy_tx_en,      // to the PHY pins
    output wire [3:0]  phy_txd
);
    assign s_axi_bresp = 2'b00;
    assign s_axi_rresp = 2'b00;
    wire clk = s_axi_aclk;
    wire rst_n = s_axi_aresetn;

    wire [43:0] pad_in;
    assign gpio_i = pad_in;

    // ------------------------------------------------------------------ register bus: two masters
    // The CPU (AXI) has priority; the network node (register access over UDP) uses idle cycles.
    wire        m_req, m_we;
    wire [9:0]  m_addr;
    wire [31:0] m_wdata;
    reg         m_ack = 1'b0, m_done = 1'b0;
    reg  [31:0] m_rdata;
    wire axi_wr  = s_axi_awvalid && s_axi_wvalid && !s_axi_bvalid && !s_axi_awready;
    wire net_wr  = m_req && m_we && !m_done && !axi_wr;
    wire do_write = axi_wr || net_wr;
    wire [9:0]  wa = axi_wr ? s_axi_awaddr[11:2] : m_addr;
    wire [31:0] wd = axi_wr ? s_axi_wdata : m_wdata;
    wire [3:0]  wstrb = axi_wr ? s_axi_wstrb : 4'hF;

    always @(posedge clk) begin
        s_axi_awready <= 1'b0;
        s_axi_wready  <= 1'b0;
        if (!rst_n) s_axi_bvalid <= 1'b0;
        else if (axi_wr) begin s_axi_awready <= 1'b1; s_axi_wready <= 1'b1; s_axi_bvalid <= 1'b1; end
        else if (s_axi_bvalid && s_axi_bready) s_axi_bvalid <= 1'b0;
    end

    // ------------------------------------------------------------------ core registers
    reg [31:0] scratch = 32'd0;
    reg [31:0] cycles = 32'd0;
    reg [3:0]  ch_en;
    reg [3:0]  ch_dither;
    reg [24:0] ch_duty [0:3];
    reg [4:0]  ch_res [0:3];
    reg [43:0] route [0:7];            // 0-3 PWM, 4 rx activity, 5 tx activity, 6 trigger, 7 net PWM
    reg [43:0] inv;
    reg [11:0] periph;
    wire [3:0]  pwm;
    wire [31:0] meas [0:3];

    function [31:0] merge(input [31:0] cur, input [31:0] nw, input [3:0] strb);
        merge = {strb[3] ? nw[31:24] : cur[31:24], strb[2] ? nw[23:16] : cur[23:16],
                 strb[1] ? nw[15:8]  : cur[15:8],  strb[0] ? nw[7:0]   : cur[7:0]};
    endfunction

    // word address of the LO mask of route k
    function [9:0] route_word(input integer k);
        route_word = (k < 4) ? (10'h14 + 2 * k) : (k < 6) ? (10'h20 + 2 * (k - 4)) : (10'h30 + 2 * (k - 6));
    endfunction

    integer wi;
    always @(posedge clk) begin
        cycles <= cycles + 32'd1;
        if (!rst_n) begin
            scratch <= 32'd0; ch_en <= 4'd0; ch_dither <= 4'hF; periph <= 12'd0;
            for (wi = 0; wi < 4; wi = wi + 1) begin ch_duty[wi] <= 25'd0; ch_res[wi] <= 5'd10; end
            for (wi = 0; wi < 8; wi = wi + 1) route[wi] <= 44'd0;
            inv <= 44'hC00_0000_0000;      // LED pads 42 and 43 are active low
        end else if (do_write) begin
            if (wa == 10'h02) scratch <= merge(scratch, wd, wstrb);
            for (wi = 0; wi < 4; wi = wi + 1) begin
                if (wa == 10'd4 + 4 * wi && wstrb[0]) begin ch_en[wi] <= wd[0]; ch_dither[wi] <= wd[1]; end
                if (wa == 10'd5 + 4 * wi) ch_duty[wi] <= merge({7'd0, ch_duty[wi]}, wd, wstrb);
                if (wa == 10'd6 + 4 * wi) ch_res[wi] <= wd[4:0];
            end
            for (wi = 0; wi < 8; wi = wi + 1) begin
                if (wa == route_word(wi))         route[wi][31:0]  <= merge(route[wi][31:0], wd, wstrb);
                if (wa == route_word(wi) + 10'd1) route[wi][43:32] <= merge({20'd0, route[wi][43:32]}, wd, wstrb);
            end
            if (wa == 10'h1C) inv[31:0]  <= merge(inv[31:0], wd, wstrb);
            if (wa == 10'h1D) inv[43:32] <= merge({20'd0, inv[43:32]}, wd, wstrb);
            if (wa == 10'h24) periph <= wd[11:0];
        end
    end

    // ------------------------------------------------------------------ AXI read (4-stage, pipelined)
    reg [9:0]  ra;
    reg [2:0]  rstate;
    reg [31:0] core_rd, core_sel;
    wire [31:0] spi_rd, xadc_rd, tap_rd, eng_rd;
    integer ri;
    always @* begin
        core_sel = 32'd0;
        case (ra)
            10'h00: core_sel = 32'hEBA24203;
            10'h01: core_sel = 32'h00040000;
            10'h02: core_sel = scratch;
            10'h03: core_sel = cycles;
            10'h1C: core_sel = inv[31:0];
            10'h1D: core_sel = {20'd0, inv[43:32]};
            10'h1E: core_sel = pad_in[31:0];
            10'h1F: core_sel = {20'd0, pad_in[43:32]};
            10'h24: core_sel = {20'd0, periph};
            default: ;
        endcase
        for (ri = 0; ri < 4; ri = ri + 1) begin
            if (ra == 10'd4 + 4 * ri) core_sel = {30'd0, ch_dither[ri], ch_en[ri]};
            if (ra == 10'd5 + 4 * ri) core_sel = {7'd0, ch_duty[ri]};
            if (ra == 10'd6 + 4 * ri) core_sel = {27'd0, ch_res[ri]};
            if (ra == 10'd7 + 4 * ri) core_sel = meas[ri];
        end
        for (ri = 0; ri < 8; ri = ri + 1) begin
            if (ra == route_word(ri))         core_sel = route[ri][31:0];
            if (ra == route_word(ri) + 10'd1) core_sel = {20'd0, route[ri][43:32]};
        end
    end
    always @(posedge clk) core_rd <= core_sel;

    reg         rnet;                           // the read in progress belongs to the network node
    wire [31:0] node_rd;
    wire [31:0] rsel = (ra[9:6] == 4'h1) ? tap_rd :                 // 0x100-0x1FF
                       (ra[9:7] == 3'b001) ? eng_rd :               // 0x200-0x3FF
                       (ra[9:6] == 4'h6) ? node_rd :                // 0x600-0x6FF
                       (ra[9:2] == 8'h0A) ? spi_rd :                // 0x0A0-0x0AF
                       (ra[9:2] == 8'h0B) ? xadc_rd : core_rd;      // 0x0B0-0x0BF
    always @(posedge clk) begin
        s_axi_arready <= 1'b0;
        m_ack <= 1'b0;
        if (!m_req) m_done <= 1'b0;
        if (net_wr) begin m_done <= 1'b1; m_ack <= 1'b1; end
        if (!rst_n) begin
            rstate <= 3'd0; s_axi_rvalid <= 1'b0; m_done <= 1'b0;
        end else case (rstate)
            3'd0: if (s_axi_arvalid) begin ra <= s_axi_araddr[11:2]; s_axi_arready <= 1'b1; rnet <= 1'b0; rstate <= 3'd1; end
                  else if (m_req && !m_we && !m_done) begin ra <= m_addr; rnet <= 1'b1; rstate <= 3'd1; end
            3'd1: rstate <= 3'd2;                       // first read stage in core and peripherals
            3'd2: rstate <= 3'd3;                       // second stage (packet engine, node)
            3'd3: begin
                      if (rnet) begin m_rdata <= rsel; m_ack <= 1'b1; m_done <= 1'b1; rstate <= 3'd0; end
                      else begin s_axi_rdata <= rsel; s_axi_rvalid <= 1'b1; rstate <= 3'd4; end
                  end
            default: if (s_axi_rready) begin s_axi_rvalid <= 1'b0; rstate <= 3'd0; end
        endcase
    end

    // ------------------------------------------------------------------ PWM channels
    reg win_end = 1'b0;
    always @(posedge clk) win_end <= (cycles[WIN_BITS-1:0] == {{(WIN_BITS-1){1'b1}}, 1'b0});
    genvar g;
    generate for (g = 0; g < 4; g = g + 1) begin : ch
        ebaz_dither_pwm u (
            .clk(clk), .rst_n(rst_n), .en(ch_en[g]), .dither(ch_dither[g]), .res(ch_res[g]),
            .duty(ch_duty[g]), .win_end(win_end), .pwm(pwm[g]), .meas(meas[g]));
    end endgenerate

    // ------------------------------------------------------------------ peripherals
    wire spi_sck, spi_mosi, spi_cs_n, spi_miso;
    ebaz_spi spi (.clk(clk), .rst_n(rst_n), .wr(do_write), .wa(wa), .wd(wd), .ra(ra), .rd(spi_rd),
                  .sck(spi_sck), .mosi(spi_mosi), .miso(spi_miso), .cs_n(spi_cs_n));

    generate if (WITH_XADC) begin : sensors
        ebaz_xadc u (.clk(clk), .rst_n(rst_n), .ra(ra), .rd(xadc_rd));
    end else begin : no_sensors
        assign xadc_rd = 32'd0;
    end endgenerate

    wire rx_act, tx_act, trig, netpwm;
    wire        rx_bs, rx_fe, rx_ok, tx_bs, tx_fe, tx_ok;
    wire [7:0]  rx_bd, tx_bd;
    wire [11:0] rx_bi, rx_len, tx_bi, tx_len;
    // The tap watches the transmit wires on the PHY side, so it also sees the node's replies.
    ebaz_nettap tap (.clk(clk), .rst_n(rst_n), .rx_clk(mii_rxc), .rx_dv(eth_rx_dv), .rxd(eth_rxd),
                     .tx_clk(mii_txc), .tx_en(phy_tx_en[0]), .txd(phy_txd),
                     .wr(do_write), .wa(wa), .wd(wd), .ra(ra), .rd(tap_rd), .rx_act(rx_act), .tx_act(tx_act),
                     .rx_bs(rx_bs), .rx_bd(rx_bd), .rx_bi(rx_bi), .rx_fe(rx_fe), .rx_ok(rx_ok), .rx_len(rx_len),
                     .tx_bs(tx_bs), .tx_bd(tx_bd), .tx_bi(tx_bi), .tx_fe(tx_fe), .tx_ok(tx_ok), .tx_len(tx_len));

    ebaz_pktengine engine (.clk(clk), .rst_n(rst_n),
        .rx_bs(rx_bs), .rx_bd(rx_bd), .rx_bi(rx_bi), .rx_fe(rx_fe), .rx_ok(rx_ok), .rx_len(rx_len),
        .tx_bs(tx_bs), .tx_bd(tx_bd), .tx_bi(tx_bi), .tx_fe(tx_fe), .tx_ok(tx_ok), .tx_len(tx_len),
        .wr(do_write), .wa(wa), .wd(wd), .ra(ra), .rd(eng_rd), .win_end(win_end), .trig(trig), .netpwm(netpwm));

    ebaz_netnode node (.clk(clk), .rst_n(rst_n),
        .rx_bs(rx_bs), .rx_bd(rx_bd), .rx_bi(rx_bi), .rx_fe(rx_fe), .rx_ok(rx_ok), .rx_len(rx_len),
        .wr(do_write), .wa(wa), .wd(wd), .ra(ra), .rd(node_rd),
        .m_req(m_req), .m_we(m_we), .m_addr(m_addr), .m_wdata(m_wdata), .m_ack(m_ack), .m_rdata(m_rdata),
        .txc(mii_txc), .gem_tx_en(gem_tx_en[0]), .gem_txd(gem_txd), .phy_tx_en(phy_tx_en[0]), .phy_txd(phy_txd));

    // ------------------------------------------------------------------ pin mux
    assign uart0_rx  = periph[8]  ? uart0_tx : periph[0] ? pad_in[41] : 1'b1;
    assign uart1_rx  = periph[9]  ? uart1_tx : periph[1] ? pad_in[39] : 1'b1;
    assign spi_miso  = periph[11] ? spi_mosi : periph[3] ? pad_in[30] : 1'b0;
    // With the I2C pins disabled the controller just sees its own drive, i.e. an empty healthy bus.
    assign i2c_scl_i = periph[2] ? pad_in[36] : (i2c_scl_t | i2c_scl_o);
    assign i2c_sda_i = periph[2] ? pad_in[37] : (i2c_sda_t | i2c_sda_o);

    reg [43:0] p_en, p_o, p_oe;
    always @* begin
        p_en = 44'd0; p_o = 44'd0; p_oe = 44'd0;
        if (periph[0]) begin p_en[40] = 1; p_o[40] = uart0_tx; p_oe[40] = 1; p_en[41] = 1; end
        if (periph[1]) begin p_en[38] = 1; p_o[38] = uart1_tx; p_oe[38] = 1; p_en[39] = 1; end
        if (periph[2]) begin
            p_en[36] = 1; p_o[36] = i2c_scl_o; p_oe[36] = !i2c_scl_t;
            p_en[37] = 1; p_o[37] = i2c_sda_o; p_oe[37] = !i2c_sda_t;
        end
        if (periph[3]) begin
            p_en[28] = 1; p_o[28] = spi_sck;  p_oe[28] = 1;
            p_en[29] = 1; p_o[29] = spi_mosi; p_oe[29] = 1;
            p_en[30] = 1;
            p_en[31] = 1; p_o[31] = spi_cs_n; p_oe[31] = 1;
        end
    end

    wire [7:0] src = {netpwm, trig, tx_act, rx_act, pwm};
    generate for (g = 0; g < 44; g = g + 1) begin : px
        wire [7:0] sel = {route[7][g], route[6][g], route[5][g], route[4][g], route[3][g], route[2][g], route[1][g], route[0][g]};
        wire routed = |sel;
        wire pv = (|(sel & src)) ^ inv[g];
        wire o  = p_en[g] ? p_o[g]  : routed ? pv   : gpio_o[g];
        wire oe = p_en[g] ? p_oe[g] : routed ? 1'b1 : ~gpio_t[g];
        IOBUF iob (.I(o), .T(~oe), .O(pad_in[g]), .IO(pad[g]));
    end endgenerate
endmodule


// First-order sigma-delta ("temporal dither") PWM. Each PWM period uses either level L or L+1,
// chosen so the long-run average equals duty exactly: 24-bit effective resolution from an N-bit PWM.
module ebaz_dither_pwm (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        en,
    input  wire        dither,
    input  wire [4:0]  res,
    input  wire [24:0] duty,
    input  wire        win_end,            // high during the last cycle of a meter window
    output reg         pwm,
    output reg  [31:0] meas
);
    // Configuration is pre-computed in registers so the per-cycle path stays short.
    reg  [4:0]  n = 5'd10;
    reg  [24:0] d = 25'd0;
    reg  [16:0] ipart = 17'd0;             // 0 .. 2^N
    reg  [23:0] fpart = 24'd0;             // fractional remainder, aligned to 24 bits
    reg  [15:0] mask = 16'h03FF;
    wire [24:0] ishift = d >> (5'd24 - n);
    wire [40:0] fshift = {16'd0, d} << n;
    always @(posedge clk) begin
        n     <= (res < 5'd4) ? 5'd4 : (res > 5'd16) ? 5'd16 : res;
        d     <= (duty > 25'h1000000) ? 25'h1000000 : duty;
        ipart <= ishift[16:0];
        fpart <= fshift[23:0];
        mask  <= (16'd1 << n) - 16'd1;     // n=16 wraps to 0, minus 1 = 0xFFFF
    end

    reg  [15:0] cnt = 16'd0;
    reg  [23:0] acc = 24'd0;
    reg  [16:0] level = 17'd0;
    reg  [31:0] hi = 32'd0;
    wire        period_end = ((cnt & mask) == mask);
    wire [24:0] sum = {1'b0, acc} + {1'b0, fpart};

    initial begin pwm = 1'b0; meas = 32'd0; end

    always @(posedge clk) begin
        if (!rst_n || !en) begin
            cnt <= 16'd0; acc <= 24'd0; level <= 17'd0; pwm <= 1'b0;
        end else begin
            cnt <= (cnt + 16'd1) & mask;
            if (period_end) begin
                if (dither) begin
                    acc   <= sum[23:0];
                    level <= ipart + {16'd0, sum[24]};
                end else begin
                    acc   <= 24'd0;
                    level <= ipart;
                end
            end
            pwm <= ({1'b0, cnt} < level);
        end
        // duty meter: count high cycles per window (runs even when disabled, then reads 0)
        if (!rst_n) begin hi <= 32'd0; meas <= 32'd0; end
        else if (win_end) begin meas <= hi + {31'd0, pwm}; hi <= 32'd0; end
        else if (pwm) hi <= hi + 32'd1;
    end
endmodule
