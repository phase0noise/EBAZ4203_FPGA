/* node: the network node made of logic (platform/rtl/ebaz_netnode.v).
 *
 *   node                      status and counters
 *   node on [writes]          answer ARP, ping, UDP echo and register access; 'writes' also allows
 *                             register writes over the network (anyone on the link can then write)
 *   node off                  silent; the MAC drives the PHY straight through again
 *   node ip a.b.c.d           change the node's address (default 10.42.0.21)
 *   node mac aa:bb:cc:dd:ee:ff
 *   node clear                reset the counters
 */
#include "ebaz_pl.h"

enum {
    N_CTRL = 0x600, N_MAC_HI = 0x604, N_MAC_LO = 0x608, N_IP = 0x60C, N_PORT = 0x610,
    N_ARP = 0x614, N_PING = 0x618, N_UECHO = 0x61C, N_REGS = 0x620, N_BUSY = 0x624, N_BAD = 0x628,
    N_TX = 0x62C, N_LAT = 0x630, N_LATMAX = 0x634, N_OPS = 0x638, N_CLEAR = 0x63C,
    S_CTRL = 0x640, S_PERIOD = 0x644, S_IP = 0x650, S_PORT = 0x654, S_SENT = 0x658, S_SKIP = 0x65C, S_ADDR = 0x680,
};
#define N_ALL_NO_WRITES 0x7Bu        /* enable, inject, ARP, ping, UDP echo, UDP registers */
#define N_WRITES        0x04u

static int status(void) {
    uint32_t c = pl_rd(N_CTRL), ip = pl_rd(N_IP), hi = pl_rd(N_MAC_HI), lo = pl_rd(N_MAC_LO);
    printf("node %s%s  ip %u.%u.%u.%u  mac %02x:%02x:%02x:%02x:%02x:%02x  register port %u\n",
           c & 1 ? "ON" : "off", c & N_WRITES ? " (network register writes ALLOWED)" : "",
           ip >> 24, ip >> 16 & 255, ip >> 8 & 255, ip & 255,
           hi >> 8 & 255, hi & 255, lo >> 24, lo >> 16 & 255, lo >> 8 & 255, lo & 255, pl_rd(N_PORT));
    printf("replies: arp %u, ping %u, udp echo %u, register packets %u (%u operations)\n", pl_rd(N_ARP),
           pl_rd(N_PING), pl_rd(N_UECHO), pl_rd(N_REGS), pl_rd(N_OPS));
    printf("frames injected %u, dropped busy %u, dropped bad %u\n", pl_rd(N_TX), pl_rd(N_BUSY), pl_rd(N_BAD));
    printf("request end -> reply start: last %.3f us, worst %.3f us\n", pl_rd(N_LAT) / 125.0, pl_rd(N_LATMAX) / 125.0);
    if (pl_rd(REG_VERSION) >= 0x00040000) {
        uint32_t sc = pl_rd(S_CTRL), sip = pl_rd(S_IP), n = sc >> 16 & 31;
        printf("telemetry stream %s: %u registers every %.1f us to %u.%u.%u.%u:%u, sent %u, skipped %u\n  registers:",
               sc & 1 ? "ON" : "off", n, pl_rd(S_PERIOD) / 125.0, sip >> 24, sip >> 16 & 255, sip >> 8 & 255, sip & 255,
               pl_rd(S_PORT), pl_rd(S_SENT), pl_rd(S_SKIP));
        for (unsigned i = 0; i < n && i < 16; i++) printf(" 0x%03x", pl_rd(S_ADDR + 4 * i));
        printf("\n");
    }
    return 0;
}

int main(int argc, char **argv) {
    if (pl_open()) return 1;
    if (pl_rd(REG_VERSION) < 0x00040000) { fprintf(stderr, "this bitstream has no network node\n"); return 1; }
    if (argc < 2) return status();
    const char *v = argv[1];
    unsigned a, b, c, d, e, f;
    if (!strcmp(v, "on")) pl_wr(N_CTRL, N_ALL_NO_WRITES | (argc > 2 && !strcmp(argv[2], "writes") ? N_WRITES : 0));
    else if (!strcmp(v, "off")) pl_wr(N_CTRL, 0);
    else if (!strcmp(v, "clear")) pl_wr(N_CLEAR, 1);
    else if (!strcmp(v, "ip") && argc > 2 && sscanf(argv[2], "%u.%u.%u.%u", &a, &b, &c, &d) == 4)
        pl_wr(N_IP, a << 24 | b << 16 | c << 8 | d);
    else if (!strcmp(v, "mac") && argc > 2 && sscanf(argv[2], "%x:%x:%x:%x:%x:%x", &a, &b, &c, &d, &e, &f) == 6) {
        pl_wr(N_MAC_HI, a << 8 | b); pl_wr(N_MAC_LO, c << 24 | d << 16 | e << 8 | f);
    } else { fprintf(stderr, "usage: node [on [writes] | off | ip A.B.C.D | mac M | clear]\n"); return 2; }
    return status();
}
