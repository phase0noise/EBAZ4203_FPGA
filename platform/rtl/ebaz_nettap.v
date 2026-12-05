// Passive Ethernet tap on the MII wires between the PHY and the PS MAC.
// The 25 MHz MII signals are oversampled with the 125 MHz fabric clock (no new clock domains).
//
// Registers (word offsets from 0x100):
//   0x100 CTRL        w   bit0 clear all counters, bit1 arm capture
//   0x104 CAP_FILTER  rw  [15:0] EtherType to capture (0 = any), bit16: 0 = receive, 1 = transmit
//   0x108 CAP_STATUS  ro  bit0 captured, bit1 armed, [27:16] captured frame length
//   0x110..0x134 RX   ro  frames, bytes, crc_errors, broadcast, multicast, arp, ipv4, ipv6, max_len, last_len
//   0x140..0x164 TX   ro  same ten counters for transmit
//   0x180..0x1BC      ro  first 64 bytes of the captured frame (little-endian words)
// Lengths and byte counts include the 4-byte FCS.
module ebaz_nettap #(
    parameter ACT_BITS = 22                  // activity pulse stretch, 2^ACT_BITS cycles
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        rx_clk,
    input  wire        rx_dv,
    input  wire [3:0]  rxd,
    input  wire        tx_clk,
    input  wire        tx_en,
    input  wire [3:0]  txd,
    input  wire        wr,
    input  wire [9:0]  wa,                   // word address
    input  wire [31:0] wd,
    input  wire [9:0]  ra,
    output reg  [31:0] rd,
    output wire        rx_act,
    output wire        tx_act,
    // decoded byte streams, for the packet engine
    output wire        rx_bs,
    output wire [7:0]  rx_bd,
    output wire [11:0] rx_bi,
    output wire        rx_fe,
    output wire        rx_ok,
    output wire [11:0] rx_len,
    output wire        tx_bs,
    output wire [7:0]  tx_bd,
    output wire [11:0] tx_bi,
    output wire        tx_fe,
    output wire        tx_ok,
    output wire [11:0] tx_len
);

    // The PHY drives RXD valid around the rising edge; the MAC changes TXD after the rising edge,
    // so transmit is sampled on the falling edge.
    wire [5:0] mrx_raw, mtx_raw;
    // Plain registered copies of the wires for the ILA (debug marks on the ASYNC_REG synchronisers are dropped)
    (* mark_debug = "true" *) reg [5:0] ila_mrx = 6'd0;
    (* mark_debug = "true" *) reg [5:0] ila_mtx = 6'd0;
    always @(posedge clk) begin ila_mrx <= mrx_raw; ila_mtx <= mtx_raw; end

    ebaz_mii_mon #(.SAMPLE_FALL(0)) mrx (.clk(clk), .rst_n(rst_n), .mii_clk(rx_clk), .mii_dv(rx_dv), .mii_d(rxd), .raw(mrx_raw),
        .byte_stb(rx_bs), .byte_data(rx_bd), .byte_idx(rx_bi), .frame_end(rx_fe), .frame_ok(rx_ok), .frame_len(rx_len));
    ebaz_mii_mon #(.SAMPLE_FALL(1)) mtx (.clk(clk), .rst_n(rst_n), .mii_clk(tx_clk), .mii_dv(tx_en), .mii_d(txd), .raw(mtx_raw),
        .byte_stb(tx_bs), .byte_data(tx_bd), .byte_idx(tx_bi), .frame_end(tx_fe), .frame_ok(tx_ok), .frame_len(tx_len));

    wire clear = wr && wa == 10'h40 && wd[0];
    wire arm   = wr && wa == 10'h40 && wd[1];

    wire [319:0] rx_stats, tx_stats;
    wire [15:0]  rx_type, tx_type;
    ebaz_frame_stats srx (.clk(clk), .rst_n(rst_n), .clear(clear), .byte_stb(rx_bs), .byte_data(rx_bd),
        .byte_idx(rx_bi), .frame_end(rx_fe), .frame_ok(rx_ok), .frame_len(rx_len), .ethertype(rx_type), .stats(rx_stats));
    ebaz_frame_stats stx (.clk(clk), .rst_n(rst_n), .clear(clear), .byte_stb(tx_bs), .byte_data(tx_bd),
        .byte_idx(tx_bi), .frame_end(tx_fe), .frame_ok(tx_ok), .frame_len(tx_len), .ethertype(tx_type), .stats(tx_stats));

    // ---------------------------------------------------------------- capture
    reg [16:0] filt;
    reg        armed, done;
    reg [11:0] cap_len;
    reg [31:0] cap [0:15];
    reg        dirty_start;                  // armed mid-frame: wait for the next frame to begin
    wire        c_bs  = filt[16] ? tx_bs  : rx_bs;
    wire [7:0]  c_bd  = filt[16] ? tx_bd  : rx_bd;
    wire [11:0] c_bi  = filt[16] ? tx_bi  : rx_bi;
    wire        c_fe  = filt[16] ? tx_fe  : rx_fe;
    wire        c_ok  = filt[16] ? tx_ok  : rx_ok;
    wire [11:0] c_len = filt[16] ? tx_len : rx_len;
    wire [15:0] c_type = filt[16] ? tx_type : rx_type;

    always @(posedge clk) begin
        if (!rst_n) begin
            filt <= 17'd0; armed <= 1'b0; done <= 1'b0; cap_len <= 12'd0; dirty_start <= 1'b0;
        end else begin
            if (wr && wa == 10'h41) filt <= wd[16:0];
            if (arm) begin armed <= 1'b1; done <= 1'b0; dirty_start <= 1'b1; end
            else if (armed) begin
                if (c_bs && c_bi == 12'd0) dirty_start <= 1'b0;
                if (c_bs && c_bi < 12'd64 && (c_bi == 12'd0 || !dirty_start)) begin
                    case (c_bi[1:0])
                        2'd0: cap[c_bi[5:2]][7:0]   <= c_bd;
                        2'd1: cap[c_bi[5:2]][15:8]  <= c_bd;
                        2'd2: cap[c_bi[5:2]][23:16] <= c_bd;
                        2'd3: cap[c_bi[5:2]][31:24] <= c_bd;
                    endcase
                end
                if (c_fe && !dirty_start && c_ok && (filt[15:0] == 16'd0 || filt[15:0] == c_type)) begin
                    armed <= 1'b0; done <= 1'b1; cap_len <= c_len;
                end
            end
        end
    end

    // ---------------------------------------------------------------- readback (registered)
    integer i;
    reg [31:0] sel;
    always @* begin
        sel = 32'd0;
        if (ra == 10'h41) sel = {15'd0, filt};
        if (ra == 10'h42) sel = {4'd0, cap_len, 14'd0, armed, done};
        for (i = 0; i < 10; i = i + 1) begin
            if (ra == 10'h44 + i) sel = rx_stats[32*i +: 32];
            if (ra == 10'h50 + i) sel = tx_stats[32*i +: 32];
        end
        if (ra[9:4] == 6'h06) sel = cap[ra[3:0]];          // words 0x60..0x6F
    end
    always @(posedge clk) rd <= sel;

    // ---------------------------------------------------------------- activity pulses (for LEDs)
    reg [ACT_BITS:0] rxt, txt;
    always @(posedge clk) begin
        if (!rst_n) begin rxt <= 0; txt <= 0; end
        else begin
            if (rx_fe) rxt <= {1'b1, {ACT_BITS{1'b0}}}; else if (rxt != 0) rxt <= rxt - 1'b1;
            if (tx_fe) txt <= {1'b1, {ACT_BITS{1'b0}}}; else if (txt != 0) txt <= txt - 1'b1;
        end
    end
    assign rx_act = (rxt != 0);
    assign tx_act = (txt != 0);
endmodule


// Recovers bytes and frame boundaries (with CRC-32 check) from one MII direction.
module ebaz_mii_mon #(
    parameter SAMPLE_FALL = 0
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        mii_clk,
    input  wire        mii_dv,
    input  wire [3:0]  mii_d,
    output reg         byte_stb,
    output reg  [7:0]  byte_data,
    output reg  [11:0] byte_idx,
    output reg         frame_end,
    output reg         frame_ok,
    output reg  [11:0] frame_len,
    output wire [5:0]  raw              // {MII clock, valid, nibble} after the synchroniser
);
    (* ASYNC_REG = "TRUE" *) reg [5:0] mii_meta = 6'd0;
    // mii_sync = {MII clock, DV/EN, data nibble} as seen by the 125 MHz fabric; marked for the ILA
    (* ASYNC_REG = "TRUE" *) reg [5:0] mii_sync = 6'd0;
    reg clk_prev = 1'b0;
    always @(posedge clk) begin
        mii_meta <= {mii_clk, mii_dv, mii_d};
        mii_sync <= mii_meta;
        clk_prev <= mii_sync[5];
    end
    assign raw = mii_sync;
    wire       c   = mii_sync[5];
    wire       dv  = mii_sync[4];
    wire [3:0] d   = mii_sync[3:0];
    wire       stb = SAMPLE_FALL ? (clk_prev && !c) : (!clk_prev && c);

    function [31:0] crc4(input [31:0] cur, input [3:0] nib);
        integer k;
        reg [31:0] v;
        begin
            v = cur;
            for (k = 0; k < 4; k = k + 1)
                v = (v[0] ^ nib[k]) ? ((v >> 1) ^ 32'hEDB88320) : (v >> 1);
            crc4 = v;
        end
    endfunction

    localparam WAIT_IDLE = 2'd0, IDLE = 2'd1, PREAMBLE = 2'd2, DATA = 2'd3;
    reg [1:0]  st;
    reg        high;
    reg [3:0]  lo;
    reg [11:0] len;
    reg [31:0] crc;

    always @(posedge clk) begin
        byte_stb <= 1'b0;
        frame_end <= 1'b0;
        if (!rst_n) begin
            st <= WAIT_IDLE; high <= 1'b0; len <= 12'd0;
        end else if (stb) begin
            case (st)
                WAIT_IDLE: if (!dv) st <= IDLE;
                IDLE:      if (dv) st <= PREAMBLE;
                PREAMBLE:  if (!dv) st <= IDLE;
                           else if (d == 4'hD) begin st <= DATA; high <= 1'b0; len <= 12'd0; crc <= 32'hFFFFFFFF; end
                DATA:      if (!dv) begin
                               st <= IDLE; frame_end <= 1'b1; frame_len <= len;
                               frame_ok <= (crc == 32'hDEBB20E3) && !high;   // CRC-32 residue
                           end else begin
                               crc <= crc4(crc, d);
                               high <= !high;
                               if (!high) lo <= d;
                               else begin
                                   byte_stb <= 1'b1; byte_data <= {d, lo}; byte_idx <= len;
                                   if (len != 12'hFFF) len <= len + 12'd1;
                               end
                           end
            endcase
        end
    end
endmodule


// Counts and classifies frames. stats = {last, max, ipv6, ipv4, arp, mcast, bcast, crc_err, bytes, frames}.
module ebaz_frame_stats (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         clear,
    input  wire         byte_stb,
    input  wire [7:0]   byte_data,
    input  wire [11:0]  byte_idx,
    input  wire         frame_end,
    input  wire         frame_ok,
    input  wire [11:0]  frame_len,
    output reg  [15:0]  ethertype,
    output wire [319:0] stats
);
    reg        all_ff, group;
    reg [31:0] frames, bytes, crc_err, bcast, mcast, arp, ipv4, ipv6, max_len, last_len;
    assign stats = {last_len, max_len, ipv6, ipv4, arp, mcast, bcast, crc_err, bytes, frames};

    always @(posedge clk) begin
        if (byte_stb) begin
            if (byte_idx == 12'd0) begin all_ff <= (byte_data == 8'hFF); group <= byte_data[0]; ethertype <= 16'd0; end
            else if (byte_idx < 12'd6) all_ff <= all_ff && (byte_data == 8'hFF);
            if (byte_idx == 12'd12) ethertype[15:8] <= byte_data;
            if (byte_idx == 12'd13) ethertype[7:0]  <= byte_data;
        end
        if (!rst_n || clear) begin
            frames <= 0; bytes <= 0; crc_err <= 0; bcast <= 0; mcast <= 0;
            arp <= 0; ipv4 <= 0; ipv6 <= 0; max_len <= 0; last_len <= 0;
        end else if (frame_end) begin
            frames <= frames + 1;
            bytes <= bytes + frame_len;
            last_len <= {20'd0, frame_len};
            if ({20'd0, frame_len} > max_len) max_len <= {20'd0, frame_len};
            if (!frame_ok) crc_err <= crc_err + 1;
            else begin
                if (all_ff) bcast <= bcast + 1; else if (group) mcast <= mcast + 1;
                if (ethertype == 16'h0806) arp <= arp + 1;
                if (ethertype == 16'h0800) ipv4 <= ipv4 + 1;
                if (ethertype == 16'h86DD) ipv6 <= ipv6 + 1;
            end
        end
    end
endmodule
