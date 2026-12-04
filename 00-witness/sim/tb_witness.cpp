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

    std::printf("%s  cycles=%ld\n", fails ? "FAILED" : "PASS", cyc);
    delete dut;
    return fails ? 1 : 0;
}
