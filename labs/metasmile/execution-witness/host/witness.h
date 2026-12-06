/* Wire codec and verdict for the execution witness. The fold and the record
   layout are the contract with rtl/w_core.v; change both or neither. */
#ifndef WITNESS_H
#define WITNESS_H

#include <stddef.h>
#include <stdint.h>

#define W_REPORT_LEN 160
#define W_REC_LEN     10
#define W_DEPTH     1024
#define W_H0  0xCBF29CE484222325ull

struct w_report {
    uint64_t total, htotal, hbase, uptime;
    uint32_t head, len, dlv, crc;
    uint16_t ordv, balv, nest;
    uint16_t cnt[16];
    uint16_t imin[4], imax[4], iviol[4], iwarn[4], wbud[4];
};

struct w_record { uint64_t cyc; uint8_t id, flags, tag; };

uint32_t w_crc32(const void *p, size_t n);
uint64_t w_fold(uint64_t h, uint64_t x);
uint64_t w_fold_rec(uint64_t h, const struct w_record *r);

int w_parse_report(const uint8_t *b, struct w_report *r);
int w_parse_record(const uint8_t *b, struct w_record *r);

/* Frames a report by its magic and CRC, discarding stray bytes in front. */
int w_read_report(int fd, uint8_t *buf);

/* Returns 0 when every contract holds and the commitment replays. */
int w_verify(const struct w_report *r, const struct w_record *recs, size_t n,
             char *why, size_t why_len);

/* A baseline is the run shape without timestamps or the chain: the fields a
   scenario must reproduce. The reader accepts the subset this tool writes. */
int w_base_write(const struct w_report *r, const char *path);
int w_base_read(const char *path, struct w_report *r);

/* Hard contracts are exact. Distribution fields allow the stated tolerance. */
int w_compare(const struct w_report *run, const struct w_report *base, double tol,
              char *why, size_t why_len);

#endif
