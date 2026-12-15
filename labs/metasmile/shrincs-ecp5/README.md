# SHRINCS signer on ECP5

An OSless research topic on moving the SHRINCS signer circuit from Efinix
FPGA targets to the iCEsugar-Pro board with an ECP5-25F. The artifact is a
hardware signing and presentation token: plain digital logic with no
processor, firmware, or operating system; a one-time-key counter in
non-volatile storage; a ring-oscillator seed source; and a host link for
signing requests, responses, and verification vectors. The scope is testnet
and small-value demonstration. A later step may apply the scheme and a
presentation record to Kleis, with address, signature, and presentation time
recorded in Ktema and the same bytes recomputed on another chip.

The topic has no runs yet. The blocks under Open questions are claims: each
states an expectation with no observation and closes when a run names it with
`answers:`.

## Upstream sources

Source inspection on 2026-12-16 covers the default branch of each
repository.

- Signer circuit: https://git.nodelabs.ca/experimental/shrincs-signer at `ecb5b47da8e49366135ceb3217bfe13d5fa0c108`, MIT License, Node Labs. `rtl/` is plain Verilog-2001; `model/` is its Python model; `ref/shrincs-bip/` is the vendored BIP reference implementation; `formal/` holds the SymbiYosys proof; `fpga/` holds the Efinix builds.
- Counter store: https://git.nodelabs.ca/experimental/shrincs-counter at `015ace533b09f0ce16cae8cfd9a8ae954d5635b5`, MIT License, Node Labs. `rtl/counter_store.v` and its proof are here.
- Verifier: https://git.nodelabs.ca/experimental/shrincs-fpga at `7f36f345b6af4ae0dfa0335f1e9e6ff4d0a2a76c`, MIT License, Node Labs.
- SHRINCS specification: BIP 363 draft at https://github.com/bitcoin/bips/pull/2407, text at https://raw.githubusercontent.com/SHRINCS/shrincs-bip/main/SHRINCS.md, license CC0-1.0 OR MIT. Reference implementation: https://github.com/SHRINCS/shrincs-bip.
- iCEsugar-Pro: https://github.com/wuxx/icesugar-pro. LFE5U-25F-6BG256C, 24K LUT, 56 18Kb sysMEM blocks, 28 18x18 multipliers, 32 MB SDRAM, 32 MB SPI flash, 25 MHz clock on P6, on-board iCELink with USB CDC and JTAG.
- ECP5 SHA-256 core: https://github.com/ayoub-ac/sha256-fpga-core. GPL-3.0-or-later or commercial; its README marks the core unverified and reports 1,829 LUT4 and 1,067 FF on LFE5UM-25 before place and route.
- Background on the upstream design: X posts from Peter Rizun at https://x.com/PeterRizun/status/2131189321806094567, https://x.com/PeterRizun/status/2132537457782776080, and https://x.com/PeterRizun/status/2129416842615906388; Blockstream SHRINCS+ challenge at https://blog.blockstream.com/shrincspl-us-challenge; Gate analysis at https://web.gate.it/zh-tw/learn/articles/bitcoin-shrincs-post-quantum-signature.

## Upstream layout

The signer repository notes state that plain Verilog-2001 lives in `rtl/`
and code for one FPGA family lives only under `fpga/`. The tree matches that
boundary.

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

The iCEsugar-Pro LFE5U-25F-6BG256C has 24K LUT and 56 18Kb sysMEM blocks.
The reported LUT counts fit inside 24K LUT. The reported memory counts are
above 56 blocks, and memory block sizes differ between the two families, so
the memory mapping stays the resource-fit claim.

The signer's own `rtl/sha_core.v` takes 69 clocks per block and keeps its
state in block RAM. The external ECP5 SHA-256 core reports 1,829 LUT4 and
1,067 FF on LFE5UM-25 post-synthesis and pre-place-and-route; its README
marks the core and its numbers unverified, and its license is
GPL-3.0-or-later or commercial.

## Differences for the port

- State counter: upstream keeps the counter in an I2C FRAM behind `nv_i2c.v`. The board carries 32 MB SPI flash (W25Q256JV); the counter repository's SPI FRAM port `nv_spi.v` is marked simulated only. Counter integrity across power loss on the board flash is unmeasured.
- Seed source: upstream uses eight ring oscillators of different lengths, sampled by the clock and XORed; its limits note calls the source unqualified, with one liveness check and no entropy estimate. ECP5 has no TRNG primitive, so the Efinix `EFX_LUT4` bank has to be replaced with an ECP5 oscillator bank and measured.
- Host link: the on-board iCELink provides USB CDC, and the upstream device exposes a UART command interface. Upstream `host/` and `docs/regmap.md` define the command and register interface; a minimal protocol for this topic is the host-protocol claim.
- Toolchain: ECP5 uses Yosys and nextpnr-ecp5. The proof uses SymbiYosys with yosys, bitwuzla, and yices; upstream documents the signer proof at about 3.5 to 4 minutes for 13 runs, and the counter proof at seven seconds.

## Open questions

Each block below is a claim. A run that answers a claim names it with
`answers:`.

view:      ecp5-build
target:    iCEsugar-Pro, LFE5U-25F-6BG256C
expected:  the upstream signer lints and synthesizes with Yosys and nextpnr-ecp5 after fpga/common/ro_bank.v is replaced by an ECP5 oscillator bank, without the Efinix build flow

view:      resource-fit
target:    LFE5U-25F-6BG256C
expected:  synthesis and place-and-route report LUT, flip-flop, sysMEM and timing figures for the signer with four SHA-256 cores, and the design fits the 25F at the stated clock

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
expected:  public keys, stateful signatures and stateless signatures match the reference byte for byte, and 12-word seed derivation matches BIP39 vectors

## Artifact

When the topic has runs, it carries the RTL and constraints, BOM, test
vectors, measurement logs, formal verification logs, and a byte-level
protocol description with reproduction commands. The signer output is checked
against the BIP 363 reference implementation, and 12-word seed derivation
against BIP39 vectors.

## Boundaries

This topic is a research artifact for testnet and small-value demonstrations.
It makes no commercial product, audit, certification, or custody claim. It
reports what the SHRINCS scheme does on this board and makes no security proof
claim for the scheme. SHRINCS is a BIP 363 draft with no mainnet activation
plan.

Supply-chain trust stays a limit: the chip, the bitstream, and its source are
trusted inputs here. The later Kleis step adds a Ktema record and attestation
demo for the bitstream digest and presentation history.

Upstream signer, counter, and verifier are MIT (Node Labs). The BIP text and
reference implementation are CC0-1.0 OR MIT. The external ECP5 SHA-256 core is
GPL-3.0-or-later or commercial and marked unverified by its author. Copies
keep the notices.

## Position

The reported LUT count is inside the 25F's 24K LUT, and the upstream RTL
already separates the portable logic from the Efinix flow. The memory fit, the
counter over board flash, the oscillator source, the proof run on the port,
and the host link remain claims until a run answers them.
