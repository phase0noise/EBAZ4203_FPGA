/* pkt: drive the packet engine.
 *
 *   pkt show                       rules, hit counters, latency and command status
 *   pkt rule <0-3> <match...> [tx] [trig] [log] [cmd] [tag=OFF] [minlen=N]
 *        match: eth=0806  proto=icmp|tcp|udp|N  sport=N  dport=N  src=a.b.c.d  dst=a.b.c.d
 *               dstmac=aa:bb:cc:dd:ee:ff  srcmac=...  bcast  b@OFFSET=HEX[/MASKHEX]
 *   pkt off [0-3]                  disable one rule or all
 *   pkt log [seconds]              print events as the hardware logs them
 *   pkt latency [seconds]          time how long Linux takes to answer pings (ping the board meanwhile)
 *   pkt trigger <pad> [width_ms]   drive a pad from rules that have 'trig'
 *   pkt defaults                   ARP log, remote command, ping latency
 *   pkt selftest                   exact hit counts, remote command and trigger, using the board's own traffic
 * The dashboard also reads the event log: 'killall webdash' before 'pkt log'.
 */
#include <arpa/inet.h>
#include <sys/socket.h>
#include <time.h>
#include "ebaz_pkt.h"

static void msleep(int ms) { struct timespec t = {ms / 1000, (ms % 1000) * 1000000L}; nanosleep(&t, NULL); }

static int parse_spec(rule_t *r, const char *s) {
    unsigned a, b, c, d, e, f, off, v, m = 0xFF;
    if (!strcmp(s, "tx")) r->flags |= F_TX;
    else if (!strcmp(s, "trig")) r->flags |= F_TRIG;
    else if (!strcmp(s, "log")) r->flags |= F_LOG;
    else if (!strcmp(s, "cmd")) r->flags |= F_CMD;
    else if (!strcmp(s, "bcast")) for (int i = 0; i < 6; i++) rule_byte(r, i, 0xFF, 0xFF);
    else if (sscanf(s, "eth=%x", &a) == 1) rule_u16(r, 12, a);
    else if (!strncmp(s, "proto=", 6)) {
        const char *p = s + 6;
        rule_ipv4(r, !strcmp(p, "icmp") ? 1 : !strcmp(p, "tcp") ? 6 : !strcmp(p, "udp") ? 17 : atoi(p));
    }
    else if (sscanf(s, "sport=%u", &a) == 1) { rule_ipv4(r, -1); rule_u16(r, 34, a); }
    else if (sscanf(s, "dport=%u", &a) == 1) { rule_ipv4(r, -1); rule_u16(r, 36, a); }
    else if (sscanf(s, "src=%u.%u.%u.%u", &a, &b, &c, &d) == 4) { rule_ipv4(r, -1); rule_u16(r, 26, a << 8 | b); rule_u16(r, 28, c << 8 | d); }
    else if (sscanf(s, "dst=%u.%u.%u.%u", &a, &b, &c, &d) == 4) { rule_ipv4(r, -1); rule_u16(r, 30, a << 8 | b); rule_u16(r, 32, c << 8 | d); }
    else if (sscanf(s, "dstmac=%x:%x:%x:%x:%x:%x", &a, &b, &c, &d, &e, &f) == 6) { unsigned x[6] = {a, b, c, d, e, f}; for (int i = 0; i < 6; i++) rule_byte(r, i, x[i], 0xFF); }
    else if (sscanf(s, "srcmac=%x:%x:%x:%x:%x:%x", &a, &b, &c, &d, &e, &f) == 6) { unsigned x[6] = {a, b, c, d, e, f}; for (int i = 0; i < 6; i++) rule_byte(r, 6 + i, x[i], 0xFF); }
    else if (sscanf(s, "b@%u=%x/%x", &off, &v, &m) >= 2 && off < 64) rule_byte(r, off, v, m);
    else if (sscanf(s, "tag=%u", &a) == 1) r->offset = a;
    else if (sscanf(s, "minlen=%u", &a) == 1) r->minlen = a;
    else return -1;
    return 0;
}

static int cmd_show(void) {
    printf("rule dir  actions          minlen      hits       bytes  last tag\n");
    for (int n = 0; n < 4; n++) {
        uint32_t c = pl_rd(PKT_RULE(n, RULE_CTRL));
        printf("%-4d %-4s %-3s %-4s %-3s %-3s %6u %9u %11u  %08x\n", n, c & F_TX ? "tx" : "rx", c & F_ENABLE ? "on" : "off",
               c & F_TRIG ? "trig" : "", c & F_LOG ? "log" : "", c & F_CMD ? "cmd" : "", pl_rd(PKT_RULE(n, RULE_MINLEN)),
               pl_rd(PKT_RULE(n, RULE_HITS)), pl_rd(PKT_RULE(n, RULE_BYTES)), pl_rd(PKT_RULE(n, RULE_TAG)));
    }
    uint32_t cnt = pl_rd(REG_LAT_COUNT);
    if (cnt) {
        uint64_t sum = pl_rd(REG_LAT_SUM_LO) | (uint64_t)pl_rd(REG_LAT_SUM_HI) << 32;
        printf("latency: %u samples, last %.2f us, min %.2f, avg %.2f, max %.2f\n", cnt, CYC_US(pl_rd(REG_LAT_LAST)),
               CYC_US(pl_rd(REG_LAT_MIN)), CYC_US((double)sum / cnt), CYC_US(pl_rd(REG_LAT_MAX)));
    } else printf("latency: no samples\n");
    printf("remote commands executed %u, network PWM duty %.4f (measured %.4f)\n", pl_rd(REG_NET_CMDS),
           pl_rd(REG_NET_DUTY) / 16777216.0, pl_rd(REG_NET_MEAS) / EBAZ_WIN_CYC);
    return 0;
}

static void print_events(double secs) {
    uint64_t prev = 0; time_t end = time(NULL) + (time_t)secs;
    do {
        event_t e;
        while (pkt_event(&e)) {
            printf("t=%12.6f s  (+%10.3f ms)  rule %u %s %4u bytes  tag %08x (%u.%u.%u.%u)\n", e.time / EBAZ_FCLK_HZ,
                   prev ? (e.time - prev) / EBAZ_FCLK_HZ * 1e3 : 0.0, e.rule, e.tx ? "tx" : "rx", e.len, e.tag,
                   e.tag >> 24, e.tag >> 16 & 255, e.tag >> 8 & 255, e.tag & 255);
            prev = e.time;
        }
        fflush(stdout); msleep(50);
    } while (time(NULL) < end);
    if (pl_rd(REG_LOG_STATUS) >> 16) printf("(%u events dropped: log full)\n", pl_rd(REG_LOG_STATUS) >> 16);
}

static void udp_send(int s, int port, const void *p, size_t n) {
    struct sockaddr_in to = {.sin_family = AF_INET, .sin_port = htons(port)};
    inet_pton(AF_INET, "10.42.0.10", &to.sin_addr);
    sendto(s, p, n, 0, (struct sockaddr *)&to, sizeof to);
}

static int fails;
static void result(const char *name, int ok, const char *d) { printf("%-4s %-26s %s\n", ok ? "ok" : "FAIL", name, d); fails += !ok; }

static int cmd_selftest(void) {
    char d[128], pkt[600];
    memset(pkt, 0x33, sizeof pkt);
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    udp_send(s, 7, pkt, 1); msleep(200);                           /* resolve ARP */
    pl_wr(REG_LAT_CFG, 0);
    rule_t hit = {0}, miss = {0}, cmd = preset_remote(F_TX);       /* watch our own transmissions */
    rule_ipv4(&hit, 17); rule_u16(&hit, 36, 7777); rule_byte(&hit, 42, 0x33, 0xFF); hit.flags = F_ENABLE | F_TX;
    miss = hit; rule_byte(&miss, 43, 0x34, 0xFF);                  /* one byte differs: must never hit */
    rule_t off = {0};
    rule_load(0, &hit); rule_load(1, &cmd); rule_load(2, &miss); rule_load(3, &off);
    pl_wr(REG_PKT_CLEAR, 1);
    for (int i = 0; i < 1000; i++) { udp_send(s, 7777, pkt, 100 + i % 400); usleep(300); }
    msleep(300);
    uint32_t h = pl_rd(PKT_RULE(0, RULE_HITS)), m = pl_rd(PKT_RULE(2, RULE_HITS));
    snprintf(d, sizeof d, "1000 matching packets sent, rule counted %u", h); result("pattern match", h == 1000, d);
    snprintf(d, sizeof d, "pattern differing in one byte counted %u", m); result("near miss rejected", m == 0, d);
    /* remote command and trigger: send ourselves-observed command packets */
    static const uint32_t routes[8] = {REG_ROUTE0 + 4, REG_ROUTE0 + 12, REG_ROUTE0 + 20, REG_ROUTE0 + 28,
                                       REG_ROUTE_RXACT + 4, REG_ROUTE_TXACT + 4, REG_ROUTE_TRIG + 4, REG_ROUTE_NETPWM + 4};
    uint32_t saved[8];                                             /* borrow the red LED, give it back after */
    for (int k = 0; k < 8; k++) { saved[k] = pl_rd(routes[k]); pl_wr(routes[k], 0); }
    pl_wr(REG_ROUTE_TRIG + 4, 1u << (EBAZ_PAD_RED - 32)); pl_wr(REG_TRIG_WIDTH, 62500000);
    msleep(600);
    int idle = pl_rd(REG_PAD_HI) >> (EBAZ_PAD_RED - 32) & 1;
    uint8_t c[8] = {'E', 'B', 'A', 'Z', 1, 0x20, 0x00, 0x00};      /* set duty 0.125 */
    udp_send(s, PKT_PORT, c, sizeof c); msleep(50);
    int active = pl_rd(REG_PAD_HI) >> (EBAZ_PAD_RED - 32) & 1;
    msleep(700);
    int after = pl_rd(REG_PAD_HI) >> (EBAZ_PAD_RED - 32) & 1;
    snprintf(d, sizeof d, "duty %.6f, measured %.6f, commands %u", pl_rd(REG_NET_DUTY) / 16777216.0,
             pl_rd(REG_NET_MEAS) / EBAZ_WIN_CYC, pl_rd(REG_NET_CMDS));
    result("remote command", pl_rd(REG_NET_DUTY) == 0x200000 && labs((long)pl_rd(REG_NET_MEAS) - 0x200000) <= 2, d);
    snprintf(d, sizeof d, "red LED pad before/during/after: %d/%d/%d (active low)", idle, active, after);
    result("trigger pulse", idle == 1 && active == 0 && after == 1, d);
    event_t e; int got = 0; while (pkt_event(&e)) if (e.rule == 1 && e.tag == 0x01200000) got++;
    if (got) { snprintf(d, sizeof d, "command event found, %u bytes", e.len); result("event log", 1, d); }
    else printf("note event log                  empty (is the dashboard draining it?)\n");
    close(s);
    for (int k = 0; k < 8; k++) pl_wr(routes[k], saved[k]);
    pl_wr(REG_NET_DUTY, 0);
    pkt_arm_defaults();
    printf(fails ? "%d FAILED\n" : "packet engine passed\n", fails);
    return fails != 0;
}

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: pkt show|rule|off|log|latency|trigger|defaults|selftest\n"); return 2; }
    if (pl_open()) return 1;
    if (pl_rd(REG_VERSION) < 0x00030000) { fprintf(stderr, "this bitstream has no packet engine\n"); return 1; }
    const char *v = argv[1];
    if (!strcmp(v, "show")) return cmd_show();
    if (!strcmp(v, "defaults")) { pkt_arm_defaults(); return cmd_show(); }
    if (!strcmp(v, "selftest")) return cmd_selftest();
    if (!strcmp(v, "log")) { print_events(argc > 2 ? atof(argv[2]) : 10); return 0; }
    if (!strcmp(v, "off")) {
        for (int n = 0; n < 4; n++) if (argc < 3 || atoi(argv[2]) == n) pl_wr(PKT_RULE(n, RULE_CTRL), 0);
        return cmd_show();
    }
    if (!strcmp(v, "rule") && argc >= 4) {
        int n = atoi(argv[2]); if (n < 0 || n > 3) { fprintf(stderr, "rule 0-3\n"); return 2; }
        rule_t r = {0}; r.flags = F_ENABLE; r.offset = 26;
        for (int i = 3; i < argc; i++) if (parse_spec(&r, argv[i])) { fprintf(stderr, "bad match '%s'\n", argv[i]); return 2; }
        rule_load(n, &r);
        return cmd_show();
    }
    if (!strcmp(v, "latency")) {
        double secs = argc > 2 ? atof(argv[2]) : 10;
        pkt_arm_defaults();
        printf("measuring for %.0f s: ping 10.42.0.20 from the VM now\n", secs); fflush(stdout);
        msleep((int)(secs * 1000));
        return cmd_show();
    }
    if (!strcmp(v, "trigger") && argc >= 3) {
        int p = pad_from_name(argv[2]); if (p < 0) { fprintf(stderr, "bad pad\n"); return 2; }
        pl_wr(REG_ROUTE_TRIG, p < 32 ? 1u << p : 0); pl_wr(REG_ROUTE_TRIG + 4, p >= 32 ? 1u << (p - 32) : 0);
        if (argc > 3) pl_wr(REG_TRIG_WIDTH, (uint32_t)(atof(argv[3]) * EBAZ_FCLK_HZ / 1e3));
        printf("trigger -> pad %d, pulse %.3f ms\n", p, CYC_US(pl_rd(REG_TRIG_WIDTH)) / 1e3);
        return 0;
    }
    fprintf(stderr, "unknown or incomplete command\n");
    return 2;
}
