// A network node made of logic: the fabric gets its own MAC and IPv4 address and answers
// ARP, ping (ICMP echo), UDP echo (port 7) and a UDP register-access protocol by itself,
// next to (and independent of) Linux on the same cable.
//
// Receive: frames come from the tap's decoded byte stream (125 MHz domain); every frame is
// written into a 2 KiB buffer and its first 50 bytes into registers.
// Transmit: a reply is built in a 2 KiB buffer, then merged into the MII stream from the PS
// MAC in the 25 MHz transmit-clock domain. The MAC's own frames are never dropped or cut:
// while a reply is being sent they wait in a 4096-nibble FIFO, and long idle stretches are
// squeezed out until the delay is gone. With injection disabled the MAC drives the PHY
// directly through two registers (80 ns of extra delay, invisible to the PHY).
//
// Registers (byte offsets in the PL window):
//   0x600 CTRL     rw  bit0 enable, bit1 transmit injection, bit2 allow register writes,
//                      bit3 ARP, bit4 ping, bit5 UDP echo, bit6 UDP registers    (reset: 0)
//   0x604 MAC_HI   rw  first two MAC bytes in [15:0]       (reset 02:eb:a2:42:03:01)
//   0x608 MAC_LO   rw  last four MAC bytes
//   0x60C IP       rw  a.b.c.d with a in [31:24]            (reset 10.42.0.21)
//   0x610 PORT     rw  UDP port of the register protocol   (reset 4243)
//   0x614 ARP, 0x618 PING, 0x61C UDP_ECHO, 0x620 REG_PACKETS   replies sent
//   0x624 DROP_BUSY  requests that arrived while a reply was still being sent
//   0x628 DROP_BAD   frames for us that could not be answered (too long, bad request)
//   0x62C TX_FRAMES  frames injected   0x630 LAST_LAT / 0x634 MAX_LAT: end of request to
//                    start of reply, in 8 ns cycles   0x638 OPS register operations done
//   0x63C CLEAR    w   bit0 clears the counters
//   Telemetry stream (packets the fabric originates on its own timer):
//   0x640 S_CTRL   rw  bit0 enable, [20:16] number of registers N (1..16)
//   0x644 S_PERIOD rw  interval in 8 ns cycles (reset 125000 = 1 ms, minimum 1250)
//   0x648 S_MAC_HI / 0x64C S_MAC_LO / 0x650 S_IP / 0x654 S_PORT   collector (UDP, from port 4244)
//   0x658 S_SENT ro    0x65C S_SKIPPED ro (intervals that passed while the builder was busy)
//   0x680+4*i S_ADDR rw  i = 0..15: PL byte address of register i (reset 0x00C, 0x110, 0x140, 0x630)
//   Stream payload: "EBTS", 32-bit sequence, 64-bit timestamp (8 ns cycles, taken when the packet is
//   built), then N 32-bit register values, all big-endian. UDP to port 4244 of the node is accepted
//   silently (a collector can send keepalives through its firewall that way).
//
// Register protocol (UDP, big-endian): "EBRG", 4-byte sequence, then up to 32 operations of
// 8 bytes: opcode (1 read, 2 write), 0, 12-bit byte address in the PL window, 4 data bytes.
// The reply is "EBRR", the same sequence and the operations with opcode | 0x80 when done,
// | 0x40 when refused (writes not allowed, unknown opcode), and the data read or written.
module ebaz_netnode (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        rx_bs,
    input  wire [7:0]  rx_bd,
    input  wire [11:0] rx_bi,
    input  wire        rx_fe,
    input  wire        rx_ok,
    input  wire [11:0] rx_len,
    input  wire        wr,
    input  wire [9:0]  wa,
    input  wire [31:0] wd,
    input  wire [9:0]  ra,
    output reg  [31:0] rd,                  // valid two cycles after ra
    output reg         m_req,               // register-bus master (held until m_ack)
    output reg         m_we,
    output reg  [9:0]  m_addr,
    output reg  [31:0] m_wdata,
    input  wire        m_ack,
    input  wire [31:0] m_rdata,
    input  wire        txc,
    input  wire        gem_tx_en,
    input  wire [3:0]  gem_txd,
    output reg         phy_tx_en,
    output reg  [3:0]  phy_txd
);
    localparam C_EN = 0, C_INJ = 1, C_WR = 2, C_ARP = 3, C_PING = 4, C_UECHO = 5, C_REGS = 6;
    localparam K_ARP = 3'd1, K_PING = 3'd2, K_UECHO = 3'd3, K_REGS = 3'd4, K_STREAM = 3'd5;

    reg [31:0] now = 32'd0;
    always @(posedge clk) now <= now + 32'd1;
    reg [63:0] now64 = 64'd0;
    always @(posedge clk) now64 <= now64 + 64'd1;

    // telemetry stream configuration
    reg        s_en = 1'b0, s_due = 1'b0;
    reg [4:0]  s_cnt = 5'd4;
    reg [31:0] s_period = 32'd125000, s_tmr = 32'd0, s_seq = 32'd0, n_stream, n_skip;
    reg [47:0] s_mac = 48'd0;
    reg [31:0] s_ip = 32'h0A2A000A;
    reg [15:0] s_port = 16'd4245;
    reg [11:0] s_tab [0:15];
    reg [63:0] ts;
    integer si;
    initial begin
        for (si = 0; si < 16; si = si + 1) s_tab[si] = 12'h000;
        s_tab[0] = 12'h00C; s_tab[1] = 12'h110; s_tab[2] = 12'h140; s_tab[3] = 12'h630;
    end
    wire s_fire = s_en && s_tmr == 32'd0;

    // ---------------------------------------------------------------- configuration and counters
    reg [6:0]  ctrl;
    reg [47:0] mac;
    reg [31:0] ip;
    reg [15:0] rport;
    reg [31:0] n_arp, n_ping, n_uecho, n_regs, n_busy, n_bad, n_tx, lat_last, lat_max, n_ops;
    wire clear = wr && wa == 10'h18F && wd[0];

    // ---------------------------------------------------------------- receive buffer and header
    (* ram_style = "block" *) reg [7:0] rxm [0:2047];
    reg [10:0] rr_a;
    reg [7:0]  rx_q;
    reg [7:0]  h [0:49];
    always @(posedge clk) begin
        if (rx_bs && !rx_bi[11]) rxm[rx_bi[10:0]] <= rx_bd;
        rx_q <= rxm[rr_a];
        if (rx_bs && rx_bi < 12'd50) h[rx_bi[5:0]] <= rx_bd;
    end

    wire [47:0] dmac   = {h[0], h[1], h[2], h[3], h[4], h[5]};
    wire [47:0] smac   = {h[6], h[7], h[8], h[9], h[10], h[11]};
    wire [15:0] etype  = {h[12], h[13]};
    wire [15:0] totlen = {h[16], h[17]};
    wire [15:0] udplen = {h[38], h[39]};
    wire [11:0] flen   = rx_len - 12'd4;
    // The header is stable for > 1 us after a frame ends, so the decision is pipelined over two
    // cycles: stage 1 registers every comparison, stage 2 (two cycles after the frame end) acts.
    reg arp_req, ip_us, len_ok, ping, udp, uecho, uregs, regs_ok;
    reg fe1 = 1'b0, fe2 = 1'b0;
    always @(posedge clk) begin
        arp_req <= etype == 16'h0806 && {h[14], h[15]} == 16'h0001 && {h[16], h[17]} == 16'h0800 &&
                   h[18] == 8'd6 && h[19] == 8'd4 && {h[20], h[21]} == 16'h0001 && {h[38], h[39], h[40], h[41]} == ip;
        ip_us   <= etype == 16'h0800 && h[14] == 8'h45 && {h[30], h[31], h[32], h[33]} == ip && dmac == mac &&
                   ({h[20], h[21]} & 16'h3FFF) == 16'd0;
        len_ok  <= totlen >= 16'd28 && totlen <= 16'd1500 && ({4'd0, flen} >= totlen + 16'd14);
        ping    <= h[23] == 8'd1 && h[34] == 8'd8 && h[35] == 8'd0;
        udp     <= h[23] == 8'd17;
        uecho   <= {h[36], h[37]} == 16'd7;
        uregs   <= {h[36], h[37]} == rport;
        regs_ok <= {h[42], h[43], h[44], h[45]} == "EBRG" && udplen >= 16'd16 && udplen <= 16'd272 &&
                   udplen[2:0] == 3'd0 && udplen + 16'd20 <= totlen;
        fe1 <= rx_fe && rx_ok;
        fe2 <= fe1;
    end
    wire acc_evt    = fe2;                   // a good frame ended two cycles ago; its header is still in h
    wire want_arp   = ctrl[C_ARP] && arp_req;
    wire want_ping  = ctrl[C_PING] && ip_us && ping && len_ok;
    wire want_uecho = ctrl[C_UECHO] && ip_us && udp && uecho && len_ok;
    wire want_regs  = ctrl[C_REGS] && ip_us && udp && uregs && len_ok && regs_ok;
    wire want       = want_arp || want_ping || want_uecho || want_regs;
    wire for_us     = arp_req || ip_us;
    wire keepalive  = ip_us && udp && {h[36], h[37]} == 16'd4244;

    // ---------------------------------------------------------------- reply builder
    localparam S_IDLE = 4'd0, S_CSUM = 4'd1, S_HDR = 4'd2, S_COPY = 4'd3, S_OPRD = 4'd4,
               S_OPBUS = 4'd5, S_OPWR = 4'd6, S_SEND = 4'd7, S_WAIT = 4'd8, S_SRD = 4'd9, S_SWR = 4'd10;
    (* mark_debug = "true" *) reg [3:0] st;
    reg [2:0]  kind;
    reg [47:0] pmac;
    reg [31:0] pip, seq, t_acc, res;
    reg [7:0]  tos, proto, status;
    reg [15:0] tlen, ipid, flags, icsum, sport, dport, ulen, ipcsum, icnew;
    reg [10:0] olen, hlen, bi;
    reg [19:0] sum;
    reg [3:0]  k;
    reg [5:0]  nops, op;
    reg [7:0]  opb [0:7];
    reg [3:0]  ob;
    reg        rd_v = 1'b0;
    reg [10:0] rd_i;
    reg [7:0]  tmo;
    reg        req_tog = 1'b0;
    reg [10:0] tx_len = 11'd0;

    // checksum words of the reply's IPv4 header (checksum field itself = 0)
    reg [15:0] w;
    always @* begin
        case (k)
            4'd0: w = {8'h45, tos};   4'd1: w = tlen;      4'd2: w = ipid;      4'd3: w = flags;
            4'd4: w = {8'd64, proto}; 4'd5: w = 16'd0;     4'd6: w = ip[31:16]; 4'd7: w = ip[15:0];
            4'd8: w = pip[31:16];     default: w = pip[15:0];
        endcase
    end
    wire [16:0] fold1 = {1'b0, sum[15:0]} + {13'd0, sum[19:16]};
    wire [15:0] fold2 = fold1[15:0] + {15'd0, fold1[16]};
    // ICMP type 8 -> 0 changes one checksummed word: HC' = ~(~HC + ~0x0800) (RFC 1624)
    wire [16:0] ic1 = {1'b0, ~icsum} + 17'h0F7FF;
    wire [16:0] ic2 = {1'b0, ic1[15:0]} + {16'd0, ic1[16]};
    wire [15:0] ic3 = ic2[15:0] + {15'd0, ic2[16]};

    // header byte bi of the reply
    reg [7:0] hb;
    always @* begin
        hb = 8'd0;
        case (bi[5:0])
            6'd0: hb = pmac[47:40]; 6'd1: hb = pmac[39:32]; 6'd2: hb = pmac[31:24];
            6'd3: hb = pmac[23:16]; 6'd4: hb = pmac[15:8];  6'd5: hb = pmac[7:0];
            6'd6: hb = mac[47:40];  6'd7: hb = mac[39:32];  6'd8: hb = mac[31:24];
            6'd9: hb = mac[23:16];  6'd10: hb = mac[15:8];  6'd11: hb = mac[7:0];
            6'd12: hb = 8'h08;      6'd13: hb = (kind == K_ARP) ? 8'h06 : 8'h00;
            default: ;
        endcase
        if (kind == K_ARP) begin
            case (bi[5:0])
                6'd15: hb = 8'h01; 6'd16: hb = 8'h08; 6'd18: hb = 8'h06; 6'd19: hb = 8'h04; 6'd21: hb = 8'h02;
                6'd22: hb = mac[47:40]; 6'd23: hb = mac[39:32]; 6'd24: hb = mac[31:24];
                6'd25: hb = mac[23:16]; 6'd26: hb = mac[15:8];  6'd27: hb = mac[7:0];
                6'd28: hb = ip[31:24];  6'd29: hb = ip[23:16];  6'd30: hb = ip[15:8];   6'd31: hb = ip[7:0];
                6'd32: hb = pmac[47:40]; 6'd33: hb = pmac[39:32]; 6'd34: hb = pmac[31:24];
                6'd35: hb = pmac[23:16]; 6'd36: hb = pmac[15:8];  6'd37: hb = pmac[7:0];
                6'd38: hb = pip[31:24]; 6'd39: hb = pip[23:16]; 6'd40: hb = pip[15:8];  6'd41: hb = pip[7:0];
                default: ;
            endcase
        end else begin
            case (bi[5:0])
                6'd14: hb = 8'h45;        6'd15: hb = tos;
                6'd16: hb = tlen[15:8];   6'd17: hb = tlen[7:0];
                6'd18: hb = ipid[15:8];   6'd19: hb = ipid[7:0];
                6'd20: hb = flags[15:8];  6'd21: hb = flags[7:0];
                6'd22: hb = 8'd64;        6'd23: hb = proto;
                6'd24: hb = ipcsum[15:8]; 6'd25: hb = ipcsum[7:0];
                6'd26: hb = ip[31:24];    6'd27: hb = ip[23:16];  6'd28: hb = ip[15:8];  6'd29: hb = ip[7:0];
                6'd30: hb = pip[31:24];   6'd31: hb = pip[23:16]; 6'd32: hb = pip[15:8]; 6'd33: hb = pip[7:0];
                default: ;
            endcase
            if (kind == K_PING) begin
                if (bi[5:0] == 6'd36) hb = icnew[15:8];
                if (bi[5:0] == 6'd37) hb = icnew[7:0];
            end else begin
                case (bi[5:0])
                    6'd34: hb = dport[15:8]; 6'd35: hb = dport[7:0];
                    6'd36: hb = sport[15:8]; 6'd37: hb = sport[7:0];
                    6'd38: hb = ulen[15:8];  6'd39: hb = ulen[7:0];
                    6'd42: hb = "E"; 6'd43: hb = "B";
                    6'd44: hb = (kind == K_STREAM) ? "T" : "R"; 6'd45: hb = (kind == K_STREAM) ? "S" : "R";
                    6'd46: hb = seq[31:24]; 6'd47: hb = seq[23:16]; 6'd48: hb = seq[15:8]; 6'd49: hb = seq[7:0];
                    6'd50: hb = ts[63:56]; 6'd51: hb = ts[55:48]; 6'd52: hb = ts[47:40]; 6'd53: hb = ts[39:32];
                    6'd54: hb = ts[31:24]; 6'd55: hb = ts[23:16]; 6'd56: hb = ts[15:8];  6'd57: hb = ts[7:0];
                    default: ;
                endcase
            end
        end
    end

    // reply byte ob of operation op
    reg [7:0] orb;
    always @* begin
        case (ob[2:0])
            3'd0: orb = status;      3'd1: orb = opb[1];      3'd2: orb = opb[2];     3'd3: orb = opb[3];
            3'd4: orb = res[31:24];  3'd5: orb = res[23:16];  3'd6: orb = res[15:8];  default: orb = res[7:0];
        endcase
    end
    wire [10:0] op_base = 11'd50 + {2'd0, op, 3'd0};

    // transmit buffer write port
    (* ram_style = "block" *) reg [7:0] txm [0:2047];
    wire [7:0]  srb   = (ob[1:0] == 2'd0) ? res[31:24] : (ob[1:0] == 2'd1) ? res[23:16] : (ob[1:0] == 2'd2) ? res[15:8] : res[7:0];
    wire        tw_en = (st == S_HDR) || (st == S_OPWR) || (st == S_SWR) || (st == S_COPY && rd_v);
    wire [10:0] tw_a  = (st == S_COPY) ? rd_i : (st == S_OPWR) ? op_base + {7'd0, ob} :
                        (st == S_SWR) ? 11'd58 + {3'd0, op, 2'b00} + {7'd0, ob} : bi;
    wire [7:0]  tw_d  = (st == S_COPY) ? rx_q : (st == S_OPWR) ? orb : (st == S_SWR) ? srb : hb;
    // One register stage before the buffer: this write was the design's critical path. The transmit
    // side only reads the buffer after a clock-domain handshake that starts later, so it is safe.
    reg         tw_en_r = 1'b0;
    reg [10:0]  tw_a_r;
    reg [7:0]   tw_d_r;
    always @(posedge clk) begin
        tw_en_r <= tw_en; tw_a_r <= tw_a; tw_d_r <= tw_d;
        if (tw_en_r) txm[tw_a_r] <= tw_d_r;
    end

    // clock-domain crossing from the transmit side
    reg t_ack = 1'b0, t_start = 1'b0;
    (* ASYNC_REG = "TRUE" *) reg [1:0] ack_s = 2'b00;
    (* ASYNC_REG = "TRUE" *) reg [1:0] start_s = 2'b00;
    reg start_prev = 1'b0;
    always @(posedge clk) begin ack_s <= {ack_s[0], t_ack}; start_s <= {start_s[0], t_start}; start_prev <= start_s[1]; end
    wire started = start_s[1] != start_prev;

    always @(posedge clk) begin
        if (!rst_n) begin
            ctrl <= 7'd0; mac <= 48'h02EBA2420301; ip <= 32'h0A2A0015; rport <= 16'd4243;
            st <= S_IDLE; m_req <= 1'b0;
        end else begin
            if (wr && wa == 10'h180) ctrl <= wd[6:0];
            if (wr && wa == 10'h181) mac[47:32] <= wd[15:0];
            if (wr && wa == 10'h182) mac[31:0] <= wd;
            if (wr && wa == 10'h183) ip <= wd;
            if (wr && wa == 10'h184) rport <= wd[15:0];
            if (wr && wa == 10'h190) begin
                s_en <= wd[0]; s_cnt <= (wd[20:16] == 5'd0) ? 5'd1 : (wd[20:16] > 5'd16) ? 5'd16 : wd[20:16];
            end
            if (wr && wa == 10'h191) s_period <= (wd < 32'd1250) ? 32'd1250 : wd;
            if (wr && wa == 10'h192) s_mac[47:32] <= wd[15:0];
            if (wr && wa == 10'h193) s_mac[31:0] <= wd;
            if (wr && wa == 10'h194) s_ip <= wd;
            if (wr && wa == 10'h195) s_port <= wd[15:0];
            if (wr && wa[9:4] == 6'h1A) s_tab[wa[3:0]] <= wd[11:0];
            if (!s_en) begin s_tmr <= s_period; s_due <= 1'b0; end
            else if (s_tmr == 32'd0) begin s_tmr <= s_period - 32'd1; s_due <= 1'b1; end   // period cycles apart
            else s_tmr <= s_tmr - 32'd1;

            case (st)
                S_IDLE: if (acc_evt && ctrl[C_EN] && ctrl[C_INJ] && want) begin
                    kind  <= want_arp ? K_ARP : want_ping ? K_PING : want_uecho ? K_UECHO : K_REGS;
                    pmac  <= smac;
                    pip   <= want_arp ? {h[28], h[29], h[30], h[31]} : {h[26], h[27], h[28], h[29]};
                    tos   <= h[15];  proto <= h[23];
                    ipid  <= {h[18], h[19]}; flags <= {h[20], h[21]}; icsum <= {h[36], h[37]};
                    sport <= {h[34], h[35]}; dport <= {h[36], h[37]};
                    seq   <= {h[46], h[47], h[48], h[49]};
                    ulen  <= udplen;
                    nops  <= udplen[8:3] - 6'd2;
                    tlen  <= want_regs ? udplen + 16'd20 : totlen;
                    olen  <= want_arp ? 11'd42 : want_regs ? udplen[10:0] + 11'd34 : totlen[10:0] + 11'd14;
                    hlen  <= want_arp ? 11'd42 : want_ping ? 11'd38 : want_regs ? 11'd50 : 11'd42;
                    t_acc <= now; sum <= 20'd0; k <= 4'd0; bi <= 11'd0;
                    st    <= want_arp ? S_HDR : S_CSUM;
                end else if (s_due && ctrl[C_EN] && ctrl[C_INJ]) begin
                    kind  <= K_STREAM; s_due <= 1'b0;
                    pmac  <= s_mac; pip <= s_ip; tos <= 8'd0; proto <= 8'd17;
                    ipid  <= s_seq[15:0]; flags <= 16'h4000;
                    dport <= 16'd4244; sport <= s_port;
                    seq   <= s_seq; s_seq <= s_seq + 32'd1; ts <= now64;
                    ulen  <= 16'd24 + {9'd0, s_cnt, 2'b00};
                    tlen  <= 16'd44 + {9'd0, s_cnt, 2'b00};
                    olen  <= 11'd58 + {4'd0, s_cnt, 2'b00};
                    hlen  <= 11'd58; nops <= {1'b0, s_cnt};
                    t_acc <= now; sum <= 20'd0; k <= 4'd0; bi <= 11'd0;
                    st    <= S_CSUM;
                end
                S_CSUM: begin
                    sum <= sum + {4'd0, w};
                    k <= k + 4'd1;
                    if (k == 4'd10) begin
                        sum <= sum; ipcsum <= ~fold2; icnew <= ~ic3; st <= S_HDR;
                    end
                end
                S_HDR: begin
                    bi <= bi + 11'd1;
                    if (bi == hlen - 11'd1) begin
                        rr_a <= hlen; rd_v <= 1'b0; op <= 6'd0; ob <= 4'd0;
                        st <= (kind == K_ARP) ? S_SEND : (kind == K_REGS) ? (nops == 0 ? S_SEND : S_OPRD) :
                              (kind == K_STREAM) ? S_SRD : S_COPY;
                        tmo <= 8'd0;
                        if (kind == K_REGS) rr_a <= 11'd50;
                    end
                end
                S_COPY: begin
                    if (rr_a < olen) begin rd_i <= rr_a; rd_v <= 1'b1; rr_a <= rr_a + 11'd1; end
                    else begin rd_v <= 1'b0; if (!rd_v) st <= S_SEND; end
                end
                S_OPRD: begin                               // read the 8 request bytes of operation op
                    if (ob < 4'd8) begin rr_a <= rr_a + 11'd1; ob <= ob + 4'd1; end
                    if (ob != 4'd0) opb[ob - 4'd1] <= rx_q;
                    if (ob == 4'd8) begin ob <= 4'd0; tmo <= 8'd0; st <= S_OPBUS; end
                end
                S_OPBUS: begin
                    res <= {opb[4], opb[5], opb[6], opb[7]};
                    if (opb[0] == 8'd1 || (opb[0] == 8'd2 && ctrl[C_WR])) begin
                        if (!m_req && tmo == 8'd0) begin
                            m_req <= 1'b1; m_we <= (opb[0] == 8'd2); m_addr <= {opb[2][3:0], opb[3][7:2]};
                            m_wdata <= {opb[4], opb[5], opb[6], opb[7]};
                        end
                        tmo <= tmo + 8'd1;
                        if (m_ack) begin
                            m_req <= 1'b0; status <= opb[0] | 8'h80; st <= S_OPWR;
                            if (opb[0] == 8'd1) res <= m_rdata;
                        end else if (tmo == 8'd255) begin
                            m_req <= 1'b0; status <= opb[0] | 8'h40; st <= S_OPWR;
                        end
                    end else begin
                        status <= opb[0] | 8'h40; st <= S_OPWR;
                    end
                end
                S_OPWR: begin
                    ob <= ob + 4'd1;
                    if (ob == 4'd7) begin
                        ob <= 4'd0; op <= op + 6'd1;
                        if (op + 6'd1 == nops) st <= S_SEND;
                        else begin rr_a <= op_base + 11'd8; st <= S_OPRD; end
                    end
                end
                S_SRD: begin                                // read stream register op over the bus
                    if (!m_req && tmo == 8'd0) begin m_req <= 1'b1; m_we <= 1'b0; m_addr <= s_tab[op[3:0]][11:2]; end
                    tmo <= tmo + 8'd1;
                    if (m_ack) begin m_req <= 1'b0; res <= m_rdata; st <= S_SWR; end
                    else if (tmo == 8'd255) begin m_req <= 1'b0; res <= 32'hDEADDEAD; st <= S_SWR; end
                end
                S_SWR: begin                                // its 4 bytes into the packet
                    ob <= ob + 4'd1;
                    if (ob == 4'd3) begin
                        ob <= 4'd0; tmo <= 8'd0; op <= op + 6'd1;
                        st <= (op + 6'd1 == nops) ? S_SEND : S_SRD;
                    end
                end
                S_SEND: begin tx_len <= olen; req_tog <= !req_tog; st <= S_WAIT; end
                S_WAIT: if (ack_s[1] == req_tog || !ctrl[C_INJ]) st <= S_IDLE;
                default: st <= S_IDLE;
            endcase
        end
    end

    // counters
    always @(posedge clk) begin
        if (!rst_n || clear) begin
            n_arp <= 0; n_ping <= 0; n_uecho <= 0; n_regs <= 0; n_busy <= 0; n_bad <= 0; n_tx <= 0;
            lat_last <= 0; lat_max <= 0; n_ops <= 0; n_stream <= 0; n_skip <= 0;
        end else begin
            if (acc_evt && ctrl[C_EN] && for_us) begin
                if (!want && !keepalive) n_bad <= n_bad + 1;
                else if (st != S_IDLE || !ctrl[C_INJ]) n_busy <= n_busy + 1;
            end
            if (st == S_WAIT && ack_s[1] == req_tog) begin
                n_tx <= n_tx + 1;
                case (kind)
                    K_ARP: n_arp <= n_arp + 1;     K_PING: n_ping <= n_ping + 1;
                    K_UECHO: n_uecho <= n_uecho + 1; K_STREAM: n_stream <= n_stream + 1; default: n_regs <= n_regs + 1;
                endcase
            end
            if (started) begin
                lat_last <= now - t_acc;
                if (now - t_acc > lat_max) lat_max <= now - t_acc;
            end
            if (st == S_OPWR && ob == 4'd7) n_ops <= n_ops + 1;
            if (s_fire && s_due) n_skip <= n_skip + 1;
        end
    end

    // readback, two stages
    reg [31:0] sel;
    always @(posedge clk) begin
        case (ra)
            10'h180: sel <= {25'd0, ctrl};
            10'h181: sel <= {16'd0, mac[47:32]};
            10'h182: sel <= mac[31:0];
            10'h183: sel <= ip;
            10'h184: sel <= {16'd0, rport};
            10'h185: sel <= n_arp;   10'h186: sel <= n_ping; 10'h187: sel <= n_uecho; 10'h188: sel <= n_regs;
            10'h189: sel <= n_busy;  10'h18A: sel <= n_bad;  10'h18B: sel <= n_tx;
            10'h18C: sel <= lat_last; 10'h18D: sel <= lat_max; 10'h18E: sel <= n_ops;
            10'h190: sel <= {11'd0, s_cnt, 15'd0, s_en};
            10'h191: sel <= s_period;
            10'h192: sel <= {16'd0, s_mac[47:32]};
            10'h193: sel <= s_mac[31:0];
            10'h194: sel <= s_ip;
            10'h195: sel <= {16'd0, s_port};
            10'h196: sel <= n_stream; 10'h197: sel <= n_skip;
            default: sel <= (ra[9:4] == 6'h1A) ? {20'd0, s_tab[ra[3:0]]} : 32'd0;
        endcase
        rd <= sel;
    end

    // ================================================================ transmit clock domain
    (* ASYNC_REG = "TRUE" *) reg [1:0] t_rst = 2'b00;
    (* ASYNC_REG = "TRUE" *) reg [1:0] t_inj = 2'b00;
    (* ASYNC_REG = "TRUE" *) reg [1:0] t_req = 2'b00;
    always @(posedge txc) begin t_rst <= {t_rst[0], rst_n}; t_inj <= {t_inj[0], ctrl[C_INJ]}; t_req <= {t_req[0], req_tog}; end
    wire t_ok = t_rst[1];

    reg        g_en = 1'b0;
    reg [3:0]  g_d = 4'd0;
    reg        mode = 1'b0;                  // 0: MAC straight through, 1: through the FIFO
    (* ram_style = "block" *) reg [4:0] fm [0:4095];
    reg [12:0] wp = 13'd0, rp = 13'd0;
    wire [12:0] fcnt = wp - rp;
    reg [4:0]  q = 5'd0;
    reg        qv = 1'b0;
    reg [4:0]  widle = 5'd0, oidle = 5'd0, gidle = 5'd0;
    reg        inj = 1'b0;
    reg [12:0] c = 13'd0;
    reg [10:0] len_t = 11'd0;
    reg [31:0] crc = 32'd0;
    reg [7:0]  tq = 8'd0;

    wire [10:0] nbytes   = (len_t < 11'd60) ? 11'd60 : len_t;
    wire [12:0] data_end = 13'd16 + {1'b0, nbytes, 1'b0};
    wire [12:0] fcs_end  = data_end + 13'd8;
    wire [12:0] ifg_end  = fcs_end + 13'd24;
    wire [12:0] n        = c - 13'd16;
    wire [7:0]  dbyte    = (n[12:1] < {1'b0, len_t}) ? tq : 8'd0;
    wire [3:0]  dnib     = n[0] ? dbyte[7:4] : dbyte[3:0];
    wire [12:0] nxt      = c - 13'd15;      // nibble index of the next cycle
    wire [10:0] t_ra     = (inj && c >= 13'd15 && c < data_end) ? nxt[11:1] : 11'd0;
    wire [2:0]  fk       = c[2:0] - data_end[2:0];
    wire [31:0] fcs      = ~crc;
    always @(posedge txc) tq <= txm[t_ra];

    function [31:0] crc4(input [31:0] cur, input [3:0] nib);
        integer j;
        reg [31:0] v;
        begin
            v = cur;
            for (j = 0; j < 4; j = j + 1) v = (v[0] ^ nib[j]) ? ((v >> 1) ^ 32'hEDB88320) : (v >> 1);
            crc4 = v;
        end
    endfunction

    reg       o_en;
    reg [3:0] o_d;
    always @* begin
        o_en = 1'b0; o_d = 4'd0;
        if (!mode) begin o_en = g_en; o_d = g_d; end
        else if (inj) begin
            if (c < 13'd15)          begin o_en = 1'b1; o_d = 4'h5; end
            else if (c == 13'd15)    begin o_en = 1'b1; o_d = 4'hD; end
            else if (c < data_end)   begin o_en = 1'b1; o_d = dnib; end
            else if (c < fcs_end)    begin o_en = 1'b1; o_d = fcs[4 * fk +: 4]; end
        end else if (qv) begin o_en = q[4]; o_d = q[3:0]; end
    end
    wire consume = mode && !inj && qv;
    wire go = mode && t_inj[1] && !inj && (t_req[1] != t_ack) && oidle >= 5'd24 && (!qv || !q[4]) && fcnt < 13'd256;
    initial begin phy_tx_en = 1'b0; phy_txd = 4'd0; end

    always @(posedge txc) begin
        g_en <= gem_tx_en; g_d <= gem_txd;
        phy_tx_en <= o_en; phy_txd <= o_d;
        oidle <= o_en ? 5'd0 : (oidle < 5'd24 ? oidle + 5'd1 : oidle);
        gidle <= g_en ? 5'd0 : (gidle < 5'd24 ? gidle + 5'd1 : gidle);
        if (!t_ok) begin
            mode <= 1'b0; wp <= 13'd0; rp <= 13'd0; qv <= 1'b0; widle <= 5'd0; inj <= 1'b0;
            t_ack <= t_req[1];
        end else begin
            // MAC samples into the FIFO; idle beyond one inter-frame gap is dropped to catch up
            if (mode && (g_en || widle < 5'd24) && fcnt < 13'd4090) begin
                fm[wp[11:0]] <= {g_en, g_d}; wp <= wp + 13'd1;
                widle <= g_en ? 5'd0 : widle + 5'd1;
            end
            if (fcnt != 13'd0 && (!qv || consume)) begin q <= fm[rp[11:0]]; rp <= rp + 13'd1; qv <= 1'b1; end
            else if (consume) qv <= 1'b0;

            // switch paths only when everything is quiet
            if (!inj && gidle >= 5'd24 && oidle >= 5'd24 && fcnt == 13'd0 && !qv) begin
                mode <= t_inj[1];
                if (!t_inj[1]) t_ack <= t_req[1];          // nothing will be sent: release the builder
            end

            if (go) begin
                inj <= 1'b1; c <= 13'd0; len_t <= tx_len; crc <= 32'hFFFFFFFF; t_start <= !t_start;
            end else if (inj) begin
                c <= c + 13'd1;
                if (c >= 13'd16 && c < data_end) crc <= crc4(crc, dnib);
                if (c == ifg_end - 13'd1) begin inj <= 1'b0; t_ack <= t_req[1]; end
            end
        end
    end
endmodule
