#define _DEFAULT_SOURCE
#include "witness.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>

uint32_t w_crc32(const void *p, size_t n) {
    const uint8_t *b = p;
    uint32_t c = 0xFFFFFFFFu;
    for (size_t i = 0; i < n; i++) {
        c ^= b[i];
        for (int k = 0; k < 8; k++) c = (c & 1) ? ((c >> 1) ^ 0xEDB88320u) : (c >> 1);
    }
    return ~c;
}

uint64_t w_fold(uint64_t h, uint64_t x) {
    uint64_t t = h ^ x;
    t = (t << 13) | (t >> 51);
    t += 0x9E3779B97F4A7C15ull;
    return t ^ (t >> 29);
}

uint64_t w_fold_rec(uint64_t h, const struct w_record *r) {
    uint64_t meta = ((uint64_t)r->id << 12) | ((uint64_t)r->tag << 4) | r->flags;
    return w_fold(w_fold(h, r->cyc), meta);
}

static uint64_t rd64(const uint8_t *p) {
    uint64_t v = 0;
    for (int i = 7; i >= 0; i--) v = (v << 8) | p[i];
    return v;
}
static uint32_t rd32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static uint16_t rd16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }

int w_parse_report(const uint8_t *b, struct w_report *r) {
    if (memcmp(b, "W1TN", 4) != 0) return -1;
    if (w_crc32(b, 152) != rd32(b + 152)) return -2;
    r->total  = rd64(b + 8);
    r->htotal = rd64(b + 16);
    r->hbase  = rd64(b + 24);
    r->head   = rd32(b + 32);
    r->len    = rd32(b + 36);
    r->ordv   = rd16(b + 40);
    r->balv   = rd16(b + 42);
    r->nest   = rd16(b + 44);
    r->dlv    = rd32(b + 48);
    r->uptime = rd64(b + 56);
    for (int i = 0; i < 16; i++) r->cnt[i] = rd16(b + 64 + 2 * i);
    for (int i = 0; i < 4; i++) {
        r->imin[i]  = rd16(b + 96 + 8 * i);
        r->imax[i]  = rd16(b + 98 + 8 * i);
        r->iviol[i] = rd16(b + 100 + 8 * i);
    }
    r->crc = rd32(b + 152);
    return 0;
}

int w_parse_record(const uint8_t *b, struct w_record *r) {
    r->cyc   = rd64(b);
    r->id    = b[8] & 0x0F;
    r->flags = b[8] >> 4;
    r->tag   = b[9];
    return 0;
}

int w_verify(const struct w_report *r, const struct w_record *recs, size_t n,
             char *why, size_t why_len) {
    if (n != r->len) { snprintf(why, why_len, "window %zu != reported %u", n, r->len); return -1; }
    if (r->len > W_DEPTH) { snprintf(why, why_len, "window overflows the ring"); return -1; }

    uint64_t h = r->hbase;
    for (size_t i = 0; i < n; i++) {
        if (i && recs[i].cyc <= recs[i - 1].cyc) {
            snprintf(why, why_len, "record %zu is not monotone", i);
            return -1;
        }
        h = w_fold_rec(h, &recs[i]);
    }
    if (h != r->htotal) { snprintf(why, why_len, "chain %016llx != %016llx",
                                   (unsigned long long)h, (unsigned long long)r->htotal); return -1; }
    if (r->ordv) { snprintf(why, why_len, "order contract violated %u times", r->ordv); return -1; }
    if (r->balv) { snprintf(why, why_len, "balance contract violated %u times", r->balv); return -1; }
    if (r->nest) { snprintf(why, why_len, "critical section left open (mask %04x)", r->nest); return -1; }
    if (r->dlv)  { snprintf(why, why_len, "deadline missed %u times", r->dlv); return -1; }
    return 0;
}

#ifndef W_NO_MAIN

static int read_exact(int fd, uint8_t *b, size_t n) {
    size_t got = 0;
    while (got < n) {
        ssize_t k = read(fd, b + got, n - got);
        if (k <= 0) { if (k < 0 && errno == EINTR) continue; return -1; }
        got += (size_t)k;
    }
    return 0;
}

static int open_src(const char *src, int *interactive) {
    if (strcmp(src, "-") == 0) { *interactive = 0; return 0; }
    int fd = open(src, O_RDWR | O_NOCTTY);
    if (fd < 0) return -1;
    struct termios t;
    if (tcgetattr(fd, &t) == 0) {
        cfmakeraw(&t);
        cfsetispeed(&t, B115200);
        cfsetospeed(&t, B115200);
        t.c_cflag &= ~(tcflag_t)(CSTOPB | PARENB | CRTSCTS);
        t.c_cflag |= CLOCAL | CREAD;
        if (tcsetattr(fd, TCSANOW, &t) != 0) { close(fd); return -1; }
        *interactive = 1;
    } else {
        *interactive = 0;
    }
    return fd;
}

static int req(int fd, const uint8_t *b, size_t n) { return write(fd, b, n) == (ssize_t)n ? 0 : -1; }

static int capture(int fd, int interactive, struct w_report *r,
                   struct w_record **out, size_t *nout, int verbose) {
    uint8_t buf[W_REPORT_LEN];
    if (interactive) {
        if (req(fd, (const uint8_t *)"P", 1)) return -1;
    }
    if (read_exact(fd, buf, W_REPORT_LEN)) { fprintf(stderr, "short report\n"); return -1; }
    int rc = w_parse_report(buf, r);
    if (rc) { fprintf(stderr, "report rejected (%d)\n", rc); return -1; }

    size_t n = r->len;
    struct w_record *recs = calloc(n ? n : 1, sizeof *recs);
    if (!recs) return -1;

    if (interactive) {
        uint8_t q[5] = { 'R', (uint8_t)(r->head >> 8), (uint8_t)r->head,
                         (uint8_t)(n >> 8), (uint8_t)n };
        if (req(fd, q, sizeof q)) { free(recs); return -1; }
        uint8_t h[4];
        if (read_exact(fd, h, 4)) { free(recs); return -1; }
        if (h[0] != 'D') { fprintf(stderr, "dump header %02x\n", h[0]); free(recs); return -1; }
        n = (size_t)((h[2] << 8) | h[3]);
        for (size_t i = 0; i < n; i++) {
            uint8_t b[W_REC_LEN];
            if (read_exact(fd, b, W_REC_LEN)) { free(recs); return -1; }
            w_parse_record(b, &recs[i]);
        }
        uint8_t k[4];
        if (read_exact(fd, k, 4)) { free(recs); return -1; }
    } else {
        uint8_t h[4];
        if (read_exact(fd, h, 4)) { free(recs); return -1; }
        size_t m = (size_t)((h[2] << 8) | h[3]);
        if (m > n) { fprintf(stderr, "capture holds %zu records, report says %zu\n", m, n); free(recs); return -1; }
        for (size_t i = 0; i < m; i++) {
            uint8_t b[W_REC_LEN];
            if (read_exact(fd, b, W_REC_LEN)) { free(recs); return -1; }
            w_parse_record(b, &recs[i]);
        }
        uint8_t k[4];
        if (read_exact(fd, k, 4)) { free(recs); return -1; }
        n = m;
    }
    (void)verbose;
    *out = recs;
    *nout = n;
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 3 || strcmp(argv[1], "verify") != 0) {
        fprintf(stderr,
                "usage: witness verify <device|-> [--json] [--dump]\n"
                "  <device>  request a report and a ring dump over the link\n"
                "  -         read a recorded capture from stdin (report, then dump frame)\n");
        return 2;
    }
    int json = 0, dump = 0;
    for (int i = 3; i < argc; i++) {
        if (!strcmp(argv[i], "--json")) json = 1;
        else if (!strcmp(argv[i], "--dump")) dump = 1;
        else { fprintf(stderr, "unknown flag %s\n", argv[i]); return 2; }
    }

    int interactive = 0;
    int fd = open_src(argv[2], &interactive);
    if (fd < 0) { fprintf(stderr, "%s: %s\n", argv[2], strerror(errno)); return 2; }

    struct w_report r;
    struct w_record *recs = NULL;
    size_t n = 0;
    if (capture(fd, interactive, &r, &recs, &n, 0)) return 1;

    char why[128] = "ok";
    int rc = w_verify(&r, recs, n, why, sizeof why);

    if (dump) {
        for (size_t i = 0; i < n; i++)
            printf("%llu %u %u %u\n", (unsigned long long)recs[i].cyc,
                   recs[i].id, recs[i].flags, recs[i].tag);
    }

    if (json) {
        printf("{\"ok\":%s,\"total\":%llu,\"window\":%u,\"head\":%u,"
               "\"chain\":\"%016llx\",\"base\":\"%016llx\","
               "\"order\":%u,\"balance\":%u,\"deadline\":%u,\"nest\":%u,\"why\":\"%s\"}\n",
               rc ? "false" : "true", (unsigned long long)r.total, r.len, r.head,
               (unsigned long long)r.htotal, (unsigned long long)r.hbase,
               r.ordv, r.balv, r.dlv, r.nest, why);
    } else {
        printf("events   %llu\n", (unsigned long long)r.total);
        printf("window   %u at %u\n", r.len, r.head);
        printf("chain    %016llx\n", (unsigned long long)r.htotal);
        printf("base     %016llx\n", (unsigned long long)r.hbase);
        printf("order    %u\nbalance  %u\ndeadline %u\nopen     %04x\n",
               r.ordv, r.balv, r.dlv, r.nest);
        printf("%s: %s\n", rc ? "REJECT" : "ACCEPT", why);
    }
    free(recs);
    return rc ? 1 : 0;
}
#endif
