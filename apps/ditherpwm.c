/* ditherpwm: drive the PL dithered-PWM channels from Linux with floating-point duty values.
 *
 *   ditherpwm info
 *   ditherpwm set <ch 0-3> <duty 0..1> [res=N] [nodither] [pads=green,red,d3-19,17,...|none]
 *   ditherpwm test                    requested float vs. hardware-measured duty, dither on/off
 *   ditherpwm breathe <seconds>       gamma-corrected float "breathing" on both LEDs
 *
 * Pads: "green"/"red" LEDs, a pad number 0-43, or d<1-3>-<connector pin> (e.g. d3-19).
 * Build/run from the VM:  python tools\ebaz.py run ditherpwm test
 */
#include <time.h>
#include "ebaz_pl.h"

static void msleep(int ms) { struct timespec t = {ms / 1000, (ms % 1000) * 1000000L}; nanosleep(&t, NULL); }

/* Duty actually produced by the hardware over the last complete meter window. */
static double measured(int ch) { return (double)pl_rd(CH_MEAS(ch)) / EBAZ_WIN_CYC; }
static void settle(void) { msleep(450); }    /* > 3 meter windows so the reading is entirely new data */

static void route(int ch, const uint32_t *mask) {
    pl_wr(REG_ROUTE0 + 8 * ch, mask[0]);
    pl_wr(REG_ROUTE0 + 8 * ch + 4, mask[1]);
}

static int parse_pads(const char *list, uint32_t mask[2]) {
    mask[0] = mask[1] = 0;
    if (!strcmp(list, "none")) return 0;
    char buf[128]; strncpy(buf, list, sizeof buf - 1); buf[sizeof buf - 1] = 0;
    for (char *tok = strtok(buf, ","); tok; tok = strtok(NULL, ",")) {
        int p = pad_from_name(tok);
        if (p < 0) { fprintf(stderr, "bad pad '%s'\n", tok); return -1; }
        mask[p / 32] |= 1u << (p % 32);
    }
    return 0;
}

static int cmd_info(void) {
    printf("ID 0x%08x  version 0x%08x\n", pl_rd(REG_ID), pl_rd(REG_VERSION));
    uint32_t c0 = pl_rd(REG_CYCLES); msleep(100); uint32_t c1 = pl_rd(REG_CYCLES);
    printf("cycle counter runs at %.3f MHz\n", (c1 - c0) / 0.1e6);
    for (int k = 0; k < 4; k++)
        printf("ch%d ctrl=%u duty=0x%07x (%.7f) res=%u measured=%.7f route=0x%03x_%08x\n", k, pl_rd(CH_CTRL(k)),
               pl_rd(CH_DUTY(k)), pl_rd(CH_DUTY(k)) / 16777216.0, pl_rd(CH_RES(k)), measured(k),
               pl_rd(REG_ROUTE0 + 8 * k + 4), pl_rd(REG_ROUTE0 + 8 * k));
    printf("pad levels: 0x%03x_%08x\n", pl_rd(REG_PAD_HI), pl_rd(REG_PAD_LO));
    return 0;
}

static int cmd_set(int argc, char **argv) {
    if (argc < 4) { fprintf(stderr, "usage: set <ch> <duty> [res=N] [nodither] [pads=...]\n"); return 2; }
    int ch = atoi(argv[2]);
    if (ch < 0 || ch > 3) { fprintf(stderr, "channel 0-3\n"); return 2; }
    float duty = strtof(argv[3], NULL);
    uint32_t ctrl = CTRL_EN | CTRL_DITHER, res = 10, mask[2];
    int have_pads = 0;
    for (int i = 4; i < argc; i++) {
        if (!strncmp(argv[i], "res=", 4)) res = (uint32_t)atoi(argv[i] + 4);
        else if (!strcmp(argv[i], "nodither")) ctrl &= ~CTRL_DITHER;
        else if (!strncmp(argv[i], "pads=", 5)) { if (parse_pads(argv[i] + 5, mask)) return 2; have_pads = 1; }
        else { fprintf(stderr, "unknown option %s\n", argv[i]); return 2; }
    }
    uint32_t q = duty_q24(duty);
    pl_wr(CH_RES(ch), res); pl_wr(CH_DUTY(ch), q); pl_wr(CH_CTRL(ch), ctrl);
    if (have_pads) route(ch, mask);
    printf("ch%d: float %.9f -> Q0.24 0x%07x, %u-bit PWM (%.1f kHz), dither %s\n", ch, duty, q, res,
           EBAZ_FCLK_HZ / (double)(1u << res) / 1e3, (ctrl & CTRL_DITHER) ? "on" : "off");
    settle();
    double m = measured(ch);
    printf("hardware measured duty %.9f (requested %.9f, error %+.2e)\n", m, (double)q / 16777216.0,
           m - (double)q / 16777216.0);
    return 0;
}

static int cmd_test(void) {
    static const float duties[] = {0.0f, 1e-6f, 1.0f / 3.0f, 0.123456789f, 0.5f, 0.7071068f, 0.999999f, 1.0f};
    static const unsigned resolutions[] = {6, 10};
    int fails = 0;
    printf("%-12s %-4s %-6s %-10s %-10s %s\n", "duty(float)", "res", "dith", "requested", "measured", "err(cycles)");
    pl_wr(CH_CTRL(0), 0);
    for (unsigned r = 0; r < 2; r++)
        for (unsigned d = 0; d < sizeof duties / sizeof *duties; d++) {
            uint32_t q = duty_q24(duties[d]);
            pl_wr(CH_RES(0), resolutions[r]); pl_wr(CH_DUTY(0), q); pl_wr(CH_CTRL(0), CTRL_EN | CTRL_DITHER);
            settle();
            uint32_t m = pl_rd(CH_MEAS(0));
            long err = (long)m - (long)q;
            int ok = labs(err) <= 2; fails += !ok;
            printf("%-12.9f %-4u %-6s %-10.7f %-10.7f %+ld %s\n", duties[d], resolutions[r], "on",
                   q / 16777216.0, m / EBAZ_WIN_CYC, err, ok ? "ok" : "FAIL");
        }
    /* Without dither the same request is quantised to the PWM resolution. */
    for (unsigned d = 2; d < 5; d++) {
        uint32_t q = duty_q24(duties[d]);
        pl_wr(CH_RES(0), 6); pl_wr(CH_DUTY(0), q); pl_wr(CH_CTRL(0), CTRL_EN);
        settle();
        double m = measured(0), want = floor((double)q / 16777216.0 * 64.0) / 64.0;
        int ok = fabs(m - want) < 1e-6; fails += !ok;
        printf("%-12.9f %-4u %-6s %-10.7f %-10.7f (quantised to 1/64) %s\n", duties[d], 6u, "off",
               q / 16777216.0, m, ok ? "ok" : "FAIL");
    }
    pl_wr(CH_CTRL(0), 0);
    printf(fails ? "%d FAILED\n" : "all passed\n", fails);
    return fails != 0;
}

static int cmd_breathe(int argc, char **argv) {
    double secs = argc > 2 ? atof(argv[2]) : 10.0, period = 2.0;
    uint32_t green[2] = {0, 1u << (EBAZ_PAD_GREEN - 32)}, red[2] = {0, 1u << (EBAZ_PAD_RED - 32)};
    for (int k = 0; k < 2; k++) { pl_wr(CH_RES(k), 10); pl_wr(CH_CTRL(k), CTRL_EN | CTRL_DITHER); }
    route(0, green); route(1, red);
    struct timespec t0, t; clock_gettime(CLOCK_MONOTONIC, &t0);
    unsigned long frames = 0;
    for (;;) {
        clock_gettime(CLOCK_MONOTONIC, &t);
        float el = (float)((t.tv_sec - t0.tv_sec) + (t.tv_nsec - t0.tv_nsec) / 1e9);
        if (el >= secs) break;
        float ph = 2.0f * (float)M_PI * el / (float)period;
        float x = 0.5f - 0.5f * cosf(ph);                 /* 0..1 triangle-ish breathing */
        float y = 0.5f + 0.5f * cosf(ph);                 /* opposite phase */
        pl_wr(CH_DUTY(0), duty_q24(powf(x, 2.2f)));       /* gamma 2.2 so it looks linear to the eye */
        pl_wr(CH_DUTY(1), duty_q24(powf(y, 2.2f)));
        frames++; msleep(5);
    }
    printf("breathed %.1f s, %lu updates (%.0f/s); green=%.4f red=%.4f of full duty at the end\n", secs, frames,
           frames / secs, measured(0), measured(1));
    for (int k = 0; k < 2; k++) pl_wr(CH_CTRL(k), 0);
    uint32_t none[2] = {0, 0}; route(0, none); route(1, none);
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: %s info|set|test|breathe ...\n", argv[0]); return 2; }
    if (pl_open()) return 1;
    if (!strcmp(argv[1], "info")) return cmd_info();
    if (!strcmp(argv[1], "set")) return cmd_set(argc, argv);
    if (!strcmp(argv[1], "test")) return cmd_test();
    if (!strcmp(argv[1], "breathe")) return cmd_breathe(argc, argv);
    fprintf(stderr, "unknown command %s\n", argv[1]);
    return 2;
}
