# SHRINCS signer on iCEsugar-Pro

The Node Labs SHRINCS signer circuit ported from its Efinix targets to the iCEsugar-Pro
(LFE5U-25F-6BG256C). The device is plain digital logic on the FPGA with no processor, firmware, or
operating system. It is a research artifact for testnet and small-value demonstrations.

The circuit runs on the board. One-, two-, and four-core builds produce a 48-byte public key and
both SHRINCS signature forms, and every byte matches the vendored draft reference when the
device's exported seed is fed to the reference implementation. The key and counter live in a
journal in the board's W25Q256JV SPI flash and survive reconfiguration. The persistence check
signs across sector compactions, reloads the bitstream, and verifies that the saved key and
counter continue.

## Sources and port changes

`upstream/` is an unmodified copy of `shrincs-signer` at commit
`ecb5b47da8e49366135ceb3217bfe13d5fa0c108` (MIT License, Node Labs). Its `ref/shrincs-bip/`
subtree is the vendored draft reference, CC0-1.0 OR MIT at the author's option.

The port lives beside the copy:

- `rtl/top.v` instantiates `signer_card` with the 25 MHz board clock, 115200 baud UART,
  `FRAM_BYTES=0`, the flash store `flash_store`, and the ECP5 oscillator bank. It holds reset for
  65,536 clocks after configuration and drives `/WP` and `/HOLD` high for standard SPI mode.
- `rtl/flash_spi.v` is a byte-level SPI master for the W25Q256JV. It runs mode 0 at 6.25 MHz from
  the 25 MHz clock and drives the flash clock pin through the ECP5 `USRMCLK` primitive.
- `rtl/flash_store.v` replaces `nv_ram` with a journal over two 4 KiB flash sectors and keeps the
  upstream `rtl/store.v` unchanged behind its byte memory port.
- `rtl/ro_bank_ecp5.v` replaces `upstream/fpga/common/ro_bank.v` with eight LUT4 ring oscillators
  and the same interface. The rings free-run and `en` gates the sampled output.
- `rtl/regio_rtu_rx.v` is a copy of `upstream/rtl/regio/regio_rtu_rx.v` with one change: the frame
  buffer write moved to its own clocked process. Yosys mapped the original 576-byte receive buffer
  to 4,608 flip-flops and 4,595 LUT4s, which blocked routing; the separate write infers one
  DP16KD. The transmit buffer already inferred block RAM.
- `rtl/pins.lpf` constrains P6 at 25 MHz, the iCELink UART on B9 and A9, the LED on A12, and the
  flash pins: `/CS` N8, `MOSI` T8, `MISO` T7, `/WP` M7, `/HOLD` N7. Bank 1 is 3.3 V because the
  iCELink UART shares it. `SYSCONFIG MASTER_SPI_PORT=DISABLE` and
  `SYSCONFIG SLAVE_SPI_PORT=DISABLE` release the configuration pins to user logic after wake-up.
  The flash clock on N9 is driven by `USRMCLK`.
- `sim/` holds a small LUT4 simulation model, a `USRMCLK` stub for lint, and a lint waiver file for
  Verilator.
- `tools/hw_check.py` drives the upstream host protocol through a portable raw serial opener,
  exports the key seed in memory, compares the key and both signatures byte for byte with the
  draft reference, and checks the counter transition. It requires a blank store and does not print
  or store the seed.
- `tools/persist_check.py` checks the flash journal. It wipes a running TEST image with
  `--wipe-only`, and otherwise makes a key, checks 45 stateful signatures against the reference,
  reloads the bitstream through the gate so the FPGA reconfigures, checks the restored public key
  and counter, and checks the next stateful signature at counter 45. It never prints the seed.
- `tools/seed_check.py` samples the ring-oscillator seed source from a TEST image, wipes the key
  between samples, and prints bias and distance statistics without printing any seed.
- `tools/entropy_check.py` reads the test-only `SOURCE_RAW` register, which returns the 32 newest
  samples of the seed-source bit, and prints bias, within-word lag equality, longest run, and IID,
  lag, and Markov min-entropy estimates against stated thresholds. It does not change the key.
- `Makefile` builds with Yosys, nextpnr-ecp5, and ecppack. `CORES` defaults to 4 and `TEST`
  defaults to 0. The `program` target calls `tools/gates/bench.py flash icesugar-pro`, which uses
  the flash unit and the board's PB7 release pin. The topic Makefile's `hw-check-ecp5` and
  `persist-check-ecp5` targets wipe the store with a TEST image and program the normal image
  before running their check.

A `DCCA` buffer on the reset net was removed after the board did not answer with it; the direct
reset build answers. The external ECP5 SHA-256 core listed in the topic notes was not used; the
port maps the upstream `rtl/sha_core.v` onto ECP5 block RAM.

## Flash store

The board flash is the W25Q256JV (32 MB, JEDEC ID `EF 40 19`) that also holds the configuration
image at offset 0. The journal uses two 4 KiB sectors at 4 MiB, `0x00400000` and `0x00401000`,
below the 8 MiB default read window of `icesprog`. Writing a bitstream with `icesprog -w` at
offset 0 leaves the journal untouched.

`rtl/store.v` expects a byte-writable memory that answers a write with the value written, fails
loudly when the memory does not answer, and must never hand out a counter twice. NOR flash needs
sector erases, so `flash_store` keeps the 256-byte store space in a mirror RAM and writes every
store byte as an appended 4-byte entry `{addr, data, crc16}` in the active sector:

- Sector layout: 16-byte header (`SLG1`, 32-bit generation, CRC-16 over the first 8 bytes, zero
  padding), then 257 slots of the snapshot and commit phase (256 snapshot entries for addresses
  0 to 255, then a commit marker `FE 5A` with its CRC-16), then log entries in the remaining 763
  slots. The slot count is `(4096 - 16) / 4 = 1020`.
- A live write requires write enable, one page program of 4 bytes, busy polling on status
  register bit 0, a readback of the 4 bytes compared against the page buffer, and only then the
  mirror update and the acknowledgment. A flash fault or a 5 s timeout on busy polling latches
  `nv_fail`, so the store reports `nv_bad` and `no key`.
- When the active sector has no free slot, the other sector is erased, given generation plus one,
  filled with 256 snapshot entries from the mirror, verified by readback against the page buffer,
  and finished with the commit marker. Only after that does the active sector switch. Snapshot
  data is streamed in five page-program chunks of at most 256 bytes, split at 256-byte page
  boundaries.
- At boot, after clearing the mirror and reading the JEDEC ID, both sector headers are checked.
  The highest-generation sector with a valid header and commit marker is active; its snapshot and
  log entries are replayed into the mirror. A sector without a commit marker is ignored, so power
  lost during compaction leaves the previous sector in force. A torn log entry fails its CRC-16
  and is skipped; a complete entry whose acknowledgment was lost is replayed, which can skip a
  counter but cannot reuse one. The store's own CRC-32 checks on the key record and both slot
  records remain the final guard on the reconstructed state.

Measured on the four-core build at 25 MHz:

- A fresh stateful reserve writes 34 journal entries. The stateful request's device total was
  59,932 clocks (2.40 ms) in `hw_check`, against 15,835 clocks (0.63 ms) of hashing; the remaining
  clocks are the journal writes, readbacks, and control.
- A sector compaction measured 1,035,740 clocks (41.43 ms) on the crossing signature in
  `persist_check`. This includes the 4 KiB erase, the snapshot and commit writes, and the
  readback verification. The W25Q256JV datasheet gives 50 ms typical and 400 ms maximum for a
  4 KiB sector erase and 0.7 ms typical and 3 ms maximum for a page program; the 5 s timeout is
  above both maxima.
- Provisioning the key writes 128 entries and a wipe writes 125 entries. The journal holds 763
  log entries per sector after the 257 snapshot and commit slots, which is about 22 stateful
  signatures (34 entries each) between compactions. The documented minimum endurance is 100,000
  program-erase cycles per sector, and the two sectors alternate compactions.

Limits and failure modes:

- The flash region is the only persistent copy of the key and counter. `icesprog -e` erases the
  whole chip including the configuration image and the journal. Erasing, rewriting, or corrupting
  the journal from the host loses the state; the store answers `no key` or reports `nv_bad`.
- There is no rollback protection or authentication of the journal. An attacker with write access
  to the flash can restore an older valid sector or replace the journal with a recomputed one,
  and can also replace the bitstream. The FPGA, programmer, and toolchain are trusted inputs.
- The CRC-16 entry check detects torn and corrupt writes with a 1/65,536 residual chance of
  accepting a damaged entry; the store's CRC-32 then validates the key and slot records. The
  adapter is checked by hardware runs and raw journal inspection, not by a formal proof; the
  upstream SymbiYosys proof covers `rtl/store.v` alone under its memory assumptions.
- The configuration flash bus is shared with the on-board iCELink programmer. Bench flashing
  through the gate rewrites the bitstream and resets the FPGA; do not access the flash from the
  host while the signer is running.
- With `MASTER_SPI_PORT` and `SLAVE_SPI_PORT` disabled in user mode, the configuration logic no
  longer offers background SPI access. The device still boots from the same flash: configuration
  mode is selected by the `CFG` pins and the persistence bits act only after wake-up. This was
  verified on the board for all three builds.
- One key at a time, testnet scope, no secure boot or bitstream authentication, and no
  side-channel hardening. The upstream limits in `upstream/docs/limits.md` apply.

## Build and run

Run from this directory with the CAD tools, `icesprog`, and Python on `PATH` (or in the toolbox
`cad` image):

```sh
make lint
make synth CORES=4
make bitstream CORES=4
make program
```

`make bitstream CORES=1` builds the single-core variant and `make bitstream CORES=2` builds the
two-core variant. `TEST=1` builds the bench image (`shrincs_icesugar_pro_c4_test.bit`) with the
seed-in window and wipe enabled. `make program` requires the gate and the attached board. From the
topic directory, the hardware checks are:

```sh
make -C labs/metasmile/shrincs-ecp5 hw-check-ecp5
make -C labs/metasmile/shrincs-ecp5 persist-check-ecp5
make -C labs/metasmile/shrincs-ecp5 entropy-check-ecp5
```

The check and persistence targets wipe the flash journal with the TEST image and program the
normal image first. `hw-check-ecp5` runs `tools/hw_check.py`, which requires a blank store;
`persist-check-ecp5` runs `tools/persist_check.py` with the normal bitstream for the
reconfiguration step. `entropy-check-ecp5` programs the TEST image, runs the raw-source
measurement, and restores the normal image without touching the key or counter. To wipe the store
manually, program a `TEST=1` image, run
`python3 tools/persist_check.py --wipe-only`, then program the normal image again. The equivalent
gate commands are:

```sh
python3 ../../../../tools/gates/bench.py check --need all --need cad --need icelink
python3 ../../../../tools/gates/bench.py flash icesugar-pro --bitstream build/shrincs_icesugar_pro_c4.bit
python3 tools/hw_check.py --timeout 120
```

`make lint` uses Verilator 5.055 on the host. The build uses Yosys 0.71+230 and nextpnr-ecp5
0.11.1-152. The board was configured with `icesprog` 1.1b through the flash unit; a SVF
programmed through OpenOCD 0.12 also loaded the same bitstream.

## Measured resources

| Build | Yosys LUT4 | FF | DP16KD | CCU2C | PFUMX | L6MUX21 | nextpnr LUT4 | TRELLIS_COMB | Post-route Fmax | Router1 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| CORES=1 | 10,139 | 4,953 | 29 | 837 | 1,353 | 145 | 11,957 / 24,288 (49%) | 12,485 / 24,288 (51%) | 67.81 MHz | 13.53 s |
| CORES=2 | 11,471 | 5,541 | 37 | 954 | 1,605 | 162 | 13,523 / 24,288 (55%) | 14,095 / 24,288 (58%) | 58.74 MHz | 14.27 s |
| CORES=4 | 14,745 | 6,719 | 53 | 1,165 | 2,253 | 219 | 17,219 / 24,288 (70%) | 17,879 / 24,288 (73%) | 60.42 MHz | 21.25 s |

All three builds meet the 25 MHz constraint. Each build also has 24 TRELLIS_DPR16X4 and one
USRMCLK primitive. The four-core build uses 53 of the 56 DP16KD blocks (94%), the two-core build
37 (66%), and the single-core build 29 (51%). The four-core build is the default.

## Hardware check

The check needs a blank store; the topic target wipes the flash journal with the TEST image and
programs the normal image first. It makes a 256-leaf key from the onboard ring oscillators,
exports the seed once in memory, and compares the device's public key, first stateful signature
(counter 0, 548 bytes), and stateless signature (5,777 bytes) with the draft reference derived
from that seed. It also checks that the stateful signature advances the counter to 1 and the
stateless signature leaves it there. No seed is printed or written to disk.

Four-core build output excerpt:

```text
port: <resolved by the gate> baud=115200 clock_hz=25000000
initial: state=no key public_key=no test=False memory_bad=False
keygen-reference: ok
keygen: len=48 seed_exported=yes clocks=41771707 device_ms=1670.9 host_ms=1849.9 state=ready left=256
stateful-reference: ok
stateful: len=548 counter=0 sign_clks=15835 total_clks=59932 device_ms=0.6 host_ms=72.9
after-stateful: state=ready used=1 left=255 prepared=True
counter-advanced: ok
stateless-reference: ok
stateless: len=5777 sign_clks=33662679 total_clks=33662855 device_ms=1346.5 host_ms=1912.0
stateless-left-counter: ok
final: state=ready used=1 left=255
hw_check: PASS
```

`device_ms` follows the hashing clocks field used by the host; `total_clks` is the whole request
including the flash reserve writes. The signature hashing clocks vary with the leaf.

Single-core build measurements:

| Operation | Request clocks (total) | Device time | Host time | Bytes |
|---|---:|---:|---:|---:|
| Key generation, 256-leaf key | 147,505,105 | 5,900.2 ms | 6,349.2 ms | 48-byte seed |
| Stateful sign, counter 0 | 47,635 (91,821) | 1.9 ms | 75.8 ms | 548 |
| Stateless sign | 118,089,330 (118,089,506) | 4,723.6 ms | 5,288.0 ms | 5,777 |

Two-core build measurements from the same check:

| Operation | Request clocks (total) | Device time | Host time | Bytes |
|---|---:|---:|---:|---:|
| Key generation, 256-leaf key | 75,592,280 | 3,023.7 ms | 3,290.9 ms | 48-byte seed |
| Stateful sign, counter 0 | 19,657 (63,754) | 0.8 ms | 71.2 ms | 548 |
| Stateless sign | 60,595,563 (60,595,739) | 2,423.8 ms | 2,987.1 ms | 5,777 |

The single-core, two-core, and four-core builds passed every reference and counter check.

## Persistence check

`tools/persist_check.py` runs after a TEST-image wipe and a normal image program. It makes a key,
signs 45 stateful messages with each counter compared against the draft reference, reloads the
same bitstream through the gate, checks the restored public key and counter, and signs one more
stateful message at counter 45.

Four-core run:

```text
initial: state=no key public_key=no test=False memory_bad=False
keygen-reference: ok
keygen: len=48 seed_exported=yes clocks=41771699 device_ms=1670.9 host_ms=1890.2 state=ready left=256
stateful-loop-reference: ok checked=45 counter=44 used=45 host_ms_total=4771.6
stateful-timing: first_total_clks=71493 first_ms=2.86 max_total_clks=1035740 max_ms=41.43 max_index=21
stateful-loop-counter: ok used=45 left=211
public-key-persisted: ok
state-persisted: ok state=ready used=45 left=211 prepared=True
after-reconfigure: state=ready public_key=same used=45 left=211 prepared=True memory_bad=False
persisted-signature-reference: ok counter=45 host_ms=147.7
counter-continued: ok used=46 left=210
final: state=ready used=46 left=210
persist_check: PASS
```

`max_index=21` is the stateful signature that crossed a sector compaction. The 45 signatures write
34 journal entries each and cross more than one compaction. A direct read of the two journal
sectors after the run showed the two generations of header, snapshot, and commit markers with
valid CRCs, no torn entries, and a reconstructed key record and slot records at counters 45 and
46; the raw dump is not stored in the tree.

## Seed statistics

A `TEST=1` build exposes the host seed-in window and the wipe command. `tools/seed_check.py`
samples the ring-oscillator source from that image, wipes the key between samples through the
flash journal, exports each 48-byte seed in memory only, and prints bias and distance statistics.
It follows the statistics in `upstream/host/seed_check.py` and reuses the raw serial opener from
`tools/hw_check.py`.

```sh
make CORES=4 TEST=1 program   # test image: wipe and seed-in enabled
python3 tools/seed_check.py --samples 64
make CORES=4 program          # restore the normal image
```

The run on 2026-12-16 with the flash store produced 64 distinct seeds and 64 distinct public keys
from 64 samples in 124 s. Observed: 49.691 % ones over 24,576 bits (z = -0.97); per bit position
least 29.7 % and most 71.9 %, largest |z| 3.50, positions beyond 4 sigma 0; sum of z^2 over
positions 428 against 384 +- 28; byte chi-square 212 against 255 +- 23; adjacent bits equal
50.216 % (z = +0.68); bits differing between consecutive seeds mean 193.3 (standard error 1.23),
least 165 and most 215; over all 2,016 pairs least 156 and most 226; longest run of one value 13;
ones in each third 48.84 %, 50.65 %, 49.58 %. The image was then replaced with the normal build.

The threshold is a smoke test for obvious failure; it does not qualify the entropy of the source.

## Entropy measurement

`tools/entropy_check.py` reads the test-only `SOURCE_RAW` register while `SOURCE_RUN` keeps the
ring oscillators running. Each read returns the 32 newest samples of the bit the seed source folds
into a seed bit at 25 MHz, so each word is 32 consecutive samples and the words are separated by
UART round trips. The check runs on the TEST image and does not change the key.

Acceptance criteria: bit balance and adjacent-sample equality within 1 percentage point of 50 %;
within-word lag equality, lags 1 to 31, within 2 points of 50 %; per-position share within 5 sigma;
longest run of one value at most log2(total bits) + 20; IID, lag, and Markov min-entropy estimates
at least 0.9 bits per raw sample.

```sh
make -C labs/metasmile/shrincs-ecp5 entropy-check-ecp5 CORES=4
```

Run on 2026-12-16 with the four-core TEST image:

```text
port: /dev/cu.usbmodem321302 raw words: 32768 (1048576 bits) in 108 s
ones: 50.076 % (deviation +0.076 points, z = +1.55; limit 1 point)
per bit position in a word: least 49.50 %, most 50.53 %, largest |z| 1.93 (limit 5)
adjacent samples equal: 50.108 % (deviation +0.108 points, z = +2.18; limit 1 point)
within-word lag equality, lags 1 to 31: largest deviation 0.797 points at lag 7 (z = -14.42; limit 2 points)
longest run of one value: 19 (limit 40)
min-entropy estimates: iid 0.998, lag 0.977, Markov 0.995 bits per raw sample (limit 0.9)
entropy_check: PASS
```

The within-word lag test detects a small periodic structure: equal pairs at lag 7 are 0.797 points
below 50 %, a 14.4-sigma effect at this sample size. The deviation stays below the 2-point limit
and the entropy estimates stay above 0.9 bits per raw sample, but the structure is a property of
the ring bank at the 25 MHz sampling clock rather than sampling noise. The measurement covers the
sampled raw bit; it does not prove entropy quality, cover temperature, voltage, or aging, or test
the 1,024-sample fold. The 64-seed test covers the fold and key path at smoke-test strength.

## Counter proof

`upstream/formal/run.sh proof` checks `rtl/store.v` unchanged with SymbiYosys (`sby`
v0.71-7-gb21f778, bitwuzla and yices). All 13 proof layers passed in 255 s total: `pf_srel` 128 s,
`pf_load` 51 s, `pf_readback` 27 s, `pf_rgrel` 18 s, and the remaining layers under 9 s each. The
proof covers the store alone under the assumptions in `upstream/formal/README.md`; it does not
cover the flash adapter, the memory port, the signer, or this board's reset.

## Host protocol

The device exposes the upstream `regio` register bridge over the iCELink USB CDC at 115200 8N1.
A frame is a function byte, address, count, optional data, and CRC-16 (Modbus). The signer page
and record window follow `upstream/docs/regmap.md`; a signing request is the 40-byte record that
`upstream/host/records.py` builds, and the response carries the signature and counter. The port
uses the upstream protocol without changes. `tools/hw_check.py` supplies a macOS and Linux raw
serial opener and reuses the upstream `host` modules unmodified. A captured exchange is the
`hw_check.py` output above.

## Limits

- The store is a journal in the on-board W25Q256JV flash at 4 MiB. The key and counter survive
  reconfiguration and bitstream rewrites at offset 0. Chip erase, journal erasure, flash faults,
  and rollback by a host with flash access are the failure modes described under Flash store.
- The oscillator bank passes the bias and min-entropy thresholds under Entropy measurement on one
  board at room conditions, with a measured 0.797-point lag 7 deviation below the 2-point limit.
  The 1,024-sample fold is covered only by the 64-seed smoke test, the upstream limits call the seed
  source unqualified, and temperature, voltage, aging, and physical characterisation were not
  tested.
- One key at a time, testnet scope, no secure boot or bitstream authentication, no side-channel
  hardening, and no stateful restore path. The upstream limits in `upstream/docs/limits.md` apply.
- BIP39 seed-word derivation is not implemented. The exported 48-byte seed is the raw key seed.
- Supply chain trust is outside this artifact: the FPGA, flash, programmer, and toolchain are
  trusted inputs.

## Provenance and licenses

The upstream signer, counter, and verifier are MIT (Node Labs), copyright 2026. The draft
reference is CC0-1.0 OR MIT. The copied and new files keep the upstream notice in
`upstream/LICENSE`. The repository source and tools follow the repository licensing map.
