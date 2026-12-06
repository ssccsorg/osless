// Deterministic bench for the witness core. Exercises the pin stream, the
// report, the dump, and the commitment chain against a local reimplementation.
#include "Vw_top.h"
#include "verilated.h"

#include <cinttypes>
#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <vector>

#ifndef TB_DIV
#define TB_DIV 16
#endif
static const int DIV = TB_DIV;            // must equal CLK_HZ / BAUD
static Vw_top *dut;
static long   cyc;
static int    fails;
static FILE  *capf;

#define CHECK(cond, ...) do { if (!(cond)) { fails++; \
    std::printf("FAIL %s:%d  ", __FILE__, __LINE__); std::printf(__VA_ARGS__); \
    std::printf("\n"); } } while (0)

static void tick() {
    dut->clk = 0; dut->eval();
    dut->clk = 1; dut->eval();
    cyc++;
}

static void tick_n(int n) { for (int i = 0; i < n; i++) tick(); }

static void uart_send(uint8_t b) {
    dut->uart_rxd = 0; tick_n(DIV);
    for (int i = 0; i < 8; i++) { dut->uart_rxd = (b >> i) & 1; tick_n(DIV); }
    dut->uart_rxd = 1; tick_n(DIV);
}

static int uart_recv(uint8_t *out) {
    long guard = 0;
    while (dut->uart_txd && guard++ < 200000) tick();
    if (guard >= 200000) return -1;
    tick_n(DIV / 2);
    if (dut->uart_txd) return -1;
    uint8_t v = 0;
    for (int i = 0; i < 8; i++) { tick_n(DIV); v |= (dut->uart_txd & 1) << i; }
    tick_n(DIV);
    *out = v;
    return 0;
}

static uint32_t crc32_byte(uint32_t c, uint8_t b) {
    c ^= b;
    for (int i = 0; i < 8; i++) c = (c & 1) ? ((c >> 1) ^ 0xEDB88320u) : (c >> 1);
    return c;
}

static uint64_t fold(uint64_t h, uint64_t x) {
    uint64_t t = h ^ x;
    t = (t << 13) | (t >> 51);
    t += 0x9E3779B97F4A7C15ull;
    t ^= t >> 29;
    return t;
}

struct Rec { uint64_t cyc; uint8_t idf; uint8_t tag; };

static uint64_t recfold(uint64_t h, const Rec &r) {
    uint64_t id = r.idf & 0xF, fl = r.idf >> 4;
    h = fold(h, r.cyc);
    h = fold(h, (id << 12) | ((uint64_t)r.tag << 4) | fl);
    return h;
}

static void emit(int id, int tag, int gap) {
    dut->ev_id = id;
    dut->ev_tag = tag;
    dut->ev_strobe = 1;
    tick();
    dut->ev_strobe = 0;
    tick_n(gap);
}

struct Report {
    uint8_t  raw[160];
    uint64_t total, htotal, hbase, uptime;
    uint32_t head, len, dlv, crc;
    uint16_t ordv, balv, nest;
    uint16_t cnt[16];
    uint16_t imin[4], imax[4], iviol[4], iwarn[4];
};

static uint64_t rd64(const uint8_t *p) {
    uint64_t v = 0;
    for (int i = 7; i >= 0; i--) v = (v << 8) | p[i];
    return v;
}
static uint32_t rd32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static uint16_t rd16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }

static void get_report(Report &r) {
    uart_send('P');
    for (int i = 0; i < 160; i++) {
        uint8_t b = 0;
        if (uart_recv(&b) != 0) {
            std::printf("stall at %d cyc=%ld led0=%d:", i, cyc, (int)dut->led0);
            for (int k = (i > 12 ? i - 12 : 0); k < i; k++) std::printf(" %02x", r.raw[k]);
            std::printf("\n");
            fails++;
            delete dut;
            std::exit(1);
        }
        r.raw[i] = b;
    }
    if (capf) std::fwrite(r.raw, 1, 160, capf);
    CHECK(std::memcmp(r.raw, "W1TN", 4) == 0, "report magic");
    uint32_t c = 0xFFFFFFFFu;
    for (int i = 0; i < 152; i++) c = crc32_byte(c, r.raw[i]);
    r.crc = rd32(r.raw + 152);
    CHECK((~c) == r.crc, "report crc %08x != %08x", ~c, r.crc);
    r.total  = rd64(r.raw + 8);
    r.htotal = rd64(r.raw + 16);
    r.hbase  = rd64(r.raw + 24);
    r.head   = rd32(r.raw + 32);
    r.len    = rd32(r.raw + 36);
    r.ordv   = rd16(r.raw + 40);
    r.balv   = rd16(r.raw + 42);
    r.nest   = rd16(r.raw + 44);
    r.dlv    = rd32(r.raw + 48);
    r.uptime = rd64(r.raw + 56);
    for (int i = 0; i < 16; i++) r.cnt[i] = rd16(r.raw + 64 + 2 * i);
    for (int i = 0; i < 4; i++) {
        r.imin[i]  = rd16(r.raw + 96 + 8 * i);
        r.imax[i]  = rd16(r.raw + 98 + 8 * i);
        r.iviol[i] = rd16(r.raw + 100 + 8 * i);
        r.iwarn[i] = rd16(r.raw + 102 + 8 * i);
    }
}

static int get_dump(uint16_t start, uint16_t count, std::vector<Rec> &out, uint32_t *crc_out) {
    uart_send('R');
    uart_send(start >> 8); uart_send(start & 0xFF);
    uart_send(count >> 8); uart_send(count & 0xFF);

    uint8_t h[4];
    for (int i = 0; i < 4; i++) if (uart_recv(&h[i])) return -1;
    if (capf) std::fwrite(h, 1, 4, capf);
    CHECK(h[0] == 'D' && h[1] == 1, "dump header %02x %02x", h[0], h[1]);
    CHECK(((h[2] << 8) | h[3]) == count, "dump count");

    uint32_t c = 0xFFFFFFFFu;
    for (int i = 0; i < 4; i++) c = crc32_byte(c, h[i]);

    out.clear();
    for (int n = 0; n < count; n++) {
        uint8_t b[10];
        for (int i = 0; i < 10; i++) {
            if (uart_recv(&b[i])) return -1;
            c = crc32_byte(c, b[i]);
        }
        if (capf) std::fwrite(b, 1, 10, capf);
        Rec r = { rd64(b), b[8], b[9] };
        out.push_back(r);
    }
    uint8_t k[4];
    for (int i = 0; i < 4; i++) if (uart_recv(&k[i])) return -1;
    if (capf) std::fwrite(k, 1, 4, capf);
    uint32_t wire = rd32(k);
    if (crc_out) *crc_out = wire;
    CHECK((~c) == wire, "dump crc %08x != %08x", ~c, wire);
    return 0;
}

static void arm() {
    uint8_t a = 0;
    uart_send('A');
    CHECK(uart_recv(&a) == 0 && a == 0x06, "arm ack %02x", a);
}

// Contract parameters come from w_top's defaults.
static const uint16_t BUD[4]  = {0, 2000, 0, 8000};
static const uint16_t WBUD[4] = {0, 1200, 0, 4800};
static const bool DL_EN[4]  = {false, true, false, true};
static const bool ORD_EN[4] = {true, true, true, true};
static const bool BAL_EN[4] = {true, true, false, false};

// Reference model for the aggregates the report exposes. Intervals come from
// the tick that raised the strobe, which differs from the recorded uptime by a
// constant the model never needs.
struct Model {
    uint64_t total = 0;
    uint16_t cnt[16] = {0};
    uint64_t last[16] = {0};
    uint16_t imin[4], imax[4], iviol[4], iwarn[4];
    uint16_t ord = 0, bal = 0, dl = 0;
    uint16_t depth[4] = {0};
    uint16_t phase = 0;

    Model() {
        for (int i = 0; i < 4; i++) { imin[i] = 0xFFFF; imax[i] = 0; iviol[i] = 0; iwarn[i] = 0; }
    }

    uint16_t nest() const {
        return (uint16_t)((depth[3] ? 8 : 0) | (depth[2] ? 4 : 0) |
                          (depth[1] ? 2 : 0) | (depth[0] ? 1 : 0));
    }

    void event(int id, uint64_t c) {
        bool first = cnt[id] == 0;
        uint64_t d64 = c - last[id];
        uint16_t d16 = (d64 >> 16) ? 0xFFFF : (uint16_t)d64;
        int rid = id & 3;
        bool rid_ok = (id >> 2) == 0;
        bool has_dl = rid_ok && DL_EN[rid];
        bool dl_bad = has_dl && !first && ((d64 >> 16) || d16 > BUD[rid]);
        bool warn_bad = has_dl && !first && ((d64 >> 16) || d16 > WBUD[rid]);
        bool ord_on = rid_ok && ORD_EN[rid];
        bool ord_bad = ord_on && (id != (int)phase);
        int bgrp = (id >> 1) & 3;
        bool b_on = id < 8 && BAL_EN[bgrp];
        bool b_dir = id & 1;
        bool bal_bad = b_on && b_dir && depth[bgrp] == 0;

        total++;
        if (cnt[id] != 0xFFFF) cnt[id]++;
        if (rid_ok) {
            if (!first) {
                if (d16 < imin[rid]) imin[rid] = d16;
                if (d16 > imax[rid]) imax[rid] = d16;
            }
            if (dl_bad) iviol[rid]++;
            if (warn_bad && iwarn[rid] != 0xFFFF) iwarn[rid]++;
        }
        if (dl_bad) dl++;
        if (ord_bad) { ord++; phase = (uint16_t)(((id & 3) + 1) & 3); }
        else if (ord_on) phase = (uint16_t)((phase + 1) & 3);
        if (b_on) {
            if (!b_dir) { if (depth[bgrp] != 0xFFFF) depth[bgrp]++; }
            else if (depth[bgrp] != 0) depth[bgrp]--;
            else bal++;
        }
        last[id] = c;
    }
};

static void cmp_model(const Report &r, const Model &m, const char *tag) {
    CHECK(r.total == m.total, "%s total %" PRIu64 " != %" PRIu64, tag, r.total, m.total);
    for (int i = 0; i < 16; i++)
        CHECK(r.cnt[i] == m.cnt[i], "%s cnt[%d] %u != %u", tag, i, r.cnt[i], m.cnt[i]);
    for (int i = 0; i < 4; i++) {
        CHECK(r.imin[i] == m.imin[i], "%s imin[%d] %u != %u", tag, i, r.imin[i], m.imin[i]);
        CHECK(r.imax[i] == m.imax[i], "%s imax[%d] %u != %u", tag, i, r.imax[i], m.imax[i]);
        CHECK(r.iviol[i] == m.iviol[i], "%s iviol[%d] %u != %u", tag, i, r.iviol[i], m.iviol[i]);
        CHECK(r.iwarn[i] == m.iwarn[i], "%s iwarn[%d] %u != %u", tag, i, r.iwarn[i], m.iwarn[i]);
    }
    CHECK(r.ordv == m.ord, "%s ord %u != %u", tag, r.ordv, m.ord);
    CHECK(r.balv == m.bal, "%s bal %u != %u", tag, r.balv, m.bal);
    CHECK((unsigned)r.dlv == (unsigned)m.dl, "%s dl %u != %u", tag, (unsigned)r.dlv, (unsigned)m.dl);
    CHECK(r.nest == m.nest(), "%s nest %04x != %04x", tag, r.nest, m.nest());
}

int main(int argc, char **argv) {
    std::setvbuf(stdout, nullptr, _IONBF, 0);
    Verilated::commandArgs(argc, argv);
    dut = new Vw_top;
    dut->clk = 0; dut->rst_n = 0; dut->ev_strobe = 0; dut->ev_id = 0;
    dut->ev_tag = 0; dut->uart_rxd = 1;
    tick_n(20);
    dut->rst_n = 1;
    tick_n(20);

    Report r;

    // Reset state is fully specified.
    get_report(r);
    CHECK(r.total == 0 && r.head == 0 && r.len == 0, "reset total/head/len");
    CHECK(r.htotal == 0xCBF29CE484222325ull, "reset hash %016" PRIx64, r.htotal);
    CHECK(r.hbase == r.htotal, "reset base");

    // Clean phase sequence: order and balance hold, intervals are bounded.
    arm();
    for (int k = 0; k < 10; k++) { emit(0, 0x10 + k, 5); emit(1, 0x20, 7); emit(2, 0x30, 5); emit(3, 0x40, 9); }
    get_report(r);
    CHECK(r.total == 40, "total %" PRIu64, r.total);
    CHECK(r.ordv == 0 && r.balv == 0 && r.nest == 0, "clean violations %u %u %u", r.ordv, r.balv, r.nest);
    CHECK(r.cnt[0] == 10 && r.cnt[1] == 10 && r.cnt[2] == 10 && r.cnt[3] == 10, "clean counts");
    CHECK(r.imin[1] == r.imax[1] && r.imin[1] > 0, "id1 interval spread %u/%u", r.imin[1], r.imax[1]);
    CHECK(r.imin[0] == r.imin[3] && r.imin[1] == r.imin[3], "interval periodicity %u %u %u", r.imin[0], r.imin[1], r.imin[3]);
    CHECK(r.dlv == 0, "clean deadline %u", r.dlv);

    // Records and the commitment must agree with the local reimplementation.
    {
        std::vector<Rec> recs;
        uint32_t dcrc = 0;
        CHECK(get_dump(0, 40, recs, &dcrc) == 0, "dump 40");
        CHECK(recs.size() == 40, "dump size");
        uint64_t h = 0xCBF29CE484222325ull;
        for (size_t i = 0; i < recs.size(); i++) {
            CHECK((recs[i].idf & 0xF) == (uint8_t)(i & 3), "record %zu id %02x", i, recs[i].idf);
            h = recfold(h, recs[i]);
        }
        CHECK(h == r.htotal, "chain %016" PRIx64 " != %016" PRIx64, h, r.htotal);
        for (size_t i = 1; i < recs.size(); i++)
            CHECK(recs[i].cyc > recs[i - 1].cyc, "record %zu not monotone", i);
    }

    // Single event: the commitment must match a closed-form recomputation.
    arm();
    emit(2, 0xAB, 5);
    get_report(r);
    {
        std::vector<Rec> one;
        CHECK(get_dump(0, 1, one, nullptr) == 0, "dump 1");
        Rec z = one[0];
        uint64_t h = recfold(0xCBF29CE484222325ull, z);
        CHECK(h == r.htotal, "single chain");
    }

    // Unbalanced exit and an out-of-phase id are both flagged.
    arm();
    emit(1, 0x01, 5);
    get_report(r);
    CHECK(r.balv == 1, "bal_viol %u", r.balv);
    CHECK(r.ordv == 1, "order_viol %u", r.ordv);

    // A gap inside the warning band: counted, but not a deadline miss.
    arm();
    emit(0, 0, 5); emit(1, 0, 5);
    tick_n(1500);
    emit(0, 0, 5); emit(1, 0, 5);
    get_report(r);
    CHECK(r.iwarn[1] == 1, "warn count %u", r.iwarn[1]);
    CHECK(r.iviol[1] == 0, "warn band tripped the budget %u", r.iviol[1]);

    // Deadline on id 1 (budget 2000 cycles).
    arm();
    emit(0, 0, 5); emit(1, 0, 5);
    emit(0, 0, 5);
    tick_n(2200);
    emit(1, 0, 5);
    get_report(r);
    CHECK(r.dlv >= 1, "deadline %u", r.dlv);
    CHECK(r.iviol[1] == 1, "id1 violations %u", r.iviol[1]);

    // Ring wrap: 1100 events leave a 1024 window whose base is not H0.
    // The same bytes go to build/capture.bin for the standalone verifier.
    arm();
    capf = std::fopen("build/capture.bin", "wb");
    if (!capf) std::printf("note: capture file not written\n");
    for (int k = 0; k < 1100; k++) emit(k & 3, k & 0xFF, 3);
    get_report(r);
    CHECK(r.total == 1100, "wrap total %" PRIu64, r.total);
    CHECK(r.len == 1024, "wrap len %u", r.len);
    CHECK(r.head == 76, "wrap head %u", r.head);
    CHECK(r.hbase != 0xCBF29CE484222325ull, "wrap base did not advance");
    {
        std::vector<Rec> recs;
        uint32_t dcrc = 0;
        CHECK(get_dump((uint16_t)r.head, 1024, recs, &dcrc) == 0, "wrap dump");
        uint64_t h = r.hbase;
        for (size_t i = 0; i < recs.size(); i++) h = recfold(h, recs[i]);
        CHECK(h == r.htotal, "wrap chain %016" PRIx64 " != %016" PRIx64, h, r.htotal);
        CHECK((recs.front().idf & 0xF) == (1100 - 1024) % 4, "wrap window start id");
    }
    if (capf) { std::fclose(capf); capf = nullptr; }

    // Arm clears counters mid-run, including the chain and the open sections.
    arm();
    for (int i = 0; i < 8; i++) emit(i, 0, 4);
    arm();
    emit(0, 0x55, 4); emit(1, 0x66, 4);
    get_report(r);
    CHECK(r.total == 2 && r.cnt[0] == 1 && r.cnt[1] == 1,
          "rearm total/count %" PRIu64 "/%u/%u", r.total, r.cnt[0], r.cnt[1]);
    CHECK(r.ordv == 0 && r.balv == 0 && r.nest == 0 && r.dlv == 0, "rearm violations");
    CHECK(r.htotal != 0xCBF29CE484222325ull, "rearm chain did not advance");

    // Per-record flags: first, order, balance, then a deadline on the tail.
    arm();
    emit(1, 0x77, 4);
    {
        std::vector<Rec> one;
        CHECK(get_dump(0, 1, one, nullptr) == 0, "flag dump");
        uint8_t fl = one[0].idf >> 4;
        CHECK(fl == 0xD, "record flags %x", fl);
    }
    arm();
    emit(1, 0, 4); emit(1, 0, 4);
    tick_n(2200);
    emit(1, 0, 4);
    get_report(r);
    {
        std::vector<Rec> recs;
        CHECK(get_dump(0, 3, recs, nullptr) == 0, "flag dump 3");
        CHECK((recs[0].idf >> 4) == 0xD, "first flag %x", recs[0].idf >> 4);
        CHECK((recs[2].idf >> 4) & 0x2, "deadline flag %x", recs[2].idf >> 4);
    }

    // Differential model over randomized streams. The fabric and the model must
    // agree on every aggregate the report exposes, not only the clean path.
    {
        uint32_t seed = 0xC0FFEE11u;
        auto next = [&]() { seed = seed * 1664525u + 1013904223u; return seed; };
        char tag[16];
        bool saw_ord = false, saw_dl = false;
        for (int run = 0; run < 3; run++) {
            Model m;
            arm();
            for (int i = 0; i < 150; i++) {
                int id = (int)(next() % 16);
                uint8_t tv = (uint8_t)(next() & 0xFF);
                int gap = 1 + (int)(next() % 2400);
                m.event(id, (uint64_t)cyc);
                emit(id, tv, gap);
            }
            get_report(r);
            std::snprintf(tag, sizeof tag, "rand%d", run);
            cmp_model(r, m, tag);
            saw_ord = saw_ord || m.ord > 0;
            saw_dl = saw_dl || m.dl > 0;
        }
        CHECK(saw_ord && saw_dl, "random streams missed a violation class");
    }

    // Two readouts of overlapping windows must agree byte for byte on the overlap.
    arm();
    for (int k = 0; k < 1200; k++) emit(k & 3, k & 0xFF, 3);
    get_report(r);
    {
        std::vector<Rec> a, b;
        CHECK(get_dump((uint16_t)r.head, 600, a, nullptr) == 0, "overlap a");
        CHECK(get_dump((uint16_t)((r.head + 300) % 1024), 600, b, nullptr) == 0, "overlap b");
        int same = 0;
        for (int i = 0; i < 300; i++) {
            const Rec &x = a[300 + i], &y = b[i];
            if (x.cyc == y.cyc && x.idf == y.idf && x.tag == y.tag) same++;
        }
        CHECK(same == 300, "overlap agreement %d/300", same);
    }

    std::printf("%s  cycles=%ld\n", fails ? "FAILED" : "PASS", cyc);
    delete dut;
    return fails ? 1 : 0;
}
