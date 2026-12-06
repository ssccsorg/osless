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
        r->iwarn[i] = rd16(b + 102 + 8 * i);
        r->wbud[i]  = rd16(b + 144 + 2 * i);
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

static const char *jkey(const char *t, const char *k) {
    const char *p = t;
    while ((p = strstr(p, k)) != NULL) {
        const char *q = p + strlen(k);
        while (*q == ' ' || *q == '\t' || *q == '\n' || *q == '\r') q++;
        if (*q == ':') return q + 1;
        p = q;
    }
    return NULL;
}

static int jnum(const char *p, uint64_t *v) {
    if (!p) return -1;
    char *e;
    unsigned long long x = strtoull(p, &e, 10);
    if (e == p) return -1;
    *v = x;
    return 0;
}

static int jarr(const char *p, uint16_t *out, int n) {
    if (!p) return -1;
    const char *q = strchr(p, '[');
    if (!q) return -1;
    q++;
    for (int i = 0; i < n; i++) {
        while (*q == ' ' || *q == ',' || *q == '\n' ||
               *q == '\r' || *q == '\t') q++;
        if (*q == ']') return -1;
        char *e;
        long v = strtol(q, &e, 10);
        if (e == q || v < 0 || v > 65535) return -1;
        out[i] = (uint16_t)v;
        q = e;
    }
    return 0;
}

int w_base_write(const struct w_report *r, const char *path) {
    FILE *f = fopen(path, "w");
    if (!f) return -1;
    fprintf(f, "{\"version\":1,\"total\":%llu,\"counts\":[",
            (unsigned long long)r->total);
    for (int i = 0; i < 16; i++) fprintf(f, "%s%u", i ? "," : "", r->cnt[i]);
    fprintf(f, "],\"max\":[");
    for (int i = 0; i < 4; i++) fprintf(f, "%s%u", i ? "," : "", r->imax[i]);
    fprintf(f, "],\"warn\":[");
    for (int i = 0; i < 4; i++) fprintf(f, "%s%u", i ? "," : "", r->iwarn[i]);
    fprintf(f, "],\"viol\":[");
    for (int i = 0; i < 4; i++) fprintf(f, "%s%u", i ? "," : "", r->iviol[i]);
    fprintf(f, "]}\n");
    int bad = ferror(f);
    if (fclose(f) || bad) return -1;
    return 0;
}

int w_base_read(const char *path, struct w_report *r) {
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    static char buf[8192];
    size_t n = fread(buf, 1, sizeof buf - 1, f);
    fclose(f);
    buf[n] = 0;

    memset(r, 0, sizeof *r);
    uint64_t v;
    if (jnum(jkey(buf, "\"total\""), &v)) return -1;
    r->total = v;
    if (jarr(jkey(buf, "\"counts\""), r->cnt, 16)) return -1;
    if (jarr(jkey(buf, "\"max\""), r->imax, 4)) return -1;
    if (jarr(jkey(buf, "\"warn\""), r->iwarn, 4)) return -1;
    if (jarr(jkey(buf, "\"viol\""), r->iviol, 4)) return -1;
    return 0;
}

int w_compare(const struct w_report *run, const struct w_report *base, double tol,
              char *why, size_t why_len) {
    if (run->total != base->total) {
        snprintf(why, why_len, "event count %llu != %llu",
                 (unsigned long long)run->total, (unsigned long long)base->total);
        return -1;
    }
    for (int i = 0; i < 16; i++) {
        if (run->cnt[i] != base->cnt[i]) {
            snprintf(why, why_len, "id %d count %u != %u", i, run->cnt[i], base->cnt[i]);
            return -1;
        }
    }
    if (run->ordv || run->balv || run->nest || run->dlv) {
        snprintf(why, why_len, "contract violated: order %u balance %u open %04x late %u",
                 run->ordv, run->balv, run->nest, run->dlv);
        return -1;
    }
    for (int p = 0; p < 4; p++) {
        if (run->iviol[p]) {
            snprintf(why, why_len, "phase %d missed its budget %u times", p, run->iviol[p]);
            return -1;
        }
        double cap = (double)base->imax[p] * (1.0 + tol);
        if (base->imax[p] && (double)run->imax[p] > cap) {
            snprintf(why, why_len, "phase %d max %u over baseline %u by more than %.0f%%",
                     p, run->imax[p], base->imax[p], tol * 100.0);
            return -1;
        }
        double wcap = (double)base->iwarn[p] * (1.0 + tol) + 1.0;
        if ((double)run->iwarn[p] > wcap) {
            snprintf(why, why_len, "phase %d warning hits %u over baseline %u",
                     p, run->iwarn[p], base->iwarn[p]);
            return -1;
        }
    }
    return 0;
}

/* Reading starts at byte one, so the framing helpers live with the codec.
   A CDC open leaves a stray byte in flight and the observer answers each
   stray byte with 0x15, so a report is found by its magic and its own CRC
   instead of by its position in the stream. */
static int read_exact(int fd, uint8_t *b, size_t n) {
    size_t got = 0;
    while (got < n) {
        ssize_t k = read(fd, b + got, n - got);
        if (k <= 0) { if (k < 0 && errno == EINTR) continue; return -1; }
        got += (size_t)k;
    }
    return 0;
}

int w_read_report(int fd, uint8_t *buf) {
    static const char magic[4] = { 'W', '1', 'T', 'N' };
    size_t n = 0;
    for (int guard = 0; guard < 4096; guard++) {
        uint8_t b;
        if (read_exact(fd, &b, 1)) return -1;
        if (n < 4) {
            if (b == (uint8_t)magic[n]) {
                buf[n++] = b;
            } else {
                n = (b == (uint8_t)magic[0]) ? 1 : 0;
                if (n) buf[0] = b;
            }
            continue;
        }
        buf[n++] = b;
        if (n < W_REPORT_LEN) continue;
        if (w_crc32(buf, 152) == rd32(buf + 152)) return 0;
        n = 0;
    }
    return -1;
}

#ifndef W_NO_MAIN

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
        t.c_cc[VMIN] = 0;
        t.c_cc[VTIME] = 20;   /* a silent board returns instead of blocking */
        if (tcsetattr(fd, TCSANOW, &t) != 0) { close(fd); return -1; }
        tcflush(fd, TCIFLUSH);
        *interactive = 1;
    } else {
        *interactive = 0;
    }
    return fd;
}

static int req(int fd, const uint8_t *b, size_t n) { return write(fd, b, n) == (ssize_t)n ? 0 : -1; }

/* The observer answers a stray byte with 0x15, so the acknowledgement is
   searched for rather than assumed to be the first byte back. */
static int arm_board(int fd, int interactive) {
    if (!interactive) { fprintf(stderr, "arm needs a device\n"); return -1; }
    if (req(fd, (const uint8_t *)"A", 1)) { fprintf(stderr, "arm request failed\n"); return -1; }
    for (int i = 0; i < 16; i++) {
        uint8_t b;
        if (read_exact(fd, &b, 1)) break;
        if (b == 0x06) return 0;
        if (b != 0x15) { fprintf(stderr, "arm answered %02x\n", b); return -1; }
    }
    fprintf(stderr, "no arm acknowledgement\n");
    return -1;
}

static int capture(int fd, int interactive, const char *save, struct w_report *r,
                   struct w_record **out, size_t *nout, int verbose) {
    uint8_t buf[W_REPORT_LEN];
    struct w_record *recs = NULL;
    uint8_t *frame = NULL;
    size_t frame_len = 0;

    if (interactive) {
        if (req(fd, (const uint8_t *)"P", 1)) { fprintf(stderr, "request failed\n"); return -1; }
        if (w_read_report(fd, buf)) { fprintf(stderr, "no report in the stream\n"); return -1; }
    } else if (read_exact(fd, buf, W_REPORT_LEN)) {
        fprintf(stderr, "short report\n");
        return -1;
    }
    int rc = w_parse_report(buf, r);
    if (rc) { fprintf(stderr, "report rejected (%d)\n", rc); return -1; }

    size_t n = r->len;
    recs = calloc(n ? n : 1, sizeof *recs);
    if (!recs) return -1;
    if (save) {
        if (n == 0) { fprintf(stderr, "--save needs a non empty window\n"); goto fail; }
        frame = malloc(W_REPORT_LEN + 8 + (size_t)W_DEPTH * W_REC_LEN);
        if (!frame) goto fail;
        memcpy(frame, buf, W_REPORT_LEN);
    }

    if (interactive && n != 0) {
        uint8_t q[5] = { 'R', (uint8_t)(r->head >> 8), (uint8_t)r->head,
                         (uint8_t)(n >> 8), (uint8_t)n };
        if (req(fd, q, sizeof q)) { fprintf(stderr, "dump request failed\n"); goto fail; }
        uint8_t h[4];
        if (read_exact(fd, h, 4)) { fprintf(stderr, "short dump header\n"); goto fail; }
        if (h[0] != 'D') { fprintf(stderr, "dump header %02x\n", h[0]); goto fail; }
        n = (size_t)((h[2] << 8) | h[3]);
        /* The header comes off the wire, so it is checked before it sizes a
           write into recs. */
        if (n > W_DEPTH || n > (size_t)r->len) {
            fprintf(stderr, "dump header claims %zu records\n", n);
            goto fail;
        }
        if (frame) memcpy(frame + W_REPORT_LEN, h, 4);
        for (size_t i = 0; i < n; i++) {
            uint8_t b[W_REC_LEN];
            if (read_exact(fd, b, W_REC_LEN)) { fprintf(stderr, "short dump at %zu of %zu\n", i, n); goto fail; }
            w_parse_record(b, &recs[i]);
            if (frame) memcpy(frame + W_REPORT_LEN + 4 + i * W_REC_LEN, b, W_REC_LEN);
        }
        uint8_t k[4];
        /* Consumed and not asserted: the chain replay binds these same bytes,
           so a corrupted dump fails the verdict anyway. */
        if (read_exact(fd, k, 4)) { fprintf(stderr, "short dump crc\n"); goto fail; }
        if (frame) {
            memcpy(frame + W_REPORT_LEN + 4 + n * W_REC_LEN, k, 4);
            frame_len = W_REPORT_LEN + 4 + n * W_REC_LEN + 4;
        }
    } else if (!interactive) {
        uint8_t h[4];
        if (read_exact(fd, h, 4)) goto fail;
        size_t m = (size_t)((h[2] << 8) | h[3]);
        if (m > n) {
            fprintf(stderr, "capture holds %zu records, report says %zu\n", m, n);
            goto fail;
        }
        if (frame) memcpy(frame + W_REPORT_LEN, h, 4);
        for (size_t i = 0; i < m; i++) {
            uint8_t b[W_REC_LEN];
            if (read_exact(fd, b, W_REC_LEN)) goto fail;
            w_parse_record(b, &recs[i]);
            if (frame) memcpy(frame + W_REPORT_LEN + 4 + i * W_REC_LEN, b, W_REC_LEN);
        }
        uint8_t k[4];
        if (read_exact(fd, k, 4)) goto fail;
        if (frame) {
            memcpy(frame + W_REPORT_LEN + 4 + m * W_REC_LEN, k, 4);
            frame_len = W_REPORT_LEN + 4 + m * W_REC_LEN + 4;
        }
        n = m;
    }

    if (frame) {
        FILE *f = fopen(save, "wb");
        if (!f) { fprintf(stderr, "%s: cannot write\n", save); goto fail; }
        if (fwrite(frame, 1, frame_len, f) != frame_len || fclose(f) != 0) {
            fprintf(stderr, "%s: short write\n", save);
            goto fail;
        }
    }

    free(frame);
    (void)verbose;
    *out = recs;
    *nout = n;
    return 0;

fail:
    free(frame);
    free(recs);
    return -1;
}

static void usage(void) {
    fprintf(stderr,
            "usage:\n"
            "  witness verify <device|-> [--baseline base.json] [--tol 0.10] [--json] [--dump] [--save capture.bin]\n"
            "  witness baseline <device|-> --out base.json [--save capture.bin]\n"
            "  witness arm <device>\n"
            "  <device> requests a report and a window dump over the link;\n"
            "  - reads a recorded capture from stdin (report, then dump frame).\n");
}

int main(int argc, char **argv) {
    if (argc < 3) { usage(); return 2; }

    if (!strcmp(argv[1], "arm")) {
        int interactive = 0;
        int fd = open_src(argv[2], &interactive);
        if (fd < 0) { fprintf(stderr, "%s: %s\n", argv[2], strerror(errno)); return 2; }
        int rc = arm_board(fd, interactive);
        close(fd);
        if (rc) return 1;
        printf("armed\n");
        return 0;
    }

    int json = 0, dump = 0;
    const char *base_path = NULL, *out_path = NULL, *save_path = NULL;
    double tol = 0.10;
    for (int i = 3; i < argc; i++) {
        if (!strcmp(argv[i], "--json")) json = 1;
        else if (!strcmp(argv[i], "--dump")) dump = 1;
        else if (!strcmp(argv[i], "--baseline") && i + 1 < argc) base_path = argv[++i];
        else if (!strcmp(argv[i], "--out") && i + 1 < argc) out_path = argv[++i];
        else if (!strcmp(argv[i], "--save") && i + 1 < argc) save_path = argv[++i];
        else if (!strcmp(argv[i], "--tol") && i + 1 < argc) tol = atof(argv[++i]);
        else { fprintf(stderr, "unknown flag %s\n", argv[i]); return 2; }
    }

    int want_base = !strcmp(argv[1], "baseline");
    if (!want_base && strcmp(argv[1], "verify")) { usage(); return 2; }
    if (want_base && !out_path) { fprintf(stderr, "baseline needs --out\n"); return 2; }

    int interactive = 0;
    int fd = open_src(argv[2], &interactive);
    if (fd < 0) { fprintf(stderr, "%s: %s\n", argv[2], strerror(errno)); return 2; }

    struct w_report r;
    struct w_record *recs = NULL;
    size_t n = 0;
    if (capture(fd, interactive, save_path, &r, &recs, &n, 0)) return 1;

    char why[160] = "ok";
    int rc = w_verify(&r, recs, n, why, sizeof why);

    if (want_base) {
        if (rc) {
            fprintf(stderr, "refusing to record a failing run: %s\n", why);
            free(recs);
            return 1;
        }
        if (w_base_write(&r, out_path)) {
            fprintf(stderr, "%s: cannot write baseline\n", out_path);
            free(recs);
            return 2;
        }
        printf("baseline %s: %llu events, %u records\n", out_path,
               (unsigned long long)r.total, r.len);
        free(recs);
        return 0;
    }

    char gate[160] = "no baseline";
    int gated = 0;
    if (base_path) {
        struct w_report base;
        if (w_base_read(base_path, &base)) {
            fprintf(stderr, "%s: cannot read baseline\n", base_path);
            free(recs);
            return 2;
        }
        gated = 1;
        char cmp[160];
        if (!rc) {
            if (w_compare(&r, &base, tol, cmp, sizeof cmp)) {
                rc = -1;
                snprintf(why, sizeof why, "%s", cmp);
            } else {
                snprintf(gate, sizeof gate, "within %.0f%% of baseline", tol * 100.0);
            }
        }
    }

    if (dump) {
        for (size_t i = 0; i < n; i++)
            printf("%llu %u %u %u\n", (unsigned long long)recs[i].cyc,
                   recs[i].id, recs[i].flags, recs[i].tag);
    }

    if (json) {
        printf("{\"ok\":%s,\"total\":%llu,\"window\":%u,\"head\":%u,"
               "\"chain\":\"%016llx\",\"base\":\"%016llx\","
               "\"order\":%u,\"balance\":%u,\"deadline\":%u,\"nest\":%u,"
               "\"gated\":%s,\"gate\":\"%s\",\"why\":\"%s\"}\n",
               rc ? "false" : "true", (unsigned long long)r.total, r.len, r.head,
               (unsigned long long)r.htotal, (unsigned long long)r.hbase,
               r.ordv, r.balv, r.dlv, r.nest,
               gated ? "true" : "false", gate, why);
    } else {
        printf("events   %llu\n", (unsigned long long)r.total);
        printf("window   %u at %u\n", r.len, r.head);
        printf("chain    %016llx\n", (unsigned long long)r.htotal);
        printf("base     %016llx\n", (unsigned long long)r.hbase);
        printf("order    %u\nbalance  %u\ndeadline %u\nopen     %04x\n",
               r.ordv, r.balv, r.dlv, r.nest);
        for (int p = 0; p < 4; p++)
            printf("phase %d  min %5u  max %5u  warn %5u  late %5u\n",
                   p, r.imin[p], r.imax[p], r.iwarn[p], r.iviol[p]);
        if (gated) printf("gate     %s\n", gate);
        printf("%s: %s\n", rc ? "REJECT" : "ACCEPT", why);
    }

    free(recs);
    return rc ? 1 : 0;
}
#endif
