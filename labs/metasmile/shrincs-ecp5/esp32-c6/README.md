# SHRINCS experimental signer on ESP32-C6

Standalone Rust `no_std` firmware and host-native test suite for an experimental
SHRINCS signer on an ESP32-C6. The crate pins crates.io `shrincs` 0.2.0, keeps
its own `Cargo.lock`, and reads only its own folder plus crates.io dependencies.
It does not depend on or copy the ktema, nexus, or tagma engines.

## Scope

The repository contains a host-checkable core, an ESP32-C6 firmware, and the
host tools used to flash, drive, and verify the board.

- `src/lib.rs` holds the `no_std` flash record layout, CRC32, monotonic counter
  reservation, `Signer` orchestration, and hex decoder.
- `src/firmware.rs` is the ESP32-C6 target using esp-hal 1.2.3, UART0, the
  hardware TRNG source, and esp-storage on a raw flash region.
- `src/main.rs` is the firmware entry on the bare-metal target and a small host
  CLI (`keygen`, `pubkey`, `verify`) on the host build.
- `tests/reference_vectors.rs`, `tests/signer.rs`, and `tests/store.rs` compare
  the core against the vendored BIP 363 vectors and exercise the persistent
  state machine on a simulated NOR flash.
- `tools/hw_check.py` resolves the serial port through `tools/gates/bench.py`
  and drives the UART protocol. The gate also owns flashing and boot capture.
- `ref/shrincs-bip/` is the unmodified vendored reference described in
  `ref/shrincs-bip/VENDORED.md`.

## Compatibility result

The vendored reference is commit
`49474ed4784ce7652a8ffb58fc521755aa753aab`. The `shrincs` 0.2.0 README cites
spec commit `f6ec72bce4835a4b881a759c464c34c1aeb6d7a8`. Host tests compare the
crate directly against the vendored files:

- All six rows of `ref/shrincs-bip/test_vectors/keygen.csv` match byte for byte
  for the secret key, public key, and public key extraction.
- All four rows of `ref/shrincs-bip/test_vectors/signatures_valid.csv` match
  byte for byte, including stateful signatures at counters 0, 2, and 22, the
  deterministic stateless signature with `opt_rand = None`, and the indicator
  bytes and signature lengths.
- Tests also cover tree structure parsing and capacity, UXMSS counters 0
  through 6, stateless fallback at counter 7, balanced capacity exhaustion,
  context binding, and stateful and stateless verification.

`shrincs` 0.2.0 matches every supplied vendored vector. No alternate crate
version or port was needed.

## Store layout and state rules

The firmware uses raw flash at `0x00400000` and owns 12,288 bytes, three 4,096
byte sectors. The region sits outside the default partition table and is not
declared there.

- Sector 0 holds the key record: 64 bytes with magic `SHRNKEY1`, the 48-byte
  seed, the 2-byte FXMSS structure, two reserved zero bytes, and CRC32 over the
  first 60 bytes. The default structure is `0108` (balanced, depth 8). The
  derived 82-byte secret key is not stored; key generation runs from the seed on
  every boot.
- Sectors 1 and 2 hold counter records: 20 bytes with magic `SHRNCTR1`, the
  `u64` next-counter value in little endian, and CRC32 over the first 16 bytes.
  The stored value is the next counter to reserve.

Reservation reads both slots, takes the highest valid next value, and stops if
the value has reached the tree capacity or `u64::MAX`. Otherwise it erases the
inactive slot, programs `next + 1`, reads back the exact record, then erases the
previous slot. The previous value is returned only after the read-back check
passes. A crash before the read-back leaves the prior valid value and a counter
that was never returned; a crash after the record is durable advances the next
value before signing, so a returned counter is never reused. The active slot
is erased after the new value is verified, keeping one valid slot in steady
state and making a corrupt active slot resolve to uncertain state instead of an
older value.

If both slots are invalid or erased while a seed is present, or a reserve
operation fails, the signer marks state uncertain for that boot and signs
statelessly. If the key sector is erased on boot, the firmware samples a
48-byte seed from the ESP32-C6 TRNG source, falls back to the labeled RNG path
if the TRNG source is unavailable, generates the default balanced depth 8 key,
writes the key record and counter state, and verifies the write. A corrupt key
record is left untouched and reported; `init-test` is required to replace it.

## Firmware behavior and protocol

The firmware is `no_std`, uses the ESP32-C6 UART0 pins GPIO16 TX and GPIO17 RX
at 115200 baud, and waits two seconds after UART setup so a host can attach
before the boot banner. It derives the key with `shrincs::keygen` on boot and
prints the key source, structure, key generation time, public key, and store
status before printing `ready`. Software SHA-256 comes from `shrincs` and
`sha2` 0.10. Stateless signing uses `opt_rand = None` for deterministic output;
hedged randomness is not enabled.

Commands are single lines terminated by LF. Hex input is case insensitive.

| Command | Response | Notes |
|---|---|---|
| `status` | `status seed=<source> structure=<4hex> pubkey=<96hex>` with `state=<ready\|exhausted\|uncertain>` and `next` and `capacity` when available | `<source>` is `flash`, `flash-test`, `trng`, `rng-fallback`, `corrupt`, or an error label |
| `pubkey` | `pubkey <96hex>` | Current public key |
| `sign <msg_hex> [ctx_hex]` | `sign ok mode=stateful ctr=<n> len=<n> ms=<n>` or `sign ok mode=stateless reason=<forced\|exhausted\|uncertain> len=<n> ms=<n>`, then `sig <hex>` | Reserves a counter before stateful signing; falls back to stateless when exhausted or uncertain |
| `sign-stateless <msg_hex> [ctx_hex]` | Same `sign ok mode=stateless reason=forced` and `sig <hex>` | Does not touch the counter store |
| `verify <msg_hex> <sig_hex> [ctx_hex]` | `verify ok` or `verify fail` | Verifies against the current public key |
| `init-test <seed_hex> [structure_hex]` | `init-test ok ...` or `init-test error ...` | Test-only: derives the key, overwrites the key record, and resets counter state to next 0 |
| `reboot` | `rebooting`, then a software reset | The UART bridge stays attached |
| `help` | One command summary line | |

Protocol limits: message hex decodes to at most 512 bytes, context hex decodes
to at most 255 bytes, and a command line is at most 16,384 characters. Signature
output is a full hex line of up to 11,554 characters. `verify` accepts a
signature of up to 5,777 bytes.

## Build, flash, and run

Host tests:

```sh
cargo test --release
```

Firmware build:

```sh
cargo build --release --target riscv32imac-unknown-none-elf --bin shrincs-c6
```

Build, resolve the port by USB identity, and flash through the central gate:

```sh
cargo build --release --target riscv32imac-unknown-none-elf --bin shrincs-c6
python3 ../../../../tools/gates/bench.py flash esp32-c6 \
  --elf target/riscv32imac-unknown-none-elf/release/shrincs-c6
```

`tools/gates/bench.py` checks `10c4:ea60` (CP2102N USB-UART bridge) and
`303a:1001` (ESP32-C6 native USB serial/JTAG) against `boards.json` on every
call. `python3 ../../../../tools/gates/bench.py port esp32-c6` prints the
resolved port; `--port` overrides it.

Run the hardware vector and protocol check:

```sh
python3 tools/hw_check.py --timeout 180
```

Erase the owned flash region to exercise the TRNG first-boot path and capture
the boot output through the gate:

```sh
PORT=$(python3 ../../../../tools/gates/bench.py port esp32-c6)
espflash erase-region --chip esp32c6 --port "$PORT" 0x400000 0x10000
python3 ../../../../tools/gates/bench.py capture esp32-c6 --seconds 60 --until ready
```

`hw_check.py` compares firmware public keys and signatures with the vendored
CSV values, calls the vendored Python reference verifier on each signature, and
checks the on-device `verify` command.

## Evidence

Host test run on Rust 1.99.1:

```text
running 7 tests   (reference_vectors)  7 passed; 0 failed; finished in 0.42s
running 4 tests   (signer)             4 passed; 0 failed; finished in 0.39s
running 10 tests  (store)             10 passed; 0 failed; finished in 0.00s
```

Total 21 integration tests pass, with zero failures. The firmware builds for
`riscv32imac-unknown-none-elf` with espflash 4.7.0 and flashes as a 162,528 byte
app image.

Board identity from `espflash board-info` and the firmware boot line:
ESP32-C6 revision v0.2, 8 MB flash, MAC `ac:eb:e6:d2:8a:68`. The central gate selected the CP2102N bridge with USB ID `10c4:ea60`.

Hardware check output excerpt from the final build:

```text
shrincs-c6 boot
part esp32c6 mac ac:eb:e6:d2:8a:68
flash region base=0x00400000 size=12288 sectors=3
key source=flash structure=0108 keygen_ms=13997
init-test ok seed=flash-test structure=0006 keygen_ms=9686 pubkey=759a6b5e090187b5ec68cd47e03b7339b001fdf281e15e0cdf8f43c54ebc8a9608aaad9493ab2c607c3c3addfa746b6b state=ready next=0 capacity=7
sign ok mode=stateful ctr=0 len=548 ms=134
stateful-vector: ok len=548 ms=134 reference=ok
verify ok
status seed=flash-test structure=0006 pubkey=759a6b5e090187b5ec68cd47e03b7339b001fdf281e15e0cdf8f43c54ebc8a9608aaad9493ab2c607c3c3addfa746b6b state=ready next=1 capacity=7
key source=flash structure=0006 keygen_ms=9687
sign ok mode=stateful ctr=1 len=564 ms=135
stateful-after-reboot: ok ctr=1 ms=135 reference=ok
sign ok mode=stateless reason=forced len=5777 ms=56042
stateless-vector: ok len=5777 ms=56042 reference=ok
init-test ok seed=flash-test structure=0108 keygen_ms=13996 pubkey=bd42134a9b58b3dfd5a156eb97e99616eeac8d87b4dec5abffd5feecaa2b9d7d0e11f1d3b6398ff7da057afc62cf5d11 state=ready next=0 capacity=256
sign ok mode=stateful ctr=0 len=660 ms=4444
balanced8-stateful: ok len=660 ms=4444 reference=ok
hw_check: PASS
```

The stateful signature at counter 0 equals the first row of the vendored
signature file, and the stateless signature equals the fourth row byte for
byte. Counter state survives reboot as `next=1`, and the next stateful
signature uses counter 1. The reference Python verifier accepted every captured
signature.

TRNG first-boot output after erasing the region:

```text
shrincs-c6 boot
part esp32c6 mac ac:eb:e6:d2:8a:68
flash region base=0x00400000 size=12288 sectors=3
key source=trng structure=0108 generated=1 keygen_ms=13997
store init ok next=0
status seed=trng structure=0108 pubkey=5cc7de74bcfd96628d9bad2e69a376c40002fbc2d3d2d3b2c15a3cc99aa5a5ffc06dffcacbba2e0abe1ccbbef29b3f05 state=ready next=0 capacity=256
ready
```

### Measured latency

The firmware reports milliseconds around key generation and signing using the
ESP32-C6 timer at maximum CPU clock. Software SHA-256 dominates these numbers.
The reference table lists 309,054 compressions for UXMSS depth 31 or BXMSS depth
5 key generation and 425,982 for UXMSS depth 255 or BXMSS depth 8, 133,447
average for stateful BXMSS depth 8 signing, and 1,707,229 average for stateless
signing. The measurements below cover UXMSS depth 6 and BXMSS depth 8.

| Operation | Structure | Bytes | Measured ms |
|---|---|---:|---:|
| Key generation | UXMSS depth 6 | 82-byte secret key | 9,686 to 9,687 |
| Key generation | BXMSS depth 8 | 82-byte secret key | 13,996 to 13,997 |
| Stateful sign | UXMSS depth 6, counter 0 or 1 | 548 to 564 | 134 to 135 |
| Stateful sign | BXMSS depth 8, counter 0 | 660 | 4,444 |
| Stateless sign | UXMSS depth 6 | 5,777 | 56,042 |

The firmware does not time verification. Device `verify` responses passed for
every signature above.

## What it does not cover

- Production security, audit, custody, or commercial use. The implementation is
  experimental and follows a draft BIP.
- Constant-time execution, side-channel hardening, or erasure of secret
  intermediates from stack memory.
- Physical power-loss testing of the flash store on hardware. Host tests inject
  torn programs, read-back mismatches, erase failures, CRC corruption, and
  capacity exhaustion on a NOR flash simulator; the board run checks reboot
  persistence and counter progression.
- Entropy measurement of the hardware TRNG. The TRNG source path was exercised
  on hardware and reported `seed=trng`; no entropy test was run.
- Hedged stateless signing. Firmware stateless calls use `opt_rand = None`;
  the TRNG supplies seed material only.
- Hardware SHA acceleration, cached trees, cached authentication paths, or
  incremental signing. Key generation runs on every boot and stateful signing
  recomputes paths from the seed.
- Flash encryption, secure boot, OTA, or partition table integration. The raw
  `0x00400000` region is assumed free for this firmware.
- Bitcoin, tapscript, BIP39, or presentation record integration. Verification
  over UART checks only the current firmware key.
- A non-destructive test initialization. `init-test` overwrites the test key
  record and resets the counter store by design.

## Provenance and licenses

`ref/shrincs-bip` is a byte-for-byte vendored copy from
`https://github.com/SHRINCS/shrincs-bip` at commit
`49474ed4784ce7652a8ffb58fc521755aa753aab`, licensed CC0-1.0 OR MIT. The CSV
vectors were generated from that implementation as described in
`ref/shrincs-bip/VENDORED.md`. This subtree does not modify the vendored files.

`shrincs` 0.2.0 is MIT licensed and pinned as `=0.2.0` in `Cargo.toml`; its
transitive `sha2` 0.10 dependency is also MIT OR Apache-2.0. ESP32 support uses
`esp-hal` 1.2.3, `esp-storage` 0.10.0, and `esp-bootloader-esp-idf` 0.6.0, each
MIT OR Apache-2.0, plus `critical-section` 1.2.0, MIT OR Apache-2.0. All package
sources in `Cargo.lock` are crates.io entries; the only path entries are this
crate's own `src/lib.rs` and `src/main.rs`.

Repository source and tools follow Apache-2.0 under the repository licensing
map; this document follows CC BY 4.0.
