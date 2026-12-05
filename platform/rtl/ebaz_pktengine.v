// Packet engine on top of the MII tap: acts on frames in hardware, without the CPU.
//
// Four match rules. Each compares the first 64 bytes of every frame of one direction against a
// value/mask pattern; a rule hits when all masked bytes match, the CRC is good and the frame is at
// least MINLEN bytes. On a hit it counts, timestamps and, per its CTRL bits, pulses the trigger
// output, appends an event to a 128-entry log, or executes a 4-byte "remote command" from the frame.
// A latency meter measures from the end of one rule's frame to the start of another's.
//
// Registers (byte offsets in the PL window):
//   0x200+0x40*r  rule r=0..3
//      +00 CTRL    rw  bit0 enable, bit1 transmit (else receive), bit2 trigger, bit3 log, bit4 command
//      +04 MINLEN  rw  minimum frame length incl. FCS
//      +08 OFFSET  rw  frame offset of the 4-byte tag / command
//      +0C HITS    ro      +10 BYTES ro      +14/+18 time of last hit (start of frame), 64-bit
//      +1C TAG     ro  the 4 bytes at OFFSET in the last hit, first byte in bits 31:24
//   0x300 TRIG_WIDTH rw  trigger pulse length in cycles (reset: 10 ms)
//   0x304 NET_DUTY   rw  Q0.24 duty of the network-controlled PWM; commands overwrite it
//   0x308 NET_CMDS   ro  commands executed        0x30C NET_MEAS ro  measured duty (cycles/window)
//   0x310 LAT_CFG    rw  bit0 enable, [3:2] start rule, [5:4] stop rule
//   0x314 count, 0x318 last, 0x31C min, 0x320 max, 0x324/0x328 sum     (cycles)
//   0x32C CTRL       w   bit0 clear counters, latency statistics and the log
//   0x330/0x334 TIME ro  free-running 64-bit time in 8 ns cycles
//   0x340 LOG_STATUS ro  [7:0] entries waiting, [31:16] events dropped because the log was full
//   0x344/0x348 head event time   0x34C head info: [11:0] length, [12] transmit, [17:16] rule
//   0x350 head tag                0x354 LOG_POP w  discard the head entry
//   0x400+0x80*r  rule r pattern: 16 value words, then (+0x40) 16 mask words, frame byte 0 in bits 7:0
//
// Remote command (rules with the command bit): tag byte 0 = opcode, bytes 1..3 = value (big-endian).
//   1: NET_DUTY = value (0xFFFFFF = fully on)   2: toggle the trigger output   3: pulse the trigger
module ebaz_pktengine (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        rx_bs,
    input  wire [7:0]  rx_bd,
    input  wire [11:0] rx_bi,
    input  wire        rx_fe,
    input  wire        rx_ok,
    input  wire [11:0] rx_len,
    input  wire        tx_bs,
    input  wire [7:0]  tx_bd,
    input  wire [11:0] tx_bi,
    input  wire        tx_fe,
    input  wire        tx_ok,
    input  wire [11:0] tx_len,
    input  wire        wr,
    input  wire [9:0]  wa,
    input  wire [31:0] wd,
    input  wire [9:0]  ra,
    output reg  [31:0] rd,                  // valid two cycles after ra
    input  wire        win_end,
    output wire        trig,
    output wire        netpwm
);
    reg [63:0] now = 64'd0;
    always @(posedge clk) now <= now + 64'd1;

    wire clear = wr && wa == 10'hCB && wd[0];

    // ---------------------------------------------------------------- rules
    wire [3:0]  match, is_tx, do_trig, do_log, do_cmd;
    wire [63:0] m_time [0:3];
    wire [11:0] m_len [0:3];
    wire [31:0] m_tag [0:3];
    wire [31:0] rule_rd [0:3];
    genvar g;
    generate for (g = 0; g < 4; g = g + 1) begin : rules
        ebaz_pkt_rule u (
            .clk(clk), .rst_n(rst_n), .clear(clear), .now(now),
            .rx_bs(rx_bs), .rx_bd(rx_bd), .rx_bi(rx_bi), .rx_fe(rx_fe), .rx_ok(rx_ok), .rx_len(rx_len),
            .tx_bs(tx_bs), .tx_bd(tx_bd), .tx_bi(tx_bi), .tx_fe(tx_fe), .tx_ok(tx_ok), .tx_len(tx_len),
            .cfg_wr(wr && wa[9:4] == 6'h08 + g), .pat_wr(wr && wa[9:5] == 5'h08 + g),
            .widx(wa[4:0]), .wd(wd), .ridx(ra[3:0]), .rd(rule_rd[g]),
            .match(match[g]), .is_tx(is_tx[g]), .do_trig(do_trig[g]), .do_log(do_log[g]), .do_cmd(do_cmd[g]),
            .m_time(m_time[g]), .m_len(m_len[g]), .m_tag(m_tag[g]));
    end endgenerate

    // ---------------------------------------------------------------- trigger and remote commands
    reg [31:0] trig_width, trig_cnt, net_cmds;
    reg [24:0] net_duty;
    reg        toggle;
    wire [3:0] cmd_hit = match & do_cmd;
    wire [31:0] cmd = cmd_hit[0] ? m_tag[0] : cmd_hit[1] ? m_tag[1] : cmd_hit[2] ? m_tag[2] : m_tag[3];
    wire cmd_any = |cmd_hit;
    wire fire = |(match & do_trig) || (cmd_any && cmd[31:24] == 8'd3);
    assign trig = (trig_cnt != 0) || toggle;

    always @(posedge clk) begin
        if (!rst_n) begin
            trig_width <= 32'd1250000; trig_cnt <= 0; net_duty <= 0; toggle <= 0; net_cmds <= 0;
        end else begin
            if (wr && wa == 10'hC0) trig_width <= wd;
            if (fire) trig_cnt <= trig_width; else if (trig_cnt != 0) trig_cnt <= trig_cnt - 1;
            if (wr && wa == 10'hC1) net_duty <= wd[24:0];
            if (clear) begin net_cmds <= 0; toggle <= 0; end
            else if (cmd_any && cmd[31:24] >= 8'd1 && cmd[31:24] <= 8'd3) begin
                net_cmds <= net_cmds + 1;
                if (cmd[31:24] == 8'd1) net_duty <= (cmd[23:0] == 24'hFFFFFF) ? 25'h1000000 : {1'b0, cmd[23:0]};
                if (cmd[31:24] == 8'd2) toggle <= !toggle;
            end
        end
    end

    wire [31:0] net_meas;
    ebaz_dither_pwm npwm (.clk(clk), .rst_n(rst_n), .en(1'b1), .dither(1'b1), .res(5'd10), .duty(net_duty),
                          .win_end(win_end), .pwm(netpwm), .meas(net_meas));

    // ---------------------------------------------------------------- latency meter
    reg [5:0]  lat_cfg;
    reg        lat_wait, lat_new;
    reg [31:0] lat_t0, lat_delta, lat_count, lat_last, lat_min, lat_max;
    reg [63:0] lat_sum;
    wire [1:0] s_rule = lat_cfg[3:2], p_rule = lat_cfg[5:4];
    always @(posedge clk) begin
        lat_new <= 1'b0;
        if (!rst_n) lat_cfg <= 0;
        else if (wr && wa == 10'hC4) lat_cfg <= wd[5:0];
        if (!rst_n || clear || !lat_cfg[0]) lat_wait <= 1'b0;
        else if (match[s_rule]) begin lat_wait <= 1'b1; lat_t0 <= now[31:0]; end
        else if (lat_wait && match[p_rule]) begin
            lat_wait <= 1'b0; lat_delta <= m_time[p_rule][31:0] - lat_t0; lat_new <= 1'b1;
        end
        if (!rst_n || clear) begin
            lat_count <= 0; lat_last <= 0; lat_min <= 32'hFFFFFFFF; lat_max <= 0; lat_sum <= 0;
        end else if (lat_new && !lat_delta[31]) begin
            lat_count <= lat_count + 1; lat_last <= lat_delta; lat_sum <= lat_sum + lat_delta;
            if (lat_delta < lat_min) lat_min <= lat_delta;
            if (lat_delta > lat_max) lat_max <= lat_delta;
        end
    end

    // ---------------------------------------------------------------- event log
    reg [3:0]   pend;
    reg [127:0] hold [0:3];
    (* ram_style = "block" *) reg [127:0] log_mem [0:127];
    reg [127:0] head;
    reg [6:0]   wp, rp;
    reg [7:0]   count;
    reg [15:0]  dropped;
    wire [1:0]  pick = pend[0] ? 2'd0 : pend[1] ? 2'd1 : pend[2] ? 2'd2 : 2'd3;
    wire        push = (|pend) && count != 8'd128;
    wire        pop  = wr && wa == 10'hD5 && count != 0;
    integer k;
    always @(posedge clk) begin
        if (push) log_mem[wp] <= hold[pick];
        head <= log_mem[rp];
        for (k = 0; k < 4; k = k + 1)
            if (match[k] && do_log[k])
                hold[k] <= {m_tag[k], 14'd0, k[1:0], 3'd0, is_tx[k], m_len[k], m_time[k]};
        if (!rst_n || clear) begin
            pend <= 0; wp <= 0; rp <= 0; count <= 0; dropped <= 0;
        end else begin
            for (k = 0; k < 4; k = k + 1) begin
                if (match[k] && do_log[k]) pend[k] <= 1'b1;
                else if ((|pend) && pick == k[1:0]) pend[k] <= 1'b0;
            end
            if ((|pend) && count == 8'd128) dropped <= dropped + 1;
            if (push) wp <= wp + 1;
            if (pop) rp <= rp + 1;
            count <= count + {7'd0, push} - {7'd0, pop};
        end
    end

    // ---------------------------------------------------------------- readback, two stages
    reg [31:0] glob;
    always @(posedge clk) begin
        case (ra)
            10'hC0: glob <= trig_width;
            10'hC1: glob <= {7'd0, net_duty};
            10'hC2: glob <= net_cmds;
            10'hC3: glob <= net_meas;
            10'hC4: glob <= {26'd0, lat_cfg};
            10'hC5: glob <= lat_count;
            10'hC6: glob <= lat_last;
            10'hC7: glob <= lat_min;
            10'hC8: glob <= lat_max;
            10'hC9: glob <= lat_sum[31:0];
            10'hCA: glob <= lat_sum[63:32];
            10'hCC: glob <= now[31:0];
            10'hCD: glob <= now[63:32];
            10'hD0: glob <= {dropped, 8'd0, count};
            10'hD1: glob <= head[31:0];
            10'hD2: glob <= head[63:32];
            10'hD3: glob <= head[95:64];
            10'hD4: glob <= head[127:96];
            default: glob <= 32'd0;
        endcase
        rd <= (ra[9:6] == 4'h2) ? rule_rd[ra[5:4]] : (ra[9:6] == 4'h3) ? glob : 32'd0;
    end
endmodule


module ebaz_pkt_rule (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        clear,
    input  wire [63:0] now,
    input  wire        rx_bs,
    input  wire [7:0]  rx_bd,
    input  wire [11:0] rx_bi,
    input  wire        rx_fe,
    input  wire        rx_ok,
    input  wire [11:0] rx_len,
    input  wire        tx_bs,
    input  wire [7:0]  tx_bd,
    input  wire [11:0] tx_bi,
    input  wire        tx_fe,
    input  wire        tx_ok,
    input  wire [11:0] tx_len,
    input  wire        cfg_wr,
    input  wire        pat_wr,
    input  wire [4:0]  widx,
    input  wire [31:0] wd,
    input  wire [3:0]  ridx,
    output reg  [31:0] rd,
    output reg         match,
    output wire        is_tx,
    output wire        do_trig,
    output wire        do_log,
    output wire        do_cmd,
    output reg  [63:0] m_time,
    output reg  [11:0] m_len,
    output reg  [31:0] m_tag
);
    reg [4:0]  ctrl;
    reg [11:0] minlen, offset;
    reg [31:0] hits, bytes;
    assign is_tx = ctrl[1];
    assign do_trig = ctrl[2];
    assign do_log = ctrl[3];
    assign do_cmd = ctrl[4];

    wire        bs  = ctrl[1] ? tx_bs  : rx_bs;
    wire [7:0]  bd  = ctrl[1] ? tx_bd  : rx_bd;
    wire [11:0] bi  = ctrl[1] ? tx_bi  : rx_bi;
    wire        fe  = ctrl[1] ? tx_fe  : rx_fe;
    wire        ok  = ctrl[1] ? tx_ok  : rx_ok;
    wire [11:0] len = ctrl[1] ? tx_len : rx_len;

    (* ram_style = "distributed" *) reg [31:0] value [0:15];
    (* ram_style = "distributed" *) reg [31:0] care [0:15];
    always @(posedge clk) begin
        if (pat_wr && !widx[4]) value[widx[3:0]] <= wd;
        if (pat_wr &&  widx[4]) care[widx[3:0]]  <= wd;
    end

    // stage 1: take the byte; stage 2: read the pattern; stage 3: compare
    reg        v1, v2;
    reg [7:0]  b1, b2, pv, pm;
    reg [11:0] i1, i2;
    wire [31:0] vw = value[i1[5:2]];
    wire [31:0] mw = care[i1[5:2]];
    reg         mismatch, live;
    reg [31:0]  tag;
    reg [63:0]  start;
    wire        diff = (i2 < 12'd64) && (((b2 ^ pv) & pm) != 8'd0);
    wire [11:0] rel = i2 - offset;
    wire        in_tag = (i2 >= offset) && (rel < 12'd4);

    always @(posedge clk) begin
        v1 <= bs; v2 <= v1;
        if (bs) begin b1 <= bd; i1 <= bi; end
        if (bs && bi == 12'd0) start <= now;
        b2 <= b1; i2 <= i1;
        pv <= vw[8 * i1[1:0] +: 8];
        pm <= mw[8 * i1[1:0] +: 8];
        if (v2) begin
            mismatch <= (i2 == 12'd0) ? diff : (mismatch | diff);
            if (i2 == 12'd0) tag <= (offset == 12'd0) ? {b2, 24'd0} : 32'd0;
            else if (in_tag) tag[8 * (2'd3 - rel[1:0]) +: 8] <= b2;
        end

        match <= 1'b0;
        if (!rst_n) begin
            ctrl <= 0; minlen <= 0; offset <= 0; hits <= 0; bytes <= 0; live <= 0; m_time <= 0; m_tag <= 0; m_len <= 0;
        end else begin
            if (cfg_wr && widx[3:0] == 4'd0) begin ctrl <= wd[4:0]; live <= 1'b0; end
            else begin
                if (v2 && i2 == 12'd0) live <= ctrl[0];       // only frames seen from their first byte count
                if (fe) live <= 1'b0;
            end
            if (cfg_wr && widx[3:0] == 4'd1) minlen <= wd[11:0];
            if (cfg_wr && widx[3:0] == 4'd2) offset <= wd[11:0];
            if (clear) begin hits <= 0; bytes <= 0; m_time <= 0; m_tag <= 0; end
            else if (fe && live && !mismatch && ok && len >= minlen) begin
                match <= 1'b1; hits <= hits + 1; bytes <= bytes + len;
                m_time <= start; m_len <= len; m_tag <= tag;
            end
        end

        case (ridx)
            4'd0: rd <= {27'd0, ctrl};
            4'd1: rd <= {20'd0, minlen};
            4'd2: rd <= {20'd0, offset};
            4'd3: rd <= hits;
            4'd4: rd <= bytes;
            4'd5: rd <= m_time[31:0];
            4'd6: rd <= m_time[63:32];
            4'd7: rd <= m_tag;
            default: rd <= 32'd0;
        endcase
    end
endmodule
