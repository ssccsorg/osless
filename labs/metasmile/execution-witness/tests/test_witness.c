/* Codec and verdict tests for the host side. The vectors are built here so the
   test does not depend on a device. */
#include "../host/witness.h"

#include <stdio.h>
#include <string.h>
#include <unistd.h>

static int fails;

#define CHECK(c, ...) do { if (!(c)) { fails++; \
    printf("FAIL %d: ", __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

static void wr16(uint8_t *p, uint16_t v) { p[0] = v & 0xFF; p[1] = v >> 8; }
static void wr32(uint8_t *p, uint32_t v) {
    for (int i = 0; i < 4; i++) p[i] = (uint8_t)(v >> (8 * i));
}
static void wr64(uint8_t *p, uint64_t v) {
    for (int i = 0; i < 8; i++) p[i] = (uint8_t)(v >> (8 * i));
}

static void seal(uint8_t *b) {
    uint32_t c = w_crc32(b, 152);
    wr32(b + 152, c);
}

static void build_report(uint8_t *b, const struct w_report *r) {
    memset(b, 0, W_REPORT_LEN);
    memcpy(b, "W1TN", 4);
    b[4] = 1;
    wr64(b + 8, r->total);
    wr64(b + 16, r->htotal);
    wr64(b + 24, r->hbase);
    wr32(b + 32, r->head);
    wr32(b + 36, r->len);
    wr16(b + 40, r->ordv);
    wr16(b + 42, r->balv);
    wr16(b + 44, r->nest);
    wr32(b + 48, r->dlv);
    wr64(b + 56, r->uptime);
    for (int i = 0; i < 16; i++) wr16(b + 64 + 2 * i, r->cnt[i]);
    for (int i = 0; i < 4; i++) {
        wr16(b + 96 + 8 * i, r->imin[i]);
        wr16(b + 98 + 8 * i, r->imax[i]);
        wr16(b + 100 + 8 * i, r->iviol[i]);
    }
    seal(b);
}

int main(void) {
    CHECK(w_crc32("123456789", 9) == 0xCBF43926u, "crc32 vector");

    struct w_record recs[4];
    for (int i = 0; i < 4; i++) {
        recs[i].cyc = 100 + (uint64_t)i * 37;
        recs[i].id = (uint8_t)i;
        recs[i].flags = i ? 0 : 1;
        recs[i].tag = (uint8_t)(0x40 + i);
    }

    uint64_t h = W_H0;
    for (int i = 0; i < 4; i++) h = w_fold_rec(h, &recs[i]);
    uint64_t meta = ((uint64_t)recs[0].id << 12) | ((uint64_t)recs[0].tag << 4) | recs[0].flags;
    CHECK(w_fold_rec(W_H0, &recs[0]) == w_fold(w_fold(W_H0, recs[0].cyc), meta),
          "fold decomposition");

    struct w_report r;
    memset(&r, 0, sizeof r);
    r.total = 4;
    r.htotal = h;
    r.hbase = W_H0;
    r.head = 4;
    r.len = 4;
    r.uptime = 500;
    for (int i = 0; i < 4; i++) r.cnt[i] = 1;

    uint8_t buf[W_REPORT_LEN];
    build_report(buf, &r);

    struct w_report p;
    CHECK(w_parse_report(buf, &p) == 0, "parse report");
    CHECK(p.total == 4 && p.head == 4 && p.len == 4, "report fields");
    CHECK(p.htotal == h, "report chain");

    char why[128];
    CHECK(w_verify(&p, recs, 4, why, sizeof why) == 0, "clean verdict: %s", why);

    buf[152] ^= 1;
    CHECK(w_parse_report(buf, &p) == -2, "crc reject");
    build_report(buf, &r);

    /* A UART open can leave stray bytes in front of a report. */
    uint8_t framed[4 + W_REPORT_LEN];
    memset(framed, 0x15, 4);
    memcpy(framed + 4, buf, W_REPORT_LEN);
    int fds[2];
    CHECK(pipe(fds) == 0, "pipe");
    CHECK(write(fds[1], framed, sizeof framed) == (ssize_t)sizeof framed, "write");
    close(fds[1]);
    uint8_t got[W_REPORT_LEN];
    CHECK(w_read_report(fds[0], got) == 0, "resync on stray bytes");
    CHECK(memcmp(got, buf, W_REPORT_LEN) == 0, "framed report is the report");
    close(fds[0]);

    /* A magic that fails its crc restarts the search, not the read. */
    uint8_t twice[4 + 2 * W_REPORT_LEN];
    memcpy(twice, "W1TN", 4);
    memset(twice + 4, 0xA5, W_REPORT_LEN);
    memcpy(twice + 4 + W_REPORT_LEN, buf, W_REPORT_LEN);
    CHECK(pipe(fds) == 0, "pipe");
    CHECK(write(fds[1], twice, sizeof twice) == (ssize_t)sizeof twice, "write");
    close(fds[1]);
    CHECK(w_read_report(fds[0], got) == 0, "resync after a bad crc");
    CHECK(memcmp(got, buf, W_REPORT_LEN) == 0, "second candidate is the report");
    close(fds[0]);

    recs[2].cyc = recs[1].cyc;
    CHECK(w_verify(&p, recs, 4, why, sizeof why) != 0, "non monotone accepted");
    recs[2].cyc = 100 + 2 * 37;
    CHECK(strstr(why, "monotone"), "monotone reason: %s", why);

    recs[2].tag = 0xFF;
    CHECK(w_verify(&p, recs, 4, why, sizeof why) != 0, "tampered record accepted");
    CHECK(strstr(why, "chain"), "chain reason: %s", why);
    recs[2].tag = 0x42;

    CHECK(w_verify(&p, recs, 3, why, sizeof why) != 0, "short window accepted");

    struct w_report v = p;
    v.ordv = 1;
    CHECK(w_verify(&v, recs, 4, why, sizeof why) != 0, "order violation accepted");
    v = p; v.balv = 2;
    CHECK(w_verify(&v, recs, 4, why, sizeof why) != 0, "balance violation accepted");
    v = p; v.nest = 0x0004;
    CHECK(w_verify(&v, recs, 4, why, sizeof why) != 0, "open section accepted");
    v = p; v.dlv = 9;
    CHECK(w_verify(&v, recs, 4, why, sizeof why) != 0, "deadline miss accepted");

    struct w_report base = p;
    base.imax[0] = 40; base.imax[1] = 80;
    base.iwarn[0] = 0; base.iwarn[1] = 0;
    CHECK(w_base_write(&base, "/tmp/w_base.json") == 0, "baseline write");

    struct w_report rd;
    CHECK(w_base_read("/tmp/w_base.json", &rd) == 0, "baseline read");
    CHECK(rd.total == base.total && rd.imax[1] == 80 && rd.cnt[3] == 1, "roundtrip");
    CHECK(w_compare(&base, &rd, 0.10, why, sizeof why) == 0, "self compare: %s", why);

    struct w_report reg = base;
    reg.imax[0] = 60;
    CHECK(w_compare(&reg, &rd, 0.10, why, sizeof why) != 0, "max regression accepted");

    reg = base; reg.iwarn[1] = 5;
    CHECK(w_compare(&reg, &rd, 0.10, why, sizeof why) != 0, "warn regression accepted");

    reg = base; reg.cnt[2] = 2;
    CHECK(w_compare(&reg, &rd, 0.10, why, sizeof why) != 0, "count change accepted");

    reg = base; reg.total = 5;
    CHECK(w_compare(&reg, &rd, 0.10, why, sizeof why) != 0, "total change accepted");

    reg = base; reg.dlv = 1;
    CHECK(w_compare(&reg, &rd, 0.10, why, sizeof why) != 0, "contract accepted");

    printf("%s\n", fails ? "FAILED" : "PASS");
    return fails ? 1 : 0;
}
