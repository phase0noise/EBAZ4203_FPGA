/* webdash: the board's own web dashboard (single-threaded HTTP server on the direct link).
 *   webdash [listen-address]      default 10.42.0.20, port 80
 * No authentication: it is meant for the point-to-point development link only.
 */
#include <arpa/inet.h>
#include <ctype.h>
#include <linux/i2c-dev.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <termios.h>
#include <time.h>
#include "ebaz_pkt.h"
#include "webdash_html.h"                 /* generated from webdash.html: PAGE[] */

enum { LED_OFF, LED_NET, LED_MANUAL, LED_BREATHE, LED_PACKET, LED_MODES };
static const char *MODE[] = {"off", "net", "manual", "breathe", "packet"};
static int led_mode = LED_NET;
static event_t events[10]; static unsigned nevents;     /* latest hardware log entries, ring */
static float level[2] = {0.5f, 0.1f};
static struct { int fd; char buf[512]; int len; } uart[2];
static char capture_text[640];

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }

static void route_set(uint32_t reg, int pad) {
    pl_wr(reg, pad >= 0 && pad < 32 ? 1u << pad : 0);
    pl_wr(reg + 4, pad >= 32 ? 1u << (pad - 32) : 0);
}

static void leds_apply(void) {
    int pwm = led_mode == LED_MANUAL || led_mode == LED_BREATHE;
    route_set(REG_ROUTE_RXACT, led_mode == LED_NET ? EBAZ_PAD_GREEN : -1);
    route_set(REG_ROUTE_TXACT, led_mode == LED_NET ? EBAZ_PAD_RED : -1);
    route_set(REG_ROUTE_NETPWM, led_mode == LED_PACKET ? EBAZ_PAD_GREEN : -1);
    route_set(REG_ROUTE_TRIG, led_mode == LED_PACKET ? EBAZ_PAD_RED : -1);
    for (int k = 0; k < 2; k++) {
        route_set(REG_ROUTE0 + 8 * k, pwm ? EBAZ_PAD_GREEN + k : -1);
        pl_wr(CH_RES(k), 10);
        pl_wr(CH_CTRL(k), pwm ? CTRL_EN | CTRL_DITHER : 0);
        if (led_mode == LED_MANUAL) pl_wr(CH_DUTY(k), duty_q24(powf(level[k], 2.2f)));
    }
}

static void leds_animate(void) {
    if (led_mode != LED_BREATHE) return;
    float ph = (float)fmod(now(), 2.0) * (float)M_PI;
    pl_wr(CH_DUTY(0), duty_q24(powf(0.5f - 0.5f * cosf(ph), 2.2f)));
    pl_wr(CH_DUTY(1), duty_q24(powf(0.5f + 0.5f * cosf(ph), 2.2f)));
}

static void uart_open(int n) {
    char dev[24]; snprintf(dev, sizeof dev, "/dev/ttyUL%d", n);
    uart[n].fd = open(dev, O_RDWR | O_NOCTTY | O_NONBLOCK);
    if (uart[n].fd < 0) return;
    struct termios t; tcgetattr(uart[n].fd, &t); cfmakeraw(&t); cfsetspeed(&t, B115200); t.c_cflag |= CLOCAL | CREAD;
    tcsetattr(uart[n].fd, TCSANOW, &t);
}

static void uart_poll(void) {
    for (int n = 0; n < 2; n++) {
        char tmp[128]; int r;
        while (uart[n].fd >= 0 && (r = read(uart[n].fd, tmp, sizeof tmp)) > 0) {
            int over = uart[n].len + r - (int)sizeof uart[n].buf;
            if (over > 0) { memmove(uart[n].buf, uart[n].buf + over, uart[n].len - over); uart[n].len -= over; }
            memcpy(uart[n].buf + uart[n].len, tmp, r); uart[n].len += r;
        }
    }
}

static void capture_poll(void) {
    static int pending;
    uint32_t st = pl_rd(REG_TAP_STATUS);
    if (st & 2) { pending = 1; snprintf(capture_text, sizeof capture_text, "waiting for a matching frame..."); return; }
    if (!pending || !(st & 1)) return;
    pending = 0;
    uint8_t b[64]; for (int i = 0; i < 16; i++) { uint32_t v = pl_rd(REG_TAP_CAP + 4 * i); memcpy(b + 4 * i, &v, 4); }
    int len = st >> 16, n = len < 64 ? len : 64;
    int p = snprintf(capture_text, sizeof capture_text,
                     "%d bytes  dst %02x:%02x:%02x:%02x:%02x:%02x  src %02x:%02x:%02x:%02x:%02x:%02x  type %02x%02x\\n",
                     len, b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13]);
    for (int i = 0; i < n && p < (int)sizeof capture_text - 8; i++)
        p += snprintf(capture_text + p, sizeof capture_text - p, "%02x%s", b[i], i % 16 == 15 ? "\\n" : " ");
}

/* append formatted text to a bounded buffer */
static char out[24000]; static size_t used;
static void emit(const char *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    if (used < sizeof out) used += vsnprintf(out + used, sizeof out - used, fmt, ap);
    va_end(ap);
    if (used > sizeof out - 1) used = sizeof out - 1;
}
static void emit_json_str(const char *s, int n) {
    emit("\"");
    for (int i = 0; i < n; i++) {
        unsigned char c = s[i];
        if (c == '\n') emit("\\n");
        else if (c == '"' || c == '\\') emit("\\%c", c);
        else if (c < 32 || c > 126) { if (c != '\r') emit("\\u%04x", c); }
        else emit("%c", c);
    }
    emit("\"");
}

static void status_json(void) {
    double up = 0; char load[32] = "?"; long memfree = 0;
    FILE *f = fopen("/proc/uptime", "r"); if (f) { if (fscanf(f, "%lf", &up) != 1) up = 0; fclose(f); }
    f = fopen("/proc/loadavg", "r"); if (f) { if (fscanf(f, "%31s", load) != 1) load[0] = 0; fclose(f); }
    f = fopen("/proc/meminfo", "r");
    if (f) { char line[96]; while (fgets(line, sizeof line, f)) if (sscanf(line, "MemFree: %ld", &memfree) == 1) break; fclose(f); }
    emit("{\"uptime\":%.1f,\"load\":\"%s\",\"memfree\":%ld,\"temp\":%.2f,\"vccint\":%.4f,\"vccaux\":%.4f,", up, load,
         memfree, temp_c(), volts(REG_VCCINT), volts(REG_VCCAUX));
    emit("\"ledmode\":\"%s\",\"meas0\":%.7f,\"meas1\":%.7f,\"mux\":%u,\"padlo\":%u,\"padhi\":%u", MODE[led_mode],
         pl_rd(CH_MEAS(0)) / EBAZ_WIN_CYC, pl_rd(CH_MEAS(1)) / EBAZ_WIN_CYC, pl_rd(REG_PERIPH), pl_rd(REG_PAD_LO),
         pl_rd(REG_PAD_HI));
    for (int d = 0; d < 2; d++) {
        emit(",\"%s\":[", d ? "tx" : "rx");
        for (int i = 0; i < TAP_N; i++) emit("%s%u", i ? "," : "", pl_rd((d ? REG_TAP_TX : REG_TAP_RX) + 4 * i));
        emit("]");
    }
    emit(",\"hits\":[%u,%u,%u,%u]", pl_rd(PKT_RULE(0, RULE_HITS)), pl_rd(PKT_RULE(1, RULE_HITS)),
         pl_rd(PKT_RULE(2, RULE_HITS)), pl_rd(PKT_RULE(3, RULE_HITS)));
    uint32_t n = pl_rd(REG_LAT_COUNT);
    uint64_t sum = pl_rd(REG_LAT_SUM_LO) | (uint64_t)pl_rd(REG_LAT_SUM_HI) << 32;
    emit(",\"lat\":[%u,%.2f,%.2f,%.2f,%.2f]", n, CYC_US(pl_rd(REG_LAT_LAST)), n ? CYC_US(pl_rd(REG_LAT_MIN)) : 0.0,
         n ? CYC_US((double)sum / n) : 0.0, CYC_US(pl_rd(REG_LAT_MAX)));
    emit(",\"netcmd\":[%u,%.6f]", pl_rd(REG_NET_CMDS), pl_rd(REG_NET_DUTY) / 16777216.0);
    emit(",\"events\":[");
    for (unsigned i = 0; i < 10 && i < nevents; i++) {           /* newest first */
        const event_t *e = &events[(nevents - 1 - i) % 10];
        emit("%s[%.6f,%u,%u,%u,\"%u.%u.%u.%u\"]", i ? "," : "", e->time / EBAZ_FCLK_HZ, e->rule, e->tx, e->len,
             e->tag >> 24, e->tag >> 16 & 255, e->tag >> 8 & 255, e->tag & 255);
    }
    emit("]");
    emit(",\"node\":[%u,%u,%u,%u,%u,%u,%u,%.3f]", pl_rd(0x600), pl_rd(0x614), pl_rd(0x618), pl_rd(0x61C), pl_rd(0x620),
         pl_rd(0x62C), pl_rd(0x624) + pl_rd(0x628), pl_rd(0x630) / 125.0);
    emit(",\"cap\":\"%s\"", capture_text);          /* contains only hex, spaces and \n escapes */
    emit(",\"uart0\":"); emit_json_str(uart[0].buf, uart[0].len);
    emit(",\"uart1\":"); emit_json_str(uart[1].buf, uart[1].len);
    emit("}");
}

static void url_decode(char *s) {
    char *w = s;
    for (; *s; s++, w++) {
        if (*s == '%' && isxdigit((unsigned char)s[1]) && isxdigit((unsigned char)s[2])) {
            char h[3] = {s[1], s[2], 0}; *w = (char)strtol(h, NULL, 16); s += 2;
        } else *w = *s == '+' ? ' ' : *s;
    }
    *w = 0;
}

static float unit(const char *v) { float f = strtof(v, NULL); return f > 1 ? 1 : f > 0 ? f : 0; }

static void do_set(char *query) {
    char msg[1200] = ""; int tx_dir = 0;
    for (char *save, *kv = strtok_r(query, "&", &save); kv; kv = strtok_r(NULL, "&", &save)) {
        char *v = strchr(kv, '='); if (!v) continue;
        *v++ = 0; url_decode(v);
        if (!strcmp(kv, "led")) { for (int m = 0; m < LED_MODES; m++) if (!strcmp(v, MODE[m])) led_mode = m; leds_apply(); }
        else if (!strcmp(kv, "pkt")) { pkt_arm_defaults(); nevents = 0; }
        else if (!strcmp(kv, "node")) pl_wr(0x600, !strcmp(v, "on") ? 0x7B : 0);
        else if (!strcmp(kv, "green")) { level[0] = unit(v); leds_apply(); }
        else if (!strcmp(kv, "red")) { level[1] = unit(v); leds_apply(); }
        else if (!strcmp(kv, "mux")) pl_wr(REG_PERIPH, strtoul(v, NULL, 10) & 0xB0F);
        else if (!strcmp(kv, "clear")) pl_wr(REG_TAP_CTRL, 1);
        else if (!strcmp(kv, "dir")) tx_dir = !strcmp(v, "tx");
        else if (!strcmp(kv, "capture")) {
            pl_wr(REG_TAP_FILTER, (strtoul(v, NULL, 16) & 0xFFFF) | (tx_dir ? 0x10000 : 0)); pl_wr(REG_TAP_CTRL, 2);
            capture_poll();
        } else if ((!strcmp(kv, "u0") || !strcmp(kv, "u1"))) {
            int n = kv[1] - '0';
            if (uart[n].fd >= 0 && write(uart[n].fd, v, strlen(v)) < 0) snprintf(msg, sizeof msg, "uart%d busy", n);
        } else if (!strcmp(kv, "spi")) {
            int p = snprintf(msg, sizeof msg, "SPI mode 0, 1 MHz. rx:");
            pl_wr(REG_SPI_CTRL, 62u << 8); pl_wr(REG_SPI_CS, 1);
            for (const char *s = v; s[0] && s[1] && p < 1000; s += 2) {
                while (*s == ' ') s++;
                if (!isxdigit((unsigned char)s[0]) || !isxdigit((unsigned char)s[1])) break;
                char h[3] = {s[0], s[1], 0};
                p += snprintf(msg + p, sizeof msg - p, " %02x", spi_byte((uint8_t)strtol(h, NULL, 16)));
            }
            pl_wr(REG_SPI_CS, 0);
        } else if (!strcmp(kv, "i2cscan")) {
            int fd = open("/dev/i2c-1", O_RDWR), found = 0;
            int p = snprintf(msg, sizeof msg, "I2C bus 1:");
            double t0 = now();
            for (int a = 0x08; fd >= 0 && a < 0x78 && now() - t0 < 3.0; a++) {
                unsigned char c;
                if (ioctl(fd, I2C_SLAVE, a) == 0 && read(fd, &c, 1) == 1 && p < 1000)
                    { p += snprintf(msg + p, sizeof msg - p, " 0x%02x", a); found++; }
            }
            if (!found) snprintf(msg + p, sizeof msg - p, fd < 0 ? " no /dev/i2c-1" : " no devices answered");
            if (fd >= 0) close(fd);
        }
    }
    emit("{\"msg\":"); emit_json_str(msg, strlen(msg)); emit("}");
}

static void send_all(int c, const char *p, size_t n) {
    while (n) { ssize_t w = send(c, p, n, 0); if (w <= 0) return; p += w; n -= w; }
}

static void serve(int c) {
    struct timeval tv = {0, 500000};
    setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv); setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
    char req[2048]; int n = 0, r;
    while (n < (int)sizeof req - 1 && (r = recv(c, req + n, sizeof req - 1 - n, 0)) > 0) {
        n += r; req[n] = 0; if (strstr(req, "\r\n\r\n")) break;
    }
    req[n] = 0;
    char path[1024];
    if (sscanf(req, "GET %1023s", path) != 1) return;
    const char *body = out, *type = "application/json", *code = "200 OK";
    size_t len;
    used = 0;
    if (!strcmp(path, "/")) { body = PAGE; len = strlen(PAGE); type = "text/html; charset=utf-8"; }
    else if (!strcmp(path, "/api/status")) { status_json(); len = used; }
    else if (!strncmp(path, "/api/set?", 9)) { do_set(path + 9); len = used; }
    else { body = "not found"; len = 9; type = "text/plain"; code = "404 Not Found"; }
    char head[256];
    int h = snprintf(head, sizeof head, "HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %zu\r\n"
                     "Cache-Control: no-store\r\nConnection: close\r\n\r\n", code, type, len);
    send_all(c, head, h); send_all(c, body, len);
}

int main(int argc, char **argv) {
    const char *addr = argc > 1 ? argv[1] : "10.42.0.20";
    if (pl_open()) return 1;
    signal(SIGPIPE, SIG_IGN);
    int s = socket(AF_INET, SOCK_STREAM, 0), one = 1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons(80)};
    if (inet_pton(AF_INET, addr, &a.sin_addr) != 1) { fprintf(stderr, "bad address\n"); return 2; }
    if (bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 8)) { perror("bind/listen"); return 1; }
    uart_open(0); uart_open(1); pkt_arm_defaults(); leds_apply();
    printf("dashboard on http://%s/\n", addr); fflush(stdout);
    for (;;) {
        struct pollfd p = {s, POLLIN, 0};
        if (poll(&p, 1, led_mode == LED_BREATHE ? 5 : 20) > 0) { int c = accept(s, NULL, NULL); if (c >= 0) { serve(c); close(c); } }
        leds_animate(); uart_poll(); capture_poll();
        event_t e; for (int i = 0; i < 16 && pkt_event(&e); i++) events[nevents++ % 10] = e;
    }
}
