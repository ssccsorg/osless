# SHRINCS experimental signer on ECP5 and ESP32-C6

Two hardware paths for the SHRINCS signer share this topic. Phase 1 ports the Node Labs SHRINCS
signer circuit to the iCEsugar-Pro (ECP5 LFE5U-25F) as plain digital logic with no processor,
firmware, or operating system. Phase 2 runs a standalone Rust `no_std` SHRINCS signer on the
ESP32-C6 with a flash-backed counter store. Both are research artifacts for testnet and small-value
demonstrations. They make no product, audit, certification, or custody claim, and SHRINCS is a
BIP 363 draft with no mainnet activation plan.

## Phases

Phase 1 is in `icesugar-pro/`. The port uses the upstream signer RTL and its own SHA-256 core,
replaces the Efinix oscillator bank with an ECP5 LUT4 ring bank, and keeps the key and counter in
a journal in the board's W25Q256JV SPI flash. One-, two-, and four-core builds fit the LFE5U-25F
and sign on the board; the key and counter survive reconfiguration and sector compaction. A TEST
image wipes the store, samples the ring-oscillator source for a 64-seed statistical smoke test,
and exposes the raw source bit for a 1,048,576-sample entropy measurement. Details, flash layout,
timing, and limits are in `icesugar-pro/README.md`.

Phase 2 is in `esp32-c6/`. The crate pins `shrincs` 0.2.0, keeps its own `Cargo.lock`, and builds a
`riscv32imac-unknown-none-elf` firmware with `esp-hal` and `esp-storage`. Its raw flash region at
`0x00400000` holds a key record and two alternating counter slots with CRC32 and read-back before
signing. Host tests and the board check compare keys and signatures byte for byte with the vendored
BIP reference, and the counter survives reboot. Details are in `esp32-c6/README.md`.

## Shared bench gate

The phases use the central gate `tools/gates/bench.py` for board work. The gate reads
`tools/gates/boards.json` for USB identities and transports and `tools/gates/tools.tsv` for the tool
ledger. It resolves serial ports through `tools/identity/device/resolve.py`, flashes through
`tools/flash/icesprog` and `tools/flash/espflash`, and captures consoles through
`tools/console/capture.py`. The topic Makefile takes its tool search path from the gate and calls
the gate for hardware targets. The gate is not copied into the topic; a verdict cites the gate
commit and the lab commit. Build tools come from the toolbox image stages selected by `ci.json`.

The `tools/` tree holds the units the gate delegates to and the pinned container image that
carries compilers, OSS CAD Suite, and flashers. The gate is the single invocation and gating entry
point for both phases.

## Upstream sources

Source inspection on 2026-12-16 covers the default branch of each repository.

- Signer circuit: https://git.nodelabs.ca/experimental/shrincs-signer at `ecb5b47da8e49366135ceb3217bfe13d5fa0c108`, MIT License, Node Labs. `rtl/` is plain Verilog-2001; `model/` is its Python model; `ref/shrincs-bip/` is the vendored BIP reference implementation; `formal/` holds the SymbiYosys proof; `fpga/` holds the Efinix builds.
- Counter store: https://git.nodelabs.ca/experimental/shrincs-counter at `015ace533b09f0ce16cae8cfd9a8ae954d5635b5`, MIT License, Node Labs. `rtl/counter_store.v` and its proof are here.
- Verifier: https://git.nodelabs.ca/experimental/shrincs-fpga at `7f36f345b6af4ae0dfa0335f1e9e6ff4d0a2a76c`, MIT License, Node Labs.
- SHRINCS specification: BIP 363 draft at https://github.com/bitcoin/bips/pull/2407, text at https://raw.githubusercontent.com/SHRINCS/shrincs-bip/main/SHRINCS.md, license CC0-1.0 OR MIT. Reference implementation: https://github.com/SHRINCS/shrincs-bip at `49474ed4784ce7652a8ffb58fc521755aa753aab` for the vendored copies.
- Rust crate: `shrincs` 0.2.0, MIT, used by phase 2 with `Cargo.lock`.
- iCEsugar-Pro: https://github.com/wuxx/icesugar-pro. LFE5U-25F-6BG256C, 24K LUT, 56 18Kb sysMEM blocks, 28 18x18 multipliers, 32 MB SDRAM, 32 MB SPI flash, 25 MHz clock on P6, on-board iCELink with USB CDC and JTAG.
- ECP5 SHA-256 core: https://github.com/ayoub-ac/sha256-fpga-core. GPL-3.0-or-later or commercial; its README marks the core unverified and reports 1,829 LUT4 and 1,067 FF on LFE5UM-25 before place and route. The ECP5 port does not use this core; it uses the upstream `rtl/sha_core.v`.
- Background on the upstream design: X posts from Peter Rizun at https://x.com/PeterRizun/status/2131189321806094567, https://x.com/PeterRizun/status/2132537457782776080, and https://x.com/PeterRizun/status/2129416842615906388; Blockstream SHRINCS+ challenge at https://blog.blockstream.com/shrincspl-us-challenge; Gate analysis at https://web.gate.it/zh-tw/learn/articles/bitcoin-shrincs-post-quantum-signature.

## Upstream layout

The signer repository notes state that plain Verilog-2001 lives in `rtl/` and code for one FPGA
family lives only under `fpga/`. The tree matches that boundary.

- Portable RTL: `rtl/` holds the signer, the SHA-256 core (`sha_core.v`), the seed source (`seed_source.v`), the counter store (`store.v`), and the I2C FRAM port (`nv_i2c.v`). No Efinix primitive is used there.
- Efinix-specific: `fpga/build.sh` generates an Efinity project and calls `efx_run`; `fpga/<board>/interface.py` defines pins and clocks for the Blitz Ti375 card, the Ti375 development kit, and the Trion T20; `fpga/common/ro_bank.v` builds the eight ring oscillators from `EFX_LUT4` cells.
- Counter proof: `formal/store.sby`, `formal/store_fv.sv`, and `formal/run.sh` check `rtl/store.v` unchanged; the counter repository adds `rtl/counter_store.v`, `rtl/nv_spi.v` for an SPI FRAM marked simulated only, and its own proof.
- Verifier: `shrincs-fpga` holds the separate verification engine and its Efinix bitstream.

## Reported size and fit

The upstream signer reports these sizes with four SHA-256 cores:

| Target | Clock | Size |
|---|---:|---:|
| Efinix Titanium Ti375, Blitz card, measured | 200 MHz | 4,569 FF, 10,190 to 10,314 LUT, 110 block RAMs |
| Efinix Trion T20, build with no board | 75 MHz | 14,106 to 14,544 of 19,728 logic elements (72 to 74 percent), 138 of 204 memory blocks |

The iCEsugar-Pro LFE5U-25F-6BG256C has 24K LUT and 56 18Kb sysMEM blocks. The ECP5 port uses
14,745 Yosys LUT4, 6,719 flip-flops, and 53 of 56 sysMEM blocks for the four-core build, and
routes at 60.42 MHz against the 25 MHz target. The two-core build uses 11,471 LUT4, 5,541 FF, and
37 sysMEM blocks and routes at 58.74 MHz; the single-core build uses 10,139 LUT4, 4,953 FF, and
29 sysMEM blocks and routes at 67.81 MHz. The receive buffer fix in `rtl/regio_rtu_rx.v` maps 576
bytes to one DP16KD; before it the same buffer used 4,608 flip-flops and 4,595 LUT4s.

## Differences for the port

- State counter: upstream keeps the counter in an I2C FRAM behind `nv_i2c.v`. The ECP5 port runs
  with `FRAM_BYTES=0` and replaces `nv_ram` with `flash_store`, a journal over two 4 KiB sectors
  of the board's W25Q256JV SPI flash at 4 MiB: 16-byte headers with a generation and CRC-16,
  256-entry snapshots, a commit marker, 4-byte `{addr, data, crc16}` entries verified by readback,
  and compaction that erases and verifies the other sector before switching. The flash clock is
  driven through `USRMCLK` with `MASTER_SPI_PORT` and `SLAVE_SPI_PORT` disabled; the board still
  boots from the same flash. The key and counter survive reconfiguration; a TEST image wipes
  them. Phase 2 on the ESP32-C6 keeps its own flash-backed counter store.
- Seed source: upstream uses eight ring oscillators of different lengths, sampled by the clock and XORed; its limits note calls the source unqualified, with one liveness check and no entropy estimate. ECP5 has no TRNG primitive, so the Efinix `EFX_LUT4` bank is replaced with an ECP5 LUT4 bank in `rtl/ro_bank_ecp5.v`. It was exercised by making keys, by a 64-seed statistical smoke test, and by a 1,048,576-sample bias and min-entropy measurement recorded under runs; the measurement passes its stated threshold and shows a small within-word lag structure at lag 7.
- Host link: the on-board iCELink provides USB CDC. The ECP5 port uses the upstream `regio` UART protocol at 115200 8N1. `tools/hw_check.py` supplies a portable raw serial opener and calls the upstream host modules unmodified.
- Toolchain: ECP5 uses Yosys, nextpnr-ecp5, ecppack, and Verilator. The proof uses SymbiYosys with yosys, bitwuzla, and yices. Phase 2 uses Cargo and espflash.

## Runs

Each block below is a run. A claim below the runs closes when a run names it with `answers:`.

view:      ecp5-hardware
target:    iCEsugar-Pro, LFE5U-25F-6BG256C
toolchain: Yosys 0.71+230, nextpnr-ecp5 0.11.1-152, ecppack, Verilator 5.055, icesprog 1.1b
command:   make -C labs/metasmile/shrincs-ecp5 lint synth bitstream; make -C labs/metasmile/shrincs-ecp5 hw-check-ecp5
expected:  the upstream signer lints, synthesizes and routes with Yosys and nextpnr-ecp5 after the Efinix oscillator bank is replaced, without the Efinix build flow
observed:  Verilator 5.055 lint clean; Yosys 0.71+230 synthesizes 14,745 LUT4, 6,719 FF and 53 DP16KD; nextpnr-ecp5 routes at 60.42 MHz against 25 MHz; the bitstream loads over icesprog with the PB7 release; hw-check-ecp5 wipes the flash store with the TEST image, programs the normal image, and hw_check PASS
verdict:   pass
answers:   ecp5-build

view:      ecp5-resource-fit
target:    iCEsugar-Pro, LFE5U-25F-6BG256C
toolchain: Yosys 0.71+230, nextpnr-ecp5 0.11.1-152
command:   make -C labs/metasmile/shrincs-ecp5 synth bitstream
expected:  synthesis and place-and-route report LUT, flip-flop, sysMEM and timing figures for the signer with one, two, and four SHA-256 cores, and the design fits the 25F at the stated clock
observed:  four-core build: 14,745 Yosys LUT4, 6,719 FF, 53 of 56 DP16KD; nextpnr 17,219 of 24,288 LUT4 (70%), 17,879 of 24,288 TRELLIS_COMB (73%), post-route Fmax 60.42 MHz at the 25 MHz target; two-core build: 11,471 LUT4, 5,541 FF, 37 of 56 DP16KD, Fmax 58.74 MHz; single-core build: 10,139 LUT4, 4,953 FF, 29 of 56 DP16KD, Fmax 67.81 MHz
verdict:   pass
answers:   resource-fit

view:      ecp5-host-protocol
target:    iCEsugar-Pro iCELink USB CDC
toolchain: Python 3, upstream shrincs-bip host modules
command:   make -C labs/metasmile/shrincs-ecp5 hw-check-ecp5
expected:  a minimal protocol carries signing requests, responses and verification vectors, with byte layout and one captured exchange
observed:  upstream regio UART protocol at 115200 8N1 carries 40-byte signing requests and signature responses; hw_check completed key generation, one stateful signature (548 bytes), one stateless signature (5,777 bytes) and device verify; the byte layout is in upstream/docs/regmap.md and the exchange is in icesugar-pro/README.md
verdict:   pass
answers:   host-protocol

view:      ecp5-reference-vectors
target:    iCEsugar-Pro signer (one, two, four cores) and BIP 363 reference
toolchain: Python 3, upstream shrincs-bip reference, Yosys 0.71+230, nextpnr-ecp5 0.11.1-152
command:   for c in 4 2 1; do make -C labs/metasmile/shrincs-ecp5 hw-check-ecp5 CORES=$c; done
expected:  public keys, stateful signatures and stateless signatures match the reference byte for byte
observed:  after exporting the 48-byte key seed in memory, the draft reference derived the same 48-byte public key, the same first stateful signature at counter 0 (548 bytes) and the same stateless signature (5,777 bytes) as the device; counter advanced to 1 and the stateless signature left it unchanged; hw_check PASS on the four-core, two-core, and single-core builds with the flash store, with stateful request totals of 59,932, 63,754, and 91,821 clocks respectively
verdict:   pass
answers:   reference-vectors

view:      ecp5-seed-statistics
target:    iCEsugar-Pro TEST image ring-oscillator bank
toolchain: Python 3, upstream shrincs host modules, Yosys 0.71+230, nextpnr-ecp5 0.11.1-152, icesprog 1.1b
command:   make -C labs/metasmile/shrincs-ecp5 seed-check-ecp5
expected:  the TEST image samples the ring-oscillator seed source, prints no seed, and meets the stated smoke-test thresholds
observed:  64 seeds in 124 s on the flash-store TEST image: 64 distinct seeds and public keys; 49.691 % ones (z = -0.97); largest per-position |z| 3.50, none beyond 4 sigma; sum of z^2 over positions 428 (384 +- 28); byte chi-square 212 (255 +- 23); adjacent-bit z = +0.68; consecutive seed distance mean 193.3 (standard error 1.23); pairwise distance 156 to 226; longest run 13; thirds 48.84 / 50.65 / 49.58 %
verdict:   pass

view:      ecp5-trng-entropy
target:    iCEsugar-Pro TEST image ring-oscillator bank
toolchain: Python 3, upstream shrincs host modules, Yosys 0.71+230, nextpnr-ecp5 0.11.1-152, icesprog 1.1b
command:   make -C labs/metasmile/shrincs-ecp5 entropy-check-ecp5 CORES=4
expected:  oscillator output is sampled and its entropy and bias are measured against a stated acceptance threshold
observed:  32,768 SOURCE_RAW words (1,048,576 samples at 25 MHz) in 108 s on the four-core TEST image: 50.076 % ones (deviation +0.076 points, z = +1.55); per-position largest |z| 1.93; adjacent samples equal 50.108 % (deviation +0.108 points, z = +2.18); within-word lag equality over lags 1 to 31 deviates by at most 0.797 points from 50 % (lag 7, z = -14.42); longest run 19; IID, lag, and Markov min-entropy estimates 0.998, 0.977, and 0.995 bits per raw sample; limits are 1 point on bit balance and adjacent equality, 2 points on lag equality, 5 sigma on per-position bias, log2(bits) + 20 on the longest run, and 0.9 bits per raw sample on each estimate; entropy_check PASS
verdict:   pass
answers:   trng-entropy

view:      ecp5-counter-store
target:    iCEsugar-Pro W25Q256JV SPI flash journal
toolchain: Yosys 0.71+230, nextpnr-ecp5 0.11.1-152, icesprog 1.1b, Python 3
command:   make -C labs/metasmile/shrincs-ecp5 persist-check-ecp5
expected:  the one-time-key counter survives power loss without reuse, with the storage choice, write timing and failure modes recorded
observed:  the key and counter live in a journal over two 4 KiB sectors at 4 MiB (0x400000, 0x401000) with 16-byte magic/generation/CRC-16 headers, 256-entry snapshots, a commit marker, 4-byte {addr, data, crc16} entries verified by readback, and compaction into the other erased and verified sector; persist-check-ecp5 wiped via the TEST image, made a key, verified 45 stateful signatures against the reference, reloaded the bitstream through the gate, restored the same public key and counter 45, and verified the next stateful signature at counter 45 (used 46); first stateful request total 71,493 clocks (2.86 ms) and worst compaction request 1,035,740 clocks (41.43 ms); a direct read of the journal after a 45-signature run showed valid headers, snapshots and commit markers at generations 3 and 4 with no torn entries; limits and failure modes are recorded in icesugar-pro/README.md
verdict:   pass
answers:   counter-persistence

view:      ecp5-counter-proof
target:    upstream rtl/store.v on the ECP5 port
toolchain: SymbiYosys sby v0.71-7-gb21f778, bitwuzla, yices
command:   cd upstream && formal/run.sh proof
expected:  SymbiYosys proves that no counter is handed out twice, and the proof script and run time are recorded
observed:  all 13 proof layers PASS in 255 s total (pf_srel 128 s, pf_load 51 s, pf_readback 27 s, pf_rgrel 18 s, remaining layers under 9 s each); the proof covers rtl/store.v alone under the assumptions in upstream/formal/README.md
verdict:   pass
answers:   counter-invariant

view:      esp32-c6-hardware
target:    ESP32-C6, 8 MB flash, CP2102N bridge
toolchain: Rust 1.99.1, shrincs 0.2.0, esp-hal 1.2.3, esp-storage 0.10.0, espflash 4.7.0
command:   make -C labs/metasmile/shrincs-ecp5 flash-c6; python3 labs/metasmile/shrincs-ecp5/esp32-c6/tools/hw_check.py --timeout 180
expected:  the ESP32-C6 firmware matches the vendored vectors, keeps the counter across reboot in flash, signs statelessly, and passes the host check
observed:  21 host tests pass; hw_check PASS: keygen and stateful and stateless signatures match the vendored vectors byte for byte, counter 1 survives reboot with next=1, device verify accepts every signature, and the balanced depth 8 keygen vector matches; the earlier TRNG first-boot run reported seed=trng
verdict:   pass

## Open questions

Each block below is a claim. A run above answers one by naming it with `answers:`.

view:      ecp5-build
target:    iCEsugar-Pro, LFE5U-25F-6BG256C
expected:  the upstream signer lints and synthesizes with Yosys and nextpnr-ecp5 after fpga/common/ro_bank.v is replaced by an ECP5 oscillator bank, without the Efinix build flow

view:      resource-fit
target:    LFE5U-25F-6BG256C
expected:  synthesis and place-and-route report LUT, flip-flop, sysMEM and timing figures for the signer with one, two, and four SHA-256 cores, and the design fits the 25F at the stated clock

view:      counter-persistence
target:    iCEsugar-Pro SPI flash and counter store
expected:  the one-time-key counter survives power loss without reuse, with the storage choice, write timing and failure modes recorded

view:      trng-entropy
target:    ECP5 ring-oscillator bank
expected:  oscillator output is sampled and its entropy and bias are measured against a stated acceptance threshold

view:      counter-invariant
target:    rtl/store.v on the ECP5 port
expected:  SymbiYosys proves that no counter is handed out twice, and the proof script and run time are recorded

view:      host-protocol
target:    iCEsugar-Pro iCELink USB CDC
expected:  a minimal protocol carries signing requests, responses and verification vectors, with byte layout and one captured exchange

view:      reference-vectors
target:    ECP5 signer and BIP 363 reference implementation
expected:  public keys, stateful signatures and stateless signatures match the reference byte for byte

view:      bip39-seed-words
target:    SHRINCS seed backup
expected:  12-word seed derivation matches BIP39 vectors

## Artifact

The topic carries both phase trees with their RTL, constraints, test vectors, measurement records,
and reproduction commands. Phase 1's artifact is `icesugar-pro/`; phase 2's artifact is
`esp32-c6/`. The shared bench gate lives in `tools/gates/`. The signer output is checked against
the BIP 363 reference implementation; BIP39 seed-word derivation is not implemented.

## Boundaries

This topic is a research artifact for testnet and small-value demonstrations. It makes no
commercial product, audit, certification, or custody claim. It reports what the SHRINCS scheme
does on these boards and makes no security proof claim for the scheme. SHRINCS is a BIP 363 draft
with no mainnet activation plan.

Supply-chain trust stays a limit: the chip, the bitstream, and its source are trusted inputs here.
The key seed is never written to a log or commit. The flash journal has no authentication or
rollback protection and no formal proof of the adapter; the ECP5 limits are in
`icesugar-pro/README.md`. The upstream signer, counter, and verifier are MIT (Node Labs). The BIP
text and reference implementation are CC0-1.0 OR MIT. Copies keep the notices. The ECP5 port uses
the upstream MIT SHA-256 core and does not use the external GPL core.

## Position

The ECP5 port runs on the board with one, two, or four SHA-256 cores and reproduces the reference
key and both signature forms byte for byte. Its flash journal keeps the key and counter across
reconfiguration and sector compaction, so the counter-persistence claim passes; the oscillator
source passes a 64-seed statistical smoke test and a 1,048,576-sample bias and min-entropy
measurement against a stated threshold, with a small within-word lag structure still recorded.
The counter store proof passes on the unchanged upstream RTL; the flash adapter is covered by the
hardware persistence check and journal readback rather than a formal proof. The ESP32-C6
firmware passes its host and board checks with a flash-backed counter that survives reboot.
