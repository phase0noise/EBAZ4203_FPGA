// Self-checking testbench for ebaz_pl. Run with:  powershell -File platform\sim\run_sim.ps1
`timescale 1ns/1ps
module tb_ebaz_pl;
    localparam WIN = 16;                       // meter window 2^16 cycles to keep the sim short
    reg clk = 0, rst_n = 0;
    always #4 clk = ~clk;                      // 125 MHz

    reg  [11:0] awaddr = 0, araddr = 0;
    reg         awvalid = 0, wvalid = 0, bready = 1, arvalid = 0, rready = 1;
    reg  [31:0] wdata = 0;
    wire        awready, wready, bvalid, arready, rvalid;
    wire [31:0] rdata;
    wire [43:0] gpio_i;
    tri  [43:0] pad;

    reg  uart0_tx = 1, uart1_tx = 1, drv41_en = 0, drv41 = 0;
    wire uart0_rx, uart1_rx;
    reg  scl_o = 0, scl_t = 1, sda_o = 0, sda_t = 1;
    wire scl_i, sda_i;
    assign pad[41] = drv41_en ? drv41 : 1'bz;
    pullup (pad[36]); pullup (pad[37]);

    // MII clocks deliberately drift against the 125 MHz fabric clock
    reg eth_rx_clk = 0, eth_tx_clk = 0, eth_rx_dv = 0, eth_tx_en = 0;
    reg [3:0] eth_rxd = 0, eth_txd = 0;
    wire phy_en;
    wire [3:0] phy_d;
    always #20.004 eth_rx_clk = ~eth_rx_clk;
    always #19.997 eth_tx_clk = ~eth_tx_clk;

    ebaz_pl #(.WIN_BITS(WIN), .WITH_XADC(0)) dut (
        .s_axi_aclk(clk), .s_axi_aresetn(rst_n),
        .s_axi_awaddr(awaddr), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(4'hF), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bresp(), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_araddr(araddr), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rdata(rdata), .s_axi_rresp(), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .gpio_o(44'd0), .gpio_t({44{1'b1}}), .gpio_i(gpio_i), .pad(pad),
        .uart0_tx(uart0_tx), .uart0_rx(uart0_rx), .uart1_tx(uart1_tx), .uart1_rx(uart1_rx),
        .i2c_scl_o(scl_o), .i2c_scl_t(scl_t), .i2c_scl_i(scl_i),
        .i2c_sda_o(sda_o), .i2c_sda_t(sda_t), .i2c_sda_i(sda_i),
        .mii_rxc(eth_rx_clk), .eth_rx_dv(eth_rx_dv), .eth_rxd(eth_rxd),
        .mii_txc(eth_tx_clk), .gem_tx_en(eth_tx_en), .gem_txd(eth_txd), .phy_tx_en(phy_en), .phy_txd(phy_d));

    integer errors = 0;

    task axi_write(input [11:0] a, input [31:0] d);
        begin
            @(posedge clk); awaddr <= a; wdata <= d; awvalid <= 1; wvalid <= 1;
            wait (awready && wready); @(posedge clk); awvalid <= 0; wvalid <= 0;
            wait (bvalid); @(posedge clk);
        end
    endtask

    task axi_read(input [11:0] a, output [31:0] d);
        begin
            @(posedge clk); araddr <= a; arvalid <= 1;
            wait (arready); @(posedge clk); arvalid <= 0;
            wait (rvalid); d = rdata; @(posedge clk);
        end
    endtask

    task check(input [319:0] what, input [31:0] got, input [31:0] want, input [31:0] tol);
        begin
            if (^got === 1'bx || (got > want ? got - want : want - got) > tol) begin
                $display("FAIL %0s: got %0h want %0h (+-%0d)", what, got, want, tol); errors = errors + 1;
            end else $display("ok   %0s: got %0h", what, got);
        end
    endtask

    task read_check(input [319:0] what, input [11:0] a, input [31:0] want);
        reg [31:0] v;
        begin axi_read(a, v); check(what, v, want, 0); end
    endtask

    task wait_windows(input integer n); begin repeat (n * (1 << WIN)) @(posedge clk); end endtask

    // ---------------------------------------------------------------- Ethernet frame generator
    reg [7:0] frm [0:1599];

    // ---------------------------------------------------------------- PHY-side transmit monitor
    // Decodes every frame leaving towards the PHY, checks its FCS and records the idle gap before it.
    localparam MAXF = 16;
    reg [7:0] mon [0:MAXF*1600-1];
    integer mon_n = 0, mon_len [0:MAXF-1], mon_gap [0:MAXF-1], mon_ok [0:MAXF-1];
    integer m_nib = 0, m_idle = 1000, m_cur = 0;
    reg m_in = 0, m_sfd = 0;
    reg [3:0] m_lo;
    reg [31:0] m_crc;
    function [31:0] crc4n(input [31:0] c, input [3:0] n);
        integer k;
        begin
            crc4n = c;
            for (k = 0; k < 4; k = k + 1) crc4n = (crc4n[0] ^ n[k]) ? ((crc4n >> 1) ^ 32'hEDB88320) : (crc4n >> 1);
        end
    endfunction
    always @(negedge eth_tx_clk) begin
        if (phy_en === 1'b1) begin
            if (!m_in) begin m_in = 1; m_sfd = 0; m_cur = mon_n % MAXF; mon_gap[m_cur] = m_idle; end
            if (!m_sfd) begin if (phy_d == 4'hD) begin m_sfd = 1; m_nib = 0; m_crc = 32'hFFFFFFFF; end end
            else begin
                m_crc = crc4n(m_crc, phy_d);
                if (!m_nib[0]) m_lo = phy_d; else mon[m_cur * 1600 + m_nib / 2] = {phy_d, m_lo};
                m_nib = m_nib + 1;
            end
            m_idle = 0;
        end else begin
            if (m_in) begin
                m_in = 0; mon_len[m_cur] = m_nib / 2 - 4; mon_ok[m_cur] = (m_crc == 32'hDEBB20E3) && !m_nib[0];
                mon_n = mon_n + 1;
            end
            m_idle = m_idle + 1;
        end
    end
    function [7:0] mb(input integer fr, input integer i); mb = mon[(fr % MAXF) * 1600 + i]; endfunction
    function [15:0] mw(input integer fr, input integer i); mw = {mb(fr, i), mb(fr, i + 1)}; endfunction
    function [31:0] m32(input integer fr, input integer i); m32 = {mw(fr, i), mw(fr, i + 2)}; endfunction
    // one's-complement sum of captured frame bytes [a, b): 16'hFFFF means a valid checksum
    function [15:0] csum(input integer fr, input integer a, input integer b);
        integer i; reg [31:0] s;
        begin
            s = 0;
            for (i = a; i < b; i = i + 2) s = s + {mb(fr, i), (i + 1 < b) ? mb(fr, i + 1) : 8'h00};
            while (s[31:16] != 0) s = s[15:0] + s[31:16];
            csum = s[15:0];
        end
    endfunction
    task wait_frames(input integer n);
        integer to;
        begin
            to = 0;
            while (mon_n < n && to < 200000) begin @(posedge clk); to = to + 1; end
            if (mon_n < n) begin $display("FAIL timeout waiting for frame %0d", n); errors = errors + 1; end
        end
    endtask
    integer flen;                              // including FCS

    function [31:0] crc8(input [31:0] c, input [7:0] b);
        integer k;
        begin
            crc8 = c;
            for (k = 0; k < 8; k = k + 1) crc8 = (crc8[0] ^ b[k]) ? ((crc8 >> 1) ^ 32'hEDB88320) : (crc8 >> 1);
        end
    endfunction

    task build(input [47:0] dst, input [15:0] etype, input integer paylen, input corrupt);
        integer j, n; reg [31:0] c;
        begin
            for (j = 0; j < 6; j = j + 1) frm[j] = dst[47 - 8*j -: 8];
            for (j = 0; j < 6; j = j + 1) frm[6 + j] = 8'h02 + j;
            frm[12] = etype[15:8]; frm[13] = etype[7:0];
            for (j = 0; j < paylen; j = j + 1) frm[14 + j] = j * 7 + 3;
            n = 14 + paylen; c = 32'hFFFFFFFF;
            for (j = 0; j < n; j = j + 1) c = crc8(c, frm[j]);
            c = ~c;
            frm[n] = c[7:0]; frm[n+1] = c[15:8]; frm[n+2] = c[23:16]; frm[n+3] = c[31:24];
            flen = n + 4;
            if (corrupt) frm[20] = frm[20] ^ 8'h10;
        end
    endtask

    time t_rxend, t_txb;

    task refcs;                                 // recompute the FCS after editing frame bytes
        integer j; reg [31:0] c;
        begin
            c = 32'hFFFFFFFF; for (j = 0; j < flen - 4; j = j + 1) c = crc8(c, frm[j]); c = ~c;
            frm[flen-4] = c[7:0]; frm[flen-3] = c[15:8]; frm[flen-2] = c[23:16]; frm[flen-1] = c[31:24];
        end
    endtask

    reg [511:0] pval, pmsk;                     // rule pattern being assembled, byte 0 in bits 7:0
    task put(input integer off, input [7:0] v); begin pval[8*off +: 8] = v; pmsk[8*off +: 8] = 8'hFF; end endtask
    task load_rule(input integer r, input [4:0] ctrl, input [11:0] minlen, input [11:0] offset);
        integer w;
        begin
            axi_write(12'h200 + 12'h40 * r, 0);
            for (w = 0; w < 16; w = w + 1) begin
                axi_write(12'h400 + 12'h80 * r + 4 * w, pval[32*w +: 32]);
                axi_write(12'h440 + 12'h80 * r + 4 * w, pmsk[32*w +: 32]);
            end
            axi_write(12'h204 + 12'h40 * r, minlen); axi_write(12'h208 + 12'h40 * r, offset);
            axi_write(12'h200 + 12'h40 * r, ctrl);
            pval = 0; pmsk = 0;
        end
    endtask

    task udp_cmd(input [31:0] magic, input [31:0] cmdword, input corrupt);
        begin
            build(48'h000A35000122, 16'h0800, 46, 0);
            frm[23] = 17; frm[36] = 8'h10; frm[37] = 8'h92;                 // UDP, destination port 4242
            {frm[42], frm[43], frm[44], frm[45]} = magic;
            {frm[46], frm[47], frm[48], frm[49]} = cmdword;
            refcs;
            if (corrupt) frm[47] = frm[47] ^ 8'h01;
        end
    endtask

    // ---------------------------------------------------------------- frames addressed to the node
    localparam [47:0] NODE_MAC = 48'h02EBA2420301, PEER_MAC = 48'h002590E10119, LINUX_MAC = 48'h000A35000122;
    localparam [31:0] NODE_IP = 32'h0A2A0015, PEER_IP = 32'h0A2A000A, LINUX_IP = 32'h0A2A0014;
    task put16(input integer i, input [15:0] v); begin frm[i] = v[15:8]; frm[i+1] = v[7:0]; end endtask
    task put32(input integer i, input [31:0] v); begin put16(i, v[31:16]); put16(i + 2, v[15:0]); end endtask
    task put48(input integer i, input [47:0] v); begin put16(i, v[47:32]); put32(i + 2, v[31:0]); end endtask
    task finish_frame(input integer n);         // n = bytes before FCS; pads to 60 and appends the FCS
        integer j; reg [31:0] c;
        begin
            while (n < 60) begin frm[n] = 0; n = n + 1; end
            c = 32'hFFFFFFFF; for (j = 0; j < n; j = j + 1) c = crc8(c, frm[j]); c = ~c;
            frm[n] = c[7:0]; frm[n+1] = c[15:8]; frm[n+2] = c[23:16]; frm[n+3] = c[31:24];
            flen = n + 4;
        end
    endtask
    task ip_csum_fix;                           // fills in the IPv4 header checksum
        integer j; reg [31:0] s;
        begin
            put16(24, 0); s = 0;
            for (j = 14; j < 34; j = j + 2) s = s + {frm[j], frm[j+1]};
            while (s[31:16] != 0) s = s[15:0] + s[31:16];
            put16(24, ~s[15:0]);
        end
    endtask
    task l4_csum_fix(input integer at, input integer a, input integer b);
        integer j; reg [31:0] s;
        begin
            put16(at, 0); s = 0;
            for (j = a; j < b; j = j + 2) s = s + {frm[j], (j + 1 < b) ? frm[j+1] : 8'h00};
            while (s[31:16] != 0) s = s[15:0] + s[31:16];
            put16(at, ~s[15:0]);
        end
    endtask
    task arp_request(input [31:0] target);
        begin
            put48(0, 48'hFFFFFFFFFFFF); put48(6, PEER_MAC); put16(12, 16'h0806);
            put16(14, 1); put16(16, 16'h0800); frm[18] = 6; frm[19] = 4; put16(20, 1);
            put48(22, PEER_MAC); put32(28, PEER_IP); put48(32, 0); put32(38, target);
            finish_frame(42);
        end
    endtask
    task ipv4(input [47:0] dmac, input [31:0] dip, input [7:0] proto, input integer l4len);
        begin
            put48(0, dmac); put48(6, PEER_MAC); put16(12, 16'h0800);
            frm[14] = 8'h45; frm[15] = 0; put16(16, 20 + l4len); put16(18, 16'h1234); put16(20, 16'h4000);
            frm[22] = 128; frm[23] = proto; put32(26, PEER_IP); put32(30, dip);
            ip_csum_fix;
        end
    endtask
    task ping(input [47:0] dmac, input [31:0] dip, input integer plen);
        integer j;
        begin
            ipv4(dmac, dip, 1, 8 + plen);
            frm[34] = 8; frm[35] = 0; put16(38, 16'h0001); put16(40, 16'h00A7);
            for (j = 0; j < plen; j = j + 1) frm[42 + j] = 8'h61 + j % 23;
            l4_csum_fix(36, 34, 42 + plen);
            finish_frame(42 + plen);
        end
    endtask
    task udp(input [15:0] dport, input integer plen);  // payload frm[42 ..] must be filled by the caller
        begin
            ipv4(NODE_MAC, NODE_IP, 17, 8 + plen);
            put16(34, 16'd50000); put16(36, dport); put16(38, 8 + plen); put16(40, 0);
            finish_frame(42 + plen);
        end
    endtask

    // Each sender takes its own copy of frm[] at the start, so receive and transmit can run in parallel.
    reg [7:0] rxf [0:1599], txf [0:1599];
    integer rxlen, txlen;
    task send_rx;                              // PHY changes RXD on the falling edge
        integer j;
        begin
            rxlen = flen; for (j = 0; j < flen; j = j + 1) rxf[j] = frm[j];
            for (j = 0; j < 15; j = j + 1) begin @(negedge eth_rx_clk); eth_rx_dv <= 1; eth_rxd <= 4'h5; end
            @(negedge eth_rx_clk); eth_rxd <= 4'hD;
            for (j = 0; j < rxlen; j = j + 1) begin
                @(negedge eth_rx_clk); eth_rxd <= rxf[j][3:0];
                @(negedge eth_rx_clk); eth_rxd <= rxf[j][7:4];
            end
            @(negedge eth_rx_clk); eth_rx_dv <= 0; eth_rxd <= 0; t_rxend = $time;
            repeat (24) @(negedge eth_rx_clk);
        end
    endtask

    task tx_nib(input en, input [3:0] n);      // MAC changes TXD shortly after the rising edge
        begin @(posedge eth_tx_clk); #6; eth_tx_en <= en; eth_txd <= n; end
    endtask

    task send_tx;
        integer j;
        begin
            txlen = flen; for (j = 0; j < flen; j = j + 1) txf[j] = frm[j];
            for (j = 0; j < 15; j = j + 1) tx_nib(1, 4'h5);
            tx_nib(1, 4'hD);
            for (j = 0; j < txlen; j = j + 1) begin
                tx_nib(1, txf[j][3:0]); tx_nib(1, txf[j][7:4]);
                if (j == 0) t_txb = $time;
            end
            tx_nib(0, 0);
            repeat (24) @(posedge eth_tx_clk);
        end
    endtask

    task spi_byte(input [7:0] b, output [7:0] got);
        reg [31:0] s;
        begin
            axi_write(12'h0A8, b);
            s = 1; while (s[0]) axi_read(12'h0AC, s);
            axi_read(12'h0A8, s); got = s[7:0];
        end
    endtask

    reg [31:0] r;
    reg [7:0] rb;
    real f;
    integer duty, lows, edges28;
    reg prev28;
    always @(posedge clk) begin prev28 <= pad[28]; if (pad[28] !== prev28 && (pad[28] === 1'b0 || pad[28] === 1'b1)) edges28 = edges28 + 1; end

    initial begin
        repeat (8) @(posedge clk); rst_n = 1; repeat (4) @(posedge clk);

        read_check("ID", 12'h000, 32'hEBA24203);
        read_check("VERSION", 12'h004, 32'h00040000);
        axi_write(12'h008, 32'hA5A55A5A); read_check("scratch", 12'h008, 32'hA5A55A5A);

        // ---------------------------------------------------------------- dithered PWM
        f = 0.123456789; duty = $rtoi(f * 16777216.0 + 0.5);
        axi_write(12'h018, 6); axi_write(12'h014, duty); axi_write(12'h010, 3);
        wait_windows(3); axi_read(12'h01C, r); check("dither on res6", r, $rtoi(f * 65536.0 + 0.5), 2);
        axi_write(12'h010, 1); wait_windows(3); axi_read(12'h01C, r); check("dither off res6", r, 7 * 1024, 0);
        f = 0.3; duty = $rtoi(f * 16777216.0 + 0.5);
        axi_write(12'h018, 10); axi_write(12'h014, duty); axi_write(12'h010, 3);
        wait_windows(3); axi_read(12'h01C, r); check("dither on res10", r, $rtoi(f * 65536.0 + 0.5), 2);
        axi_write(12'h014, 32'h1000000); wait_windows(3); axi_read(12'h01C, r); check("duty 100%", r, 1 << WIN, 1);
        axi_write(12'h014, 0); wait_windows(3); axi_read(12'h01C, r); check("duty 0%", r, 0, 0);
        axi_write(12'h018, 16); axi_write(12'h014, 32'h800000);
        wait_windows(3); axi_read(12'h01C, r); check("res16 duty .5", r, 1 << (WIN - 1), 2);

        // ---------------------------------------------------------------- router
        axi_write(12'h018, 6); axi_write(12'h014, 32'h400000); axi_write(12'h054, 32'h400);
        wait_windows(2);
        lows = 0; repeat (1 << WIN) begin @(posedge clk); if (pad[42] === 1'b0) lows = lows + 1; end
        check("pad42 low ~25% (active-low LED)", lows, (1 << WIN) / 4, 2);
        axi_write(12'h054, 0); repeat (3) @(posedge clk);
        check("unrouted pad floats", {31'd0, pad[42] === 1'bz}, 1, 0);

        // ---------------------------------------------------------------- UART pin mux
        check("uart0 rx idles high when disabled", {31'd0, uart0_rx}, 1, 0);
        axi_write(12'h090, 32'h1); uart0_tx = 0; drv41_en = 1; drv41 = 1; #50;
        check("uart0 tx drives pad40", {31'd0, pad[40]}, 0, 0);
        check("uart0 rx follows pad41", {31'd0, uart0_rx}, 1, 0);
        drv41 = 0; #50; check("uart0 rx follows pad41 low", {31'd0, uart0_rx}, 0, 0);
        axi_write(12'h090, 32'h100); uart0_tx = 1; #50; check("uart0 loopback", {31'd0, uart0_rx}, 1, 0);
        uart0_tx = 0; #50; check("uart0 loopback low", {31'd0, uart0_rx}, 0, 0);
        drv41_en = 0; uart0_tx = 1;

        // ---------------------------------------------------------------- I2C open drain
        axi_write(12'h090, 32'h4); scl_t = 0; scl_o = 0; #50;
        check("i2c scl pulled low", {31'd0, pad[36]}, 0, 0); check("i2c scl_i low", {31'd0, scl_i}, 0, 0);
        scl_t = 1; #50; check("i2c scl released high", {31'd0, scl_i}, 1, 0);

        // ---------------------------------------------------------------- SPI
        axi_write(12'h090, 32'h808); axi_write(12'h0A0, 32'h0300); axi_write(12'h0A4, 1);
        repeat (4) @(posedge clk); check("spi cs low", {31'd0, pad[31]}, 0, 0);
        edges28 = 0; spi_byte(8'hA5, rb); check("spi mode0 loopback", rb, 8'hA5, 0);
        check("spi 16 sck edges", edges28, 16, 0);
        axi_write(12'h0A0, 32'h0303); repeat (8) @(posedge clk); spi_byte(8'h3C, rb); check("spi mode3 loopback", rb, 8'h3C, 0);
        axi_write(12'h0A0, 32'h0301); repeat (8) @(posedge clk); spi_byte(8'h96, rb); check("spi mode1 loopback", rb, 8'h96, 0);
        axi_write(12'h0A4, 0); axi_write(12'h090, 0);

        // ---------------------------------------------------------------- Ethernet tap
        axi_write(12'h100, 1);
        axi_write(12'h104, 32'h0800); axi_write(12'h100, 2);       // capture first good IPv4 frame, rx
        axi_write(12'h084, 32'h800);                                // rx activity -> red LED (pad 43)
        build(48'hFFFFFFFFFFFF, 16'h0806, 46, 0); send_rx;          // 64 bytes with FCS
        read_check("rx frames after ARP", 12'h110, 1);
        axi_read(12'h108, r); check("capture still armed", r[1:0], 2'b10, 0);
        build(48'h000A35000122, 16'h0800, 100, 0); send_rx;         // 118 bytes
        build(48'h000A35000122, 16'h0800, 60, 1); send_rx;          // corrupted: 78 bytes
        read_check("rx frames", 12'h110, 3);
        read_check("rx bytes", 12'h114, 64 + 118 + 78);
        read_check("rx crc errors", 12'h118, 1);
        read_check("rx broadcast", 12'h11C, 1);
        read_check("rx arp", 12'h124, 1);
        read_check("rx ipv4 (good only)", 12'h128, 1);
        read_check("rx max len", 12'h130, 118);
        read_check("rx last len", 12'h134, 78);
        axi_read(12'h108, r); check("captured", r[1:0], 2'b01, 0); check("captured len", r[27:16], 118, 0);
        read_check("capture word0 (dst)", 12'h180, 32'h00350A00);
        read_check("capture word3 (type, payload)", 12'h18C, {8'h0A, 8'h03, 8'h00, 8'h08});
        check("rx activity lights red LED", {31'd0, pad[43]}, 0, 0);
        build(48'h01005E000001, 16'h86DD, 80, 0); send_tx;          // multicast IPv6 transmit, 98 bytes
        read_check("tx frames", 12'h140, 1);
        read_check("tx bytes", 12'h144, 98);
        read_check("tx crc errors", 12'h148, 0);
        read_check("tx multicast", 12'h150, 1);
        read_check("tx ipv6", 12'h15C, 1);
        axi_write(12'h100, 1); read_check("clear", 12'h110, 0);

        // ---------------------------------------------------------------- packet engine
        pval = 0; pmsk = 0;
        axi_write(12'h090, 0); axi_write(12'h054, 0); axi_write(12'h084, 0);
        axi_write(12'h32C, 1);
        axi_write(12'h300, 200);                                     // trigger width
        axi_write(12'h0C0, 32'h00100000);                            // trigger -> pad 20
        axi_write(12'h0CC, 32'h400);                                 // net PWM -> pad 42 (inverted)
        put(12, 8'h08); put(13, 8'h06); load_rule(0, 5'h09, 60, 0);  // rx ARP, log
        put(12, 8'h08); put(13, 8'h00); put(23, 17); put(36, 8'h10); put(37, 8'h92);
        put(42, "E"); put(43, "B"); put(44, "A"); put(45, "Z"); load_rule(1, 5'h1D, 60, 46);  // command rule
        put(12, 8'h08); put(13, 8'h00); put(23, 1); put(34, 8); load_rule(2, 5'h01, 60, 0);   // rx echo request
        put(12, 8'h08); put(13, 8'h00); put(23, 1); put(34, 0); load_rule(3, 5'h03, 60, 0);   // tx echo reply

        build(48'hFFFFFFFFFFFF, 16'h0806, 46, 0); send_rx;
        read_check("rule0 hits ARP", 12'h20C, 1); read_check("rule0 bytes", 12'h210, 64);
        read_check("rule1 ignores ARP", 12'h24C, 0);
        udp_cmd("EBAX", 32'h01400000, 0); send_rx; read_check("wrong magic ignored", 12'h24C, 0);
        udp_cmd("EBAZ", 32'h01400000, 1); send_rx; read_check("corrupted command ignored", 12'h24C, 0);
        read_check("no command yet", 12'h308, 0);
        check("trigger idle", {31'd0, pad[20] === 1'b0 || pad[20] === 1'bz}, 1, 0);
        axi_write(12'h0C0, 32'h00100000);
        udp_cmd("EBAZ", 32'h01400000, 0); send_rx;
        check("trigger pulse high", {31'd0, pad[20] === 1'b1}, 1, 0);
        repeat (250) @(posedge clk); check("trigger pulse ended", {31'd0, pad[20] === 1'b0}, 1, 0);
        read_check("command rule hit", 12'h24C, 1); read_check("tag", 12'h25C, 32'h01400000);
        read_check("net duty set by packet", 12'h304, 32'h400000); read_check("commands", 12'h308, 1);
        wait_windows(2);
        lows = 0; repeat (1 << WIN) begin @(posedge clk); if (pad[42] === 1'b0) lows = lows + 1; end
        check("net PWM on LED ~25%", lows, (1 << WIN) / 4, 2);

        axi_read(12'h340, r); check("log entries", r[7:0], 2, 0);
        axi_read(12'h344, r); duty = r;
        axi_read(12'h34C, r); check("log0 len/rx/rule0", r, 32'h00000040, 0);
        axi_write(12'h354, 1); repeat (4) @(posedge clk);
        axi_read(12'h34C, r); check("log1 rule1", r, 32'h00010040, 0);
        read_check("log1 tag", 12'h350, 32'h01400000);
        axi_read(12'h344, r); check("log times increase", {31'd0, r > duty}, 1, 0);
        axi_write(12'h354, 1); repeat (4) @(posedge clk); axi_read(12'h340, r); check("log drained", r[7:0], 0, 0);

        axi_write(12'h310, 32'h39);                                  // latency: start rule 2, stop rule 3
        build(48'h000A35000122, 16'h0800, 46, 0); frm[23] = 1; frm[34] = 8; refcs; send_rx;
        #5000;
        build(48'h002590E10119, 16'h0800, 46, 0); frm[23] = 1; frm[34] = 0; refcs; send_tx;
        read_check("latency samples", 12'h314, 1);
        axi_read(12'h318, r); check("latency cycles vs sim time", r, (t_txb - t_rxend) / 8, 20);
        read_check("min = last", 12'h31C, r); read_check("max = last", 12'h320, r);
        axi_write(12'h32C, 1); read_check("engine clear", 12'h24C, 0); read_check("latency cleared", 12'h314, 0);

        // ---------------------------------------------------------------- network node
        begin : node_tests
            integer f0, j, ok;
            axi_write(12'h300, 0); axi_write(12'h0C0, 0); axi_write(12'h0CC, 0);
            for (j = 0; j < 4; j = j + 1) axi_write(12'h200 + 12'h40 * j, 0);
            read_check("node CTRL reset", 12'h600, 0);
            read_check("node IP default", 12'h60C, NODE_IP);

            // node off: MAC frames pass straight through, nothing answers
            f0 = mon_n;
            build(48'h002590E10119, 16'h0800, 120, 0); send_tx; wait_frames(f0 + 1);
            check("passthrough frame intact", mon_ok[f0 % MAXF] && mon_len[f0 % MAXF] == flen - 4 &&
                  mb(f0, 0) == 8'h00 && mb(f0, 13) == 8'h00 && mb(f0, 100) == frm[100], 1, 0);
            arp_request(NODE_IP); send_rx; repeat (3000) @(posedge clk);
            check("node off: no reply", mon_n, f0 + 1, 0);

            axi_write(12'h600, 32'h7B);                       // enable, inject, ARP, ping, UDP echo, registers
            repeat (300) @(posedge clk);

            // ARP
            f0 = mon_n; arp_request(NODE_IP); send_rx; wait_frames(f0 + 1);
            check("ARP reply FCS / length 60", mon_ok[f0 % MAXF] && mon_len[f0 % MAXF] == 60, 1, 0);
            check("ARP reply to requester", {mw(f0, 0), m32(f0, 2)} == PEER_MAC && {mw(f0, 6), m32(f0, 8)} == NODE_MAC, 1, 0);
            check("ARP reply opcode 2", mw(f0, 20), 2, 0);
            check("ARP sender = node", {mw(f0, 22), m32(f0, 24)} == NODE_MAC && m32(f0, 28) == NODE_IP, 1, 0);
            check("ARP target = requester", {mw(f0, 32), m32(f0, 34)} == PEER_MAC && m32(f0, 38) == PEER_IP, 1, 0);
            f0 = mon_n; arp_request(LINUX_IP); send_rx; repeat (3000) @(posedge clk);
            check("ARP for Linux's IP ignored", mon_n, f0, 0);

            // ping
            f0 = mon_n; ping(NODE_MAC, NODE_IP, 56); send_rx; wait_frames(f0 + 1);
            check("ping reply FCS", mon_ok[f0 % MAXF], 1, 0);
            check("ping reply length", mon_len[f0 % MAXF], 98, 0);
            check("ping reply addresses", {mw(f0, 0), m32(f0, 2)} == PEER_MAC && m32(f0, 26) == NODE_IP && m32(f0, 30) == PEER_IP, 1, 0);
            check("ping reply type 0, id/seq kept", mb(f0, 34) == 0 && mw(f0, 38) == 1 && mw(f0, 40) == 16'h00A7, 1, 0);
            check("ping reply IP checksum", csum(f0, 14, 34), 16'hFFFF, 0);
            check("ping reply ICMP checksum", csum(f0, 34, 98), 16'hFFFF, 0);
            ok = 1; for (j = 42; j < 98; j = j + 1) if (mb(f0, j) != frm[j]) ok = 0;
            check("ping payload echoed", ok, 1, 0);
            f0 = mon_n; ping(LINUX_MAC, LINUX_IP, 32); send_rx; repeat (4000) @(posedge clk);
            check("ping to Linux ignored", mon_n, f0, 0);
            f0 = mon_n; ping(NODE_MAC, NODE_IP, 1400); send_rx; wait_frames(f0 + 1);
            check("1400-byte ping answered", mon_ok[f0 % MAXF] && mon_len[f0 % MAXF] == 1442 && csum(f0, 34, 1442) == 16'hFFFF, 1, 0);

            // UDP echo
            for (j = 0; j < 20; j = j + 1) frm[42 + j] = "0" + j;
            f0 = mon_n; udp(7, 20); send_rx; wait_frames(f0 + 1);
            check("UDP echo FCS / IP checksum", mon_ok[f0 % MAXF] && csum(f0, 14, 34) == 16'hFFFF, 1, 0);
            check("UDP echo ports swapped", mw(f0, 34) == 7 && mw(f0, 36) == 50000 && mw(f0, 38) == 28, 1, 0);
            ok = 1; for (j = 42; j < 62; j = j + 1) if (mb(f0, j) != frm[j]) ok = 0;
            check("UDP echo payload", ok, 1, 0);

            // register access over UDP: read ID, write scratch (refused), read CTRL
            put32(42, "EBRG"); put32(46, 32'hC0FFEE01);
            put32(50, 32'h01000000); put32(54, 0);
            put32(58, 32'h02000008); put32(62, 32'h12345678);
            put32(66, 32'h01000600); put32(70, 0);
            f0 = mon_n; udp(4243, 32); send_rx; wait_frames(f0 + 1);
            check("regs reply FCS / IP checksum", mon_ok[f0 % MAXF] && csum(f0, 14, 34) == 16'hFFFF, 1, 0);
            check("regs magic + sequence", m32(f0, 42) == "EBRR" && m32(f0, 46) == 32'hC0FFEE01, 1, 0);
            check("regs read ID", {mb(f0, 50), m32(f0, 54)} == {8'h81, 32'hEBA24203}, 1, 0);
            check("regs write refused", mb(f0, 58), 8'h42, 0);
            check("regs read CTRL", {mb(f0, 66), m32(f0, 70)} == {8'h81, 32'h0000007B}, 1, 0);
            read_check("scratch untouched", 12'h008, 32'hA5A55A5A);
            axi_write(12'h600, 32'h7F);                       // allow writes
            put32(42, "EBRG"); put32(46, 2); put32(50, 32'h02000008); put32(54, 32'h12345678);
            put32(58, 32'h01000008); put32(62, 0);
            f0 = mon_n; udp(4243, 24); send_rx; wait_frames(f0 + 1);
            check("regs write done", mb(f0, 50), 8'h82, 0);
            check("regs read back over UDP", m32(f0, 62), 32'h12345678, 0);
            read_check("scratch written over the network", 12'h008, 32'h12345678);

            // a MAC frame that starts while a reply is waiting: the reply goes after it
            f0 = mon_n; ping(NODE_MAC, NODE_IP, 32);
            fork
                send_rx;
                begin #2000; build(48'h002590E10119, 16'h0800, 300, 0); send_tx; end
            join
            wait_frames(f0 + 2);
            check("MAC first, intact", mon_ok[f0 % MAXF] && mon_len[f0 % MAXF] == 314 && mb(f0, 200) == frm[200], 1, 0);
            check("then the reply", mon_ok[(f0 + 1) % MAXF] && mb(f0 + 1, 34) == 0, 1, 0);
            check("inter-frame gap kept", {31'd0, mon_gap[(f0 + 1) % MAXF] >= 24}, 1, 0);

            // a MAC frame that starts while a reply is being sent: it is held in the FIFO
            f0 = mon_n; ping(NODE_MAC, NODE_IP, 1000); send_rx;
            build(48'h002590E10119, 16'h0800, 400, 0);
            wait (phy_en === 1'b1); repeat (200) @(posedge eth_tx_clk);
            send_tx; wait_frames(f0 + 2);
            check("reply first", mon_ok[f0 % MAXF] && mon_len[f0 % MAXF] == 1042, 1, 0);
            ok = 1; for (j = 0; j < 414; j = j + 1) if (mb(f0 + 1, j) != frm[j]) ok = 0;
            check("held MAC frame intact after it", mon_ok[(f0 + 1) % MAXF] && mon_len[(f0 + 1) % MAXF] == 414 && ok, 1, 0);
            check("inter-frame gap kept", {31'd0, mon_gap[(f0 + 1) % MAXF] >= 24}, 1, 0);

            f0 = mon_n; ping(NODE_MAC, NODE_IP, 32); send_rx; wait_frames(f0 + 1);
            axi_read(12'h630, r);
            $display("     request-to-reply latency of a 32-byte ping: %0d cycles (%0d ns)", r, r * 8);
            check("small ping answered within 2 us", {31'd0, r > 0 && r < 250}, 1, 0);

            // back-to-back MAC frames still pass after the FIFO drained
            f0 = mon_n; build(48'h002590E10119, 16'h0800, 80, 0); send_tx; send_tx; wait_frames(f0 + 2);
            check("back-to-back MAC frames", mon_ok[f0 % MAXF] && mon_ok[(f0 + 1) % MAXF], 1, 0);

            read_check("ARP count", 12'h614, 1);
            read_check("ping count", 12'h618, 5);
            read_check("UDP echo count", 12'h61C, 1);
            read_check("register packets", 12'h620, 2);
            read_check("operations", 12'h638, 5);
            read_check("injected frames", 12'h62C, 9);
            axi_read(12'h630, r); check("reply latency recorded", {31'd0, r > 0 && r < 2000}, 1, 0);
            $display("     latest request-to-reply latency: %0d cycles (%0d ns)", r, r * 8);
            axi_read(12'h140, r); check("tap counts injected frames", {31'd0, r >= 8}, 1, 0);

            // telemetry stream: the fabric sends registers on its own timer
            begin : stream_tests
                integer s0; reg [31:0] seq0; reg [63:0] t0, t1;
                axi_write(12'h648, 32'h0025); axi_write(12'h64C, 32'h90E10119);    // collector = PEER_MAC
                axi_write(12'h650, PEER_IP); axi_write(12'h654, 4245);
                axi_write(12'h680, 32'h000); axi_write(12'h684, 32'h008); axi_write(12'h688, 32'h600);
                axi_write(12'h644, 20000);                                         // every 160 us
                s0 = mon_n; axi_write(12'h640, 32'h00030001);                      // 3 registers, on
                wait_frames(s0 + 2);
                axi_write(12'h640, 32'h00030000);
                check("stream FCS / IP checksum", mon_ok[s0 % MAXF] && csum(s0, 14, 34) == 16'hFFFF, 1, 0);
                check("stream to the collector", {mw(s0, 0), m32(s0, 2)} == PEER_MAC && m32(s0, 30) == PEER_IP, 1, 0);
                check("stream UDP ports 4244 -> 4245", {mw(s0, 34), mw(s0, 36)}, {16'd4244, 16'd4245}, 0);
                check("stream UDP length", mw(s0, 38), 8 + 16 + 12, 0);
                check("stream magic", m32(s0, 42), "EBTS", 0);
                check("stream values: ID, scratch, node CTRL", m32(s0, 58) == 32'hEBA24203 && m32(s0, 62) == 32'h12345678 &&
                      m32(s0, 66) == 32'h7F, 1, 0);
                seq0 = m32(s0, 46);
                check("stream sequence increments", m32(s0 + 1, 46), seq0 + 1, 0);
                t0 = {m32(s0, 50), m32(s0, 54)}; t1 = {m32(s0 + 1, 50), m32(s0 + 1, 54)};
                check("stream timestamp spacing ~= period (cycles)", t1 - t0, 20000, 200);
                repeat (500) @(posedge clk);                                        // last frame's gap completes first
                axi_read(12'h658, r); check("stream sent counter", {31'd0, r >= 2}, 1, 0);
                // a keepalive to the stream port is accepted silently
                axi_read(12'h628, r); seq0 = r;
                for (j = 42; j < 46; j = j + 1) frm[j] = 0;
                f0 = mon_n; udp(4244, 4); send_rx; repeat (3000) @(posedge clk);
                check("keepalive: no reply", mon_n, f0, 0);
                read_check("keepalive: not counted as bad", 12'h628, seq0);
            end
            // switching off returns to the straight path
            axi_write(12'h600, 0); repeat (300) @(posedge clk);
            f0 = mon_n; ping(NODE_MAC, NODE_IP, 32); send_rx; repeat (4000) @(posedge clk);
            check("node off again: silent", mon_n, f0, 0);
            build(48'h002590E10119, 16'h0800, 60, 0); send_tx; wait_frames(f0 + 1);
            check("passthrough after disable", mon_ok[f0 % MAXF], 1, 0);
        end

        if (errors == 0) $display("ALL TESTS PASSED"); else $display("%0d TEST(S) FAILED", errors);
        $finish;
    end
endmodule
