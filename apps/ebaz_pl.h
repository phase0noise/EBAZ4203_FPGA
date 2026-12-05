/* EBAZ4203 PL peripheral block (platform/rtl/ebaz_pl.v) as seen from Linux.
 * Maps the AXI-Lite window through /dev/mem. Keep in step with the register map in the RTL. */
#ifndef EBAZ_PL_H
#define EBAZ_PL_H
#include <fcntl.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#define EBAZ_PL_BASE   0x43C00000u
#define EBAZ_PL_ID     0xEBA24203u
#define EBAZ_FCLK_HZ   125000000.0
#define EBAZ_WIN_CYC   16777216.0          /* meter window, 2^24 cycles = 134 ms */
#define EBAZ_NPADS     44
#define EBAZ_PAD_GREEN 42
#define EBAZ_PAD_RED   43

enum {
    REG_ID = 0x00, REG_VERSION = 0x04, REG_SCRATCH = 0x08, REG_CYCLES = 0x0C,
    REG_CH0 = 0x10,                        /* +0x10*k: CTRL, DUTY, RES, MEAS */
    REG_ROUTE0 = 0x50,                     /* +8*k: LO (pads 0-31), +4: HI (pads 32-43) */
    REG_INV_LO = 0x70, REG_INV_HI = 0x74, REG_PAD_LO = 0x78, REG_PAD_HI = 0x7C,
    REG_ROUTE_RXACT = 0x80, REG_ROUTE_TXACT = 0x88, REG_PERIPH = 0x90,
    REG_ROUTE_TRIG = 0xC0, REG_ROUTE_NETPWM = 0xC8,
    REG_SPI_CTRL = 0xA0, REG_SPI_CS = 0xA4, REG_SPI_DATA = 0xA8, REG_SPI_STATUS = 0xAC,
    REG_TEMP = 0xB0, REG_VCCINT = 0xB4, REG_VCCAUX = 0xB8, REG_VCCBRAM = 0xBC,
    REG_TAP_CTRL = 0x100, REG_TAP_FILTER = 0x104, REG_TAP_STATUS = 0x108,
    REG_TAP_RX = 0x110, REG_TAP_TX = 0x140, REG_TAP_CAP = 0x180,
};
/* order of the ten tap counters at REG_TAP_RX / REG_TAP_TX */
enum { TAP_FRAMES, TAP_BYTES, TAP_CRCERR, TAP_BCAST, TAP_MCAST, TAP_ARP, TAP_IPV4, TAP_IPV6, TAP_MAXLEN, TAP_LASTLEN, TAP_N };
/* REG_PERIPH bits */
#define PER_UART0      0x001u
#define PER_UART1      0x002u
#define PER_I2C        0x004u
#define PER_SPI        0x008u
#define PER_LOOP_UART0 0x100u
#define PER_LOOP_UART1 0x200u
#define PER_LOOP_SPI   0x800u
#define CH_CTRL(k) (REG_CH0 + 0x10 * (k) + 0x0)
#define CH_DUTY(k) (REG_CH0 + 0x10 * (k) + 0x4)
#define CH_RES(k)  (REG_CH0 + 0x10 * (k) + 0x8)
#define CH_MEAS(k) (REG_CH0 + 0x10 * (k) + 0xC)
#define CTRL_EN     1u
#define CTRL_DITHER 2u

static volatile uint32_t *ebaz_pl;

static inline uint32_t pl_rd(uint32_t off) { return ebaz_pl[off / 4]; }
static inline void pl_wr(uint32_t off, uint32_t v) { ebaz_pl[off / 4] = v; }

/* Returns 0 on success. Fails loudly if the bitstream is not ours (wrong ID). */
static int pl_open(void) {
    int fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) { perror("open /dev/mem"); return -1; }
    void *p = mmap(NULL, 0x1000, PROT_READ | PROT_WRITE, MAP_SHARED, fd, EBAZ_PL_BASE);
    close(fd);
    if (p == MAP_FAILED) { perror("mmap"); return -1; }
    ebaz_pl = (volatile uint32_t *)p;
    uint32_t id = pl_rd(REG_ID);
    if (id != EBAZ_PL_ID) { fprintf(stderr, "PL block not found (ID 0x%08x, want 0x%08x)\n", id, EBAZ_PL_ID); return -1; }
    return 0;
}

/* float duty (0..1) -> Q0.24 register value. A float's 24-bit mantissa maps onto it exactly. */
static inline uint32_t duty_q24(float f) {
    if (!(f > 0.0f)) return 0;               /* also catches NaN */
    if (f >= 1.0f) return 0x1000000u;
    return (uint32_t)lrintf(f * 16777216.0f);
}

static inline double temp_c(void) { return pl_rd(REG_TEMP) * 503.975 / 65536.0 - 273.15; }
static inline double volts(uint32_t reg) { return pl_rd(reg) * 3.0 / 65536.0; }

/* One SPI byte; the master must already be configured (REG_SPI_CTRL). Returns -1 on timeout. */
static inline int spi_byte(uint8_t out) {
    pl_wr(REG_SPI_DATA, out);
    for (int i = 0; i < 100000; i++)
        if (!(pl_rd(REG_SPI_STATUS) & 1)) return (int)(pl_rd(REG_SPI_DATA) & 0xFF);
    return -1;
}

/* Header pad index (0..43) from "green", "red", a number, or "d<1-3>-<connector pin>". -1 if invalid. */
static inline int pad_from_name(const char *s) {
    static const int pins[14] = {5, 6, 7, 8, 9, 11, 13, 14, 15, 16, 17, 18, 19, 20};
    if (!strcmp(s, "green")) return EBAZ_PAD_GREEN;
    if (!strcmp(s, "red")) return EBAZ_PAD_RED;
    int d, pin;
    if (sscanf(s, "d%d-%d", &d, &pin) == 2 && d >= 1 && d <= 3)
        for (int i = 0; i < 14; i++) if (pins[i] == pin) return (d - 1) * 14 + i;
    char *end; long n = strtol(s, &end, 10);
    return (*s && !*end && n >= 0 && n < EBAZ_NPADS) ? (int)n : -1;
}
#endif
