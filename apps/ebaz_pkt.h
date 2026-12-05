/* Software side of the packet engine (platform/rtl/ebaz_pktengine.v). */
#ifndef EBAZ_PKT_H
#define EBAZ_PKT_H
#include "ebaz_pl.h"

enum {
    RULE_CTRL = 0x00, RULE_MINLEN = 0x04, RULE_OFFSET = 0x08, RULE_HITS = 0x0C, RULE_BYTES = 0x10,
    RULE_LAST_LO = 0x14, RULE_LAST_HI = 0x18, RULE_TAG = 0x1C,
};
#define PKT_RULE(r, off) (0x200 + 0x40 * (r) + (off))
#define PKT_VALUE(r)     (0x400 + 0x80 * (r))
#define PKT_MASK(r)      (0x440 + 0x80 * (r))
enum {
    REG_TRIG_WIDTH = 0x300, REG_NET_DUTY = 0x304, REG_NET_CMDS = 0x308, REG_NET_MEAS = 0x30C,
    REG_LAT_CFG = 0x310, REG_LAT_COUNT = 0x314, REG_LAT_LAST = 0x318, REG_LAT_MIN = 0x31C, REG_LAT_MAX = 0x320,
    REG_LAT_SUM_LO = 0x324, REG_LAT_SUM_HI = 0x328, REG_PKT_CLEAR = 0x32C,
    REG_LOG_STATUS = 0x340, REG_LOG_TS_LO = 0x344, REG_LOG_TS_HI = 0x348, REG_LOG_INFO = 0x34C,
    REG_LOG_TAG = 0x350, REG_LOG_POP = 0x354,
};
#define F_ENABLE 0x01u
#define F_TX     0x02u
#define F_TRIG   0x04u
#define F_LOG    0x08u
#define F_CMD    0x10u
#define PKT_PORT 4242                          /* remote-command UDP port */
#define CYC_US(c) ((c) / (EBAZ_FCLK_HZ / 1e6))

typedef struct { uint8_t value[64], mask[64]; unsigned minlen, offset, flags; } rule_t;

static inline void rule_byte(rule_t *r, unsigned off, uint8_t v, uint8_t m) {
    if (off < 64) { r->value[off] = v; r->mask[off] = m; }
}
static inline void rule_u16(rule_t *r, unsigned off, unsigned v) { rule_byte(r, off, v >> 8, 0xFF); rule_byte(r, off + 1, v, 0xFF); }
static inline void rule_ipv4(rule_t *r, int proto) {
    rule_u16(r, 12, 0x0800); rule_byte(r, 14, 0x45, 0xFF);        /* IPv4 without options: fixed offsets */
    if (proto >= 0) rule_byte(r, 23, proto, 0xFF);
}

static inline void rule_load(int n, const rule_t *r) {
    pl_wr(PKT_RULE(n, RULE_CTRL), 0);
    for (int w = 0; w < 16; w++) {
        uint32_t v, m; memcpy(&v, r->value + 4 * w, 4); memcpy(&m, r->mask + 4 * w, 4);
        pl_wr(PKT_VALUE(n) + 4 * w, v); pl_wr(PKT_MASK(n) + 4 * w, m);
    }
    /* never match a frame shorter than the last byte the pattern looks at */
    unsigned need = 0; for (int i = 0; i < 64; i++) if (r->mask[i]) need = i + 1;
    pl_wr(PKT_RULE(n, RULE_MINLEN), r->minlen > need ? r->minlen : need);
    pl_wr(PKT_RULE(n, RULE_OFFSET), r->offset);
    pl_wr(PKT_RULE(n, RULE_CTRL), r->flags);
}

/* UDP to port 4242 carrying "EBAZ", opcode, 24-bit value: executed by the fabric itself. */
static inline rule_t preset_remote(unsigned dir_flags) {
    rule_t r = {0};
    rule_ipv4(&r, 17); rule_u16(&r, 36, PKT_PORT);
    for (int i = 0; i < 4; i++) rule_byte(&r, 42 + i, "EBAZ"[i], 0xFF);
    r.offset = 46; r.flags = F_ENABLE | F_CMD | F_TRIG | F_LOG | dir_flags;
    return r;
}
static inline rule_t preset_echo(int reply) {      /* ICMP echo request (received) / reply (sent); tag = source IP */
    rule_t r = {0};
    rule_ipv4(&r, 1); rule_byte(&r, 34, reply ? 0 : 8, 0xFF);
    r.offset = 26; r.flags = F_ENABLE | (reply ? F_TX : F_LOG);
    return r;
}
static inline rule_t preset_arp(void) {
    rule_t r = {0};
    rule_u16(&r, 12, 0x0806); r.offset = 28; r.flags = F_ENABLE | F_LOG;
    return r;
}
/* rule 0 ARP log, rule 1 remote command, rules 2+3 ping latency meter */
static inline void pkt_arm_defaults(void) {
    rule_t a = preset_arp(), c = preset_remote(0), q = preset_echo(0), p = preset_echo(1);
    pl_wr(REG_LAT_CFG, 0);
    rule_load(0, &a); rule_load(1, &c); rule_load(2, &q); rule_load(3, &p);
    pl_wr(REG_TRIG_WIDTH, 12500000);            /* 100 ms: visible on an LED */
    pl_wr(REG_PKT_CLEAR, 1);
    pl_wr(REG_LAT_CFG, 1 | (2 << 2) | (3 << 4));
}

typedef struct { uint64_t time; unsigned len, tx, rule; uint32_t tag; } event_t;
/* Take the oldest event out of the hardware log. Returns 0 if the log is empty. */
static inline int pkt_event(event_t *e) {
    if (!(pl_rd(REG_LOG_STATUS) & 0xFF)) return 0;
    uint32_t info = pl_rd(REG_LOG_INFO);
    e->time = pl_rd(REG_LOG_TS_LO) | (uint64_t)pl_rd(REG_LOG_TS_HI) << 32;
    e->len = info & 0xFFF; e->tx = info >> 12 & 1; e->rule = info >> 16 & 3; e->tag = pl_rd(REG_LOG_TAG);
    pl_wr(REG_LOG_POP, 1);
    return 1;
}
#endif
