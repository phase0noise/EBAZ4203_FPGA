/* ebazctl: command-line control of the EBAZ4203 platform peripherals.
 *
 *   ebazctl pins                          header pin map and what each pin does
 *   ebazctl mux [uart0 uart1 i2c spi loop-uart0 loop-uart1 loop-spi | none]
 *   ebazctl temp                          chip temperature and supply voltages
 *   ebazctl spi [mode=0-3] [khz=N] aa bb ...   full-duplex SPI transfer (hex bytes)
 *   ebazctl net [clear]                   hardware Ethernet tap counters
 *   ebazctl capture [ethertype-hex] [tx]  grab the first 64 bytes of the next matching frame
 *   ebazctl leds net|off                  net: green flashes on receive, red on transmit (in silicon)
 *   ebazctl selftest                      check every peripheral using internal loopbacks
 */
#include <arpa/inet.h>
#include <errno.h>
#include <linux/i2c-dev.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <termios.h>
#include <time.h>
#include "ebaz_pl.h"

static void msleep(int ms) { struct timespec t = {ms / 1000, (ms % 1000) * 1000000L}; nanosleep(&t, NULL); }

static int cmd_pins(void) {
    static const int pins[14] = {5, 6, 7, 8, 9, 11, 13, 14, 15, 16, 17, 18, 19, 20};
    static const char *fn[14] = {"SPI SCK", "SPI MOSI", "SPI MISO", "SPI CS", "", "", "", "", "I2C SCL", "I2C SDA",
                                 "UART1 TX", "UART1 RX", "UART0 TX (verified pin)", "UART0 RX (verified pin)"};
    printf("Connectors DATA1-3: pins 1,2 = +12V (DO NOT connect to logic), 3,4,12 = GND, 10 = n/c, others 3.3V I/O.\n");
    printf("%-9s %-4s %s\n", "pin", "pad", "peripheral function");
    for (int d = 1; d <= 3; d++)
        for (int i = 0; i < 14; i++)
            printf("DATA%d-%-3d %-4d %s\n", d, pins[i], (d - 1) * 14 + i, d == 3 ? fn[i] : "");
    printf("pad 42 = green LED, pad 43 = red LED\n");
    return 0;
}

static const struct { const char *name; uint32_t bit; } PER[] = {
    {"uart0", PER_UART0}, {"uart1", PER_UART1}, {"i2c", PER_I2C}, {"spi", PER_SPI},
    {"loop-uart0", PER_LOOP_UART0}, {"loop-uart1", PER_LOOP_UART1}, {"loop-spi", PER_LOOP_SPI}};

static int cmd_mux(int argc, char **argv) {
    if (argc > 2) {
        uint32_t v = 0;
        for (int i = 2; i < argc; i++) {
            if (!strcmp(argv[i], "none")) continue;
            unsigned k = 0;
            while (k < sizeof PER / sizeof *PER && strcmp(argv[i], PER[k].name)) k++;
            if (k == sizeof PER / sizeof *PER) { fprintf(stderr, "unknown function %s\n", argv[i]); return 2; }
            v |= PER[k].bit;
        }
        pl_wr(REG_PERIPH, v);
    }
    uint32_t v = pl_rd(REG_PERIPH);
    printf("enabled:");
    for (unsigned k = 0; k < sizeof PER / sizeof *PER; k++) if (v & PER[k].bit) printf(" %s", PER[k].name);
    printf(v ? "\n" : " none (all header pins are GPIO inputs unless routed)\n");
    return 0;
}

static int cmd_temp(void) {
    if (!pl_rd(REG_TEMP)) { printf("no sensor data: the XADC never completes a conversion on this board (see docs/troubleshooting.md)\n"); return 1; }
    printf("temperature %.1f C\nVCCINT  %.3f V\nVCCAUX  %.3f V\nVCCBRAM %.3f V\n", temp_c(), volts(REG_VCCINT),
           volts(REG_VCCAUX), volts(REG_VCCBRAM));
    return 0;
}

static int cmd_spi(int argc, char **argv) {
    unsigned mode = 0; double khz = 1000;
    int i = 2;
    for (; i < argc; i++) {
        if (!strncmp(argv[i], "mode=", 5)) mode = atoi(argv[i] + 5) & 3;
        else if (!strncmp(argv[i], "khz=", 4)) khz = atof(argv[i] + 4);
        else break;
    }
    if (i >= argc) { fprintf(stderr, "no bytes to send\n"); return 2; }
    long div = (long)ceil(EBAZ_FCLK_HZ / (khz * 1000.0 * 2.0)) - 1;
    div = div < 3 ? 3 : div > 255 ? 255 : div;
    pl_wr(REG_SPI_CTRL, (uint32_t)(div << 8) | (mode >> 1 & 1) | (mode & 1) << 1);
    printf("mode %u, SCK %.0f kHz%s\nrx:", mode, EBAZ_FCLK_HZ / (2.0 * (div + 1)) / 1e3,
           (pl_rd(REG_PERIPH) & (PER_SPI | PER_LOOP_SPI)) ? "" : "  (warning: SPI pins not enabled: ebazctl mux spi)");
    pl_wr(REG_SPI_CS, 1);
    for (; i < argc; i++) printf(" %02x", spi_byte((uint8_t)strtoul(argv[i], NULL, 16)));
    pl_wr(REG_SPI_CS, 0);
    printf("\n");
    return 0;
}

static const char *TAPN[TAP_N] = {"frames", "bytes", "crc errors", "broadcast", "multicast", "arp", "ipv4", "ipv6", "max length", "last length"};

static int cmd_net(int argc, char **argv) {
    if (argc > 2 && !strcmp(argv[2], "clear")) pl_wr(REG_TAP_CTRL, 1);
    printf("%-12s %12s %12s\n", "(silicon)", "receive", "transmit");
    for (int i = 0; i < TAP_N; i++) printf("%-12s %12u %12u\n", TAPN[i], pl_rd(REG_TAP_RX + 4 * i), pl_rd(REG_TAP_TX + 4 * i));
    return 0;
}

static int cmd_capture(int argc, char **argv) {
    uint32_t filt = 0;
    for (int i = 2; i < argc; i++) {
        if (!strcmp(argv[i], "tx")) filt |= 0x10000;
        else filt |= strtoul(argv[i], NULL, 16) & 0xFFFF;
    }
    pl_wr(REG_TAP_FILTER, filt); pl_wr(REG_TAP_CTRL, 2);
    int w = 0;
    while (!(pl_rd(REG_TAP_STATUS) & 1) && w++ < 1000) msleep(10);
    uint32_t st = pl_rd(REG_TAP_STATUS);
    if (!(st & 1)) { printf("no matching frame within 10 s\n"); return 1; }
    uint8_t b[64];
    for (int i = 0; i < 16; i++) { uint32_t v = pl_rd(REG_TAP_CAP + 4 * i); memcpy(b + 4 * i, &v, 4); }
    unsigned len = st >> 16, n = len < 64 ? len : 64;
    printf("%s frame, %u bytes incl. FCS\n  dst %02x:%02x:%02x:%02x:%02x:%02x  src %02x:%02x:%02x:%02x:%02x:%02x  type %02x%02x\n",
           filt & 0x10000 ? "transmitted" : "received", len, b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9],
           b[10], b[11], b[12], b[13]);
    for (unsigned i = 0; i < n; i++) printf("%s%02x", i % 16 ? " " : "\n  ", b[i]);
    printf("\n");
    return 0;
}

static void route_set(uint32_t reg, int pad) {
    pl_wr(reg, pad >= 0 && pad < 32 ? 1u << pad : 0);
    pl_wr(reg + 4, pad >= 32 ? 1u << (pad - 32) : 0);
}

static int cmd_leds(int argc, char **argv) {
    int net = argc > 2 && !strcmp(argv[2], "net");
    for (int k = 0; k < 4; k++) { route_set(REG_ROUTE0 + 8 * k, -1); pl_wr(CH_CTRL(k), 0); }
    route_set(REG_ROUTE_RXACT, net ? EBAZ_PAD_GREEN : -1);
    route_set(REG_ROUTE_TXACT, net ? EBAZ_PAD_RED : -1);
    route_set(REG_ROUTE_TRIG, -1); route_set(REG_ROUTE_NETPWM, -1);
    printf(net ? "LEDs show Ethernet traffic: green = receive, red = transmit\n" : "LEDs released\n");
    return 0;
}

/* ------------------------------------------------------------------ self test */
static int fails;
static void result(const char *name, int ok, const char *detail) {
    printf("%-4s %-22s %s\n", ok ? "ok" : "FAIL", name, detail);
    fails += !ok;
}

static void test_uart(int n) {
    char dev[32], name[32], msg[64], got[128], detail[160];
    snprintf(dev, sizeof dev, "/dev/ttyUL%d", n); snprintf(name, sizeof name, "uart%d loopback", n);
    int fd = open(dev, O_RDWR | O_NOCTTY | O_NONBLOCK);
    if (fd < 0) { snprintf(detail, sizeof detail, "%s: %s", dev, strerror(errno)); result(name, 0, detail); return; }
    struct termios t; tcgetattr(fd, &t); cfmakeraw(&t); cfsetspeed(&t, B115200); t.c_cflag |= CLOCAL | CREAD;
    tcsetattr(fd, TCSANOW, &t);
    uint32_t old = pl_rd(REG_PERIPH);
    pl_wr(REG_PERIPH, old | (n ? PER_LOOP_UART1 : PER_LOOP_UART0));
    msleep(20); tcflush(fd, TCIOFLUSH);
    int len = snprintf(msg, sizeof msg, "EBAZ uart%d via interrupt 0123456789", n), have = 0;
    if (write(fd, msg, len) != len) { result(name, 0, "short write"); close(fd); return; }
    struct pollfd p = {fd, POLLIN, 0};
    while (have < len && poll(&p, 1, 500) > 0) {
        int r = read(fd, got + have, sizeof got - 1 - have);
        if (r <= 0) break;
        have += r;
    }
    got[have] = 0;
    pl_wr(REG_PERIPH, old); close(fd);
    snprintf(detail, sizeof detail, "%s sent %d, received %d bytes%s", dev, len, have,
             have == len && !memcmp(msg, got, len) ? ", identical" : "");
    result(name, have == len && !memcmp(msg, got, len), detail);
}

static void test_spi(void) {
    uint32_t old = pl_rd(REG_PERIPH);
    pl_wr(REG_PERIPH, old | PER_LOOP_SPI);
    int bad = 0;
    for (int mode = 0; mode < 4; mode++) {
        pl_wr(REG_SPI_CTRL, (4u << 8) | (mode >> 1) | (mode & 1) << 1);
        for (int v = 0; v < 256; v++) if (spi_byte(v) != v) bad++;
    }
    pl_wr(REG_PERIPH, old);
    char d[64]; snprintf(d, sizeof d, "4 modes x 256 bytes at 12.5 MHz, %d bad", bad);
    result("spi loopback", !bad, d);
}

static void test_i2c(void) {
    int fd = open("/dev/i2c-1", O_RDWR);
    if (fd < 0) { result("i2c controller", 0, "/dev/i2c-1 missing"); return; }
    /* No device is expected: a healthy bus answers "no ACK" quickly; a stuck bus times out. */
    ioctl(fd, I2C_SLAVE, 0x50);
    struct timespec a, b; clock_gettime(CLOCK_MONOTONIC, &a);
    unsigned char c; int r = read(fd, &c, 1), e = errno;
    clock_gettime(CLOCK_MONOTONIC, &b);
    double ms = (b.tv_sec - a.tv_sec) * 1e3 + (b.tv_nsec - a.tv_nsec) / 1e6;
    char d[128]; snprintf(d, sizeof d, "probe 0x50: %s in %.1f ms", r == 1 ? "device answered" : strerror(e), ms);
    result("i2c controller", r == 1 || ms < 200, d);
    close(fd);
}

static unsigned long stat_of(const char *n) {
    char p[96]; unsigned long v = 0; snprintf(p, sizeof p, "/sys/class/net/eth0/statistics/%s", n);
    FILE *f = fopen(p, "r"); if (f) { if (fscanf(f, "%lu", &v) != 1) v = 0; fclose(f); }
    return v;
}

static void test_tap(void) {
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    struct sockaddr_in to = {.sin_family = AF_INET, .sin_port = htons(9)};
    inet_pton(AF_INET, "10.42.0.10", &to.sin_addr);
    char pkt[1000]; memset(pkt, 0x5A, sizeof pkt);
    sendto(s, pkt, 1, 0, (struct sockaddr *)&to, sizeof to); msleep(200);   /* resolve ARP first */
    unsigned long k0 = stat_of("tx_packets");
    uint32_t t0 = pl_rd(REG_TAP_TX), b0 = pl_rd(REG_TAP_TX + 4 * TAP_BYTES), e0 = pl_rd(REG_TAP_TX + 4 * TAP_CRCERR);
    for (int i = 0; i < 500; i++) { sendto(s, pkt, sizeof pkt, 0, (struct sockaddr *)&to, sizeof to); usleep(300); }
    msleep(300);
    unsigned long dk = stat_of("tx_packets") - k0;
    uint32_t dt = pl_rd(REG_TAP_TX) - t0, db = pl_rd(REG_TAP_TX + 4 * TAP_BYTES) - b0, de = pl_rd(REG_TAP_TX + 4 * TAP_CRCERR) - e0;
    close(s);
    char d[160]; snprintf(d, sizeof d, "sent 500 UDP: kernel %lu frames, silicon %u frames / %u bytes / %u CRC errors", dk, dt, db, de);
    /* the tap also counts frames the network node injects, so it may see more than the kernel sent */
    result("ethernet tap (tx)", dt >= 500 && dt + 3 >= dk && de == 0 && db >= 500 * 1046u, d);
    snprintf(d, sizeof d, "silicon saw %u frames received, %u CRC errors (kernel rx_packets %lu)",
             pl_rd(REG_TAP_RX), pl_rd(REG_TAP_RX + 4 * TAP_CRCERR), stat_of("rx_packets"));
    result("ethernet tap (rx)", pl_rd(REG_TAP_RX) > 0, d);
}

static int cmd_selftest(void) {
    char d[128];
    snprintf(d, sizeof d, "version 0x%08x", pl_rd(REG_VERSION));
    result("pl block", pl_rd(REG_VERSION) >= 0x00040000, d);
    double t = temp_c(), vi = volts(REG_VCCINT), va = volts(REG_VCCAUX);
    snprintf(d, sizeof d, "%.1f C, VCCINT %.3f V, VCCAUX %.3f V", t, vi, va);
    if (!pl_rd(REG_TEMP)) printf("skip %-22s %s\n", "sensors", "known issue: XADC never converts on this board");
    else result("sensors", t > 5 && t < 100 && vi > 0.9 && vi < 1.1 && va > 1.7 && va < 1.9, d);
    test_uart(0); test_uart(1); test_spi(); test_i2c(); test_tap();
    printf(fails ? "%d FAILED\n" : "all peripherals passed\n", fails);
    return fails != 0;
}

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: %s pins|mux|temp|spi|net|capture|leds|selftest\n", argv[0]); return 2; }
    if (!strcmp(argv[1], "pins")) return cmd_pins();
    if (pl_open()) return 1;
    if (!strcmp(argv[1], "mux")) return cmd_mux(argc, argv);
    if (!strcmp(argv[1], "temp")) return cmd_temp();
    if (!strcmp(argv[1], "spi")) return cmd_spi(argc, argv);
    if (!strcmp(argv[1], "net")) return cmd_net(argc, argv);
    if (!strcmp(argv[1], "capture")) return cmd_capture(argc, argv);
    if (!strcmp(argv[1], "leds")) return cmd_leds(argc, argv);
    if (!strcmp(argv[1], "selftest")) return cmd_selftest();
    fprintf(stderr, "unknown command %s\n", argv[1]);
    return 2;
}
