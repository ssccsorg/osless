# SHRINCS signer on iCEsugar-Pro

The Node Labs SHRINCS signer circuit ported from its Efinix targets to the iCEsugar-Pro
(LFE5U-25F-6BG256C). The device is plain digital logic on the FPGA with no processor, firmware, or
operating system. It is a research artifact for testnet and small-value demonstrations.

The circuit runs on the board. One-, two-, and four-core builds produce a 48-byte public key and
both SHRINCS signature forms, and every byte matches the vendored draft reference when the
device's exported seed is fed to the reference implementation. The block-RAM key and counter
store is volatile by design in this phase: reconfiguring the FPGA erases them.

## Sources and port changes

`upstream/` is an unmodified copy of `shrincs-signer` at commit
`ecb5b47da8e49366135ceb3217bfe13d5fa0c108` (MIT License, Node Labs). Its `ref/shrincs-bip/`
subtree is the vendored draft reference, CC0-1.0 OR MIT at the author's option.

The port lives beside the copy:

- `rtl/top.v` instantiates `signer_card` with the 25 MHz board clock, 115200 baud UART,
  `FRAM_BYTES=0`, the block-RAM store `nv_ram`, and the ECP5 oscillator bank. It holds reset for
  65,536 clocks after configuration.
- `rtl/ro_bank_ecp5.v` replaces `upstream/fpga/common/ro_bank.v` with eight LUT4 ring oscillators
  and the same interface. The rings free-run and `en` gates the sampled output.
- `rtl/regio_rtu_rx.v` is a copy of `upstream/rtl/regio/regio_rtu_rx.v` with one change: the frame
  buffer write moved to its own clocked process. Yosys mapped the original 576-byte receive buffer
  to 4,608 flip-flops and 4,595 LUT4s, which blocked routing; the separate write infers one
  DP16KD. The transmit buffer already inferred block RAM.
- `rtl/pins.lpf` constrains P6 at 25 MHz, the iCELink UART on B9 and A9, and the LED on A12. Bank 1
  is 3.3 V because the iCELink UART shares it.
- `sim/` holds a small LUT4 simulation model and a lint waiver file for Verilator.
- `tools/hw_check.py` drives the upstream host protocol through a portable raw serial opener,
  exports the key seed in memory, compares the key and both signatures byte for byte with the
  draft reference, and checks the counter transition. It does not print or store the seed.
- `tools/seed_check.py` samples the ring-oscillator seed source from a TEST image, wipes the key
  between samples, and prints bias and distance statistics without printing any seed.
- `Makefile` builds with Yosys, nextpnr-ecp5, and ecppack. `CORES` defaults to 4 and `TEST`
  defaults to 0. The `program` target calls `tools/gates/bench.py flash icesugar-pro`, which uses
  the flash unit and the board's PB7 release pin.

A `DCCA` buffer on the reset net was removed after the board did not answer with it; the direct
reset build answers. The external ECP5 SHA-256 core listed in the topic notes was not used; the
port maps the upstream `rtl/sha_core.v` onto ECP5 block RAM.

## Build and run

Run from this directory with the CAD tools, `icesprog`, and Python on `PATH` (or in the toolbox
`cad` image):

```sh
make lint
make synth CORES=4
make bitstream CORES=4
make program
python3 tools/hw_check.py
```

`make bitstream CORES=1` builds the single-core variant and `make bitstream CORES=2` builds the
two-core variant. `TEST=1` builds the bench image (`shrincs_icesugar_pro_c4_test.bit`) with the
seed-in window and wipe enabled; it is for the seed statistics below. `make program` requires the
gate and the attached board; `python3 tools/hw_check.py` resolves the serial port through the same
gate. The equivalent gate commands are:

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
| CORES=1 | 8,866 | 4,185 | 28 | 687 | 1,201 | 144 | 10,384 / 24,288 (42%) | 10,828 / 24,288 (44%) | 61.60 MHz | 9.42 s |
| CORES=2 | 10,501 | 4,773 | 36 | 799 | 1,579 | 177 | 12,243 / 24,288 (50%) | 12,735 / 24,288 (52%) | 61.77 MHz | 15.35 s |
| CORES=4 | 13,005 | 5,951 | 52 | 1,021 | 2,012 | 204 | 15,191 / 24,288 (62%) | 15,775 / 24,288 (64%) | 44.46 MHz | 18.48 s |

All three builds meet the 25 MHz constraint. The four-core build uses 52 of the 56 DP16KD blocks
(92%), the two-core build 36 (64%), and the single-core build 28 (50%). The four-core build is the
default.

## Hardware check

The check runs after a reconfiguration, so the block-RAM store starts empty. It makes a 256-leaf
key from the onboard ring oscillators, exports the seed once in memory, and compares the
device's public key, first stateful signature (counter 0, 548 bytes), and stateless signature
(5,777 bytes) with the draft reference derived from that seed. It also checks that the stateful
signature advances the counter to 1 and the stateless signature leaves it there. No seed is
printed or written to disk.

Four-core build output excerpt:

```text
port: <resolved by the gate> baud=115200 clock_hz=25000000
initial: state=no key public_key=no test=False memory_bad=False
keygen-reference: ok
keygen: len=48 seed_exported=yes clocks=41771697 device_ms=1670.9 host_ms=1850.2 state=ready left=256
stateful-reference: ok
stateful: len=548 counter=0 sign_clks=17474 total_clks=17800 device_ms=0.7 host_ms=72.2
after-stateful: state=ready used=1 left=255 prepared=True
counter-advanced: ok
stateless-reference: ok
stateless: len=5777 sign_clks=33662704 total_clks=33662812 device_ms=1346.5 host_ms=1936.0
stateless-left-counter: ok
final: state=ready used=1 left=255
hw_check: PASS
```

Single-core build measurements:

| Operation | Device clocks | Device time | Host time | Bytes |
|---|---:|---:|---:|---:|
| Key generation, 256-leaf key | 147,505,053 | 5,900.2 ms | 6,344.1 ms | 48-byte seed |
| Stateful sign, counter 0 | 40,665 | 1.6 ms | 71.7 ms | 548 |
| Stateless sign | 118,089,317 | 4,723.6 ms | 5,310.8 ms | 5,777 |

Two-core build measurements from the same check:

| Operation | Device clocks | Device time | Host time | Bytes |
|---|---:|---:|---:|---:|
| Key generation, 256-leaf key | 75,592,333 | 3,023.7 ms | 3,286.8 ms | 48-byte seed |
| Stateful sign, counter 0 | 24,987 | 1.0 ms | 71.8 ms | 548 |
| Stateless sign | 60,595,535 | 2,423.8 ms | 3,018.0 ms | 5,777 |

The single-core and two-core builds also passed every reference and counter check.

## Seed statistics

A `TEST=1` build exposes the host seed-in window and the wipe command. `tools/seed_check.py`
samples the ring-oscillator source from that image, wipes the key between samples, exports each
48-byte seed in memory only, and prints bias and distance statistics. It follows the statistics
in `upstream/host/seed_check.py` and reuses the raw serial opener from `tools/hw_check.py`.

```sh
make CORES=4 TEST=1 program   # test image: wipe and seed-in enabled
python3 tools/seed_check.py --samples 64
make CORES=4 program          # restore the normal image
```

The run on 2026-12-16 produced 64 distinct seeds and 64 distinct public keys from 64 samples in
123 s. Observed: 49.764 % ones over 24,576 bits (z = -0.74); per bit position least 31.2 % and
most 67.2 %, largest |z| 3.00, positions beyond 4 sigma 0; sum of z^2 over positions 372 against
384 ± 28; byte chi-square 248 against 255 ± 23; adjacent bits equal 49.759 % (z = -0.75); bits
differing between consecutive seeds mean 192.6 (standard error 1.23); over all 2,016 pairs least
162 and most 238; longest run of one value 12; ones in each third 49.51 %, 49.40 %, 50.38 %. The
sample passes these smoke-test checks: distinct seeds and keys, global and adjacent |z| below 4,
no bit position beyond 4 sigma, per-position and byte chi-square inside three sigma, and longest
run below twice log2 of the bit count. The image was then replaced with the normal build.

The threshold is a smoke test for obvious failure; it does not qualify the entropy of the source.

## Counter proof

`upstream/formal/run.sh proof` checks `rtl/store.v` unchanged with SymbiYosys (`sby`
v0.71-7-gb21f778, bitwuzla and yices). All 13 proof layers passed in 255 s total: `pf_srel` 128 s,
`pf_load` 51 s, `pf_readback` 27 s, `pf_rgrel` 18 s, and the remaining layers under 9 s each. The
proof covers the store alone under the assumptions in `upstream/formal/README.md`; it does not
cover the memory port, the signer, or this board's reset.

## Host protocol

The device exposes the upstream `regio` register bridge over the iCELink USB CDC at 115200 8N1.
A frame is a function byte, address, count, optional data, and CRC-16 (Modbus). The signer page
and record window follow `upstream/docs/regmap.md`; a signing request is the 40-byte record that
`upstream/host/records.py` builds, and the response carries the signature and counter. The port
uses the upstream protocol without changes. `tools/hw_check.py` supplies a macOS and Linux raw
serial opener and reuses the upstream `host` modules unmodified. A captured exchange is the
`hw_check.py` output above.

## Limits

- The store is block RAM (`FRAM_BYTES=0`, `nv_ram`). Key and counter vanish on reconfiguration;
  no FRAM or SPI flash persistence driver is implemented in this phase. The topic README records
  the counter-persistence claim as failed for this board.
- The oscillator bank was exercised by making keys and by the 64-seed statistical smoke test
  above. No entropy estimator or qualification was run, and the upstream limits call the seed
  source unqualified.
- One key at a time, testnet scope, no secure boot or bitstream authentication, no side-channel
  hardening, and no stateful restore path. The upstream limits in `upstream/docs/limits.md` apply.
- BIP39 seed-word derivation is not implemented. The exported 48-byte seed is the raw key seed.

- Supply chain trust is outside this artifact: the FPGA, programmer, and toolchain are trusted
  inputs.

## Provenance and licenses

The upstream signer, counter, and verifier are MIT (Node Labs), copyright 2026. The draft
reference is CC0-1.0 OR MIT. The copied and new files keep the upstream notice in
`upstream/LICENSE`. The repository source and tools follow the repository licensing map.
