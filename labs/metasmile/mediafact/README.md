# Media fact: the image as a payload

A 160x80 RGB565 image is streamed from an FPGA framebuffer to an ST7735S
display. The 16-bit words that leave the driver on the LCD serial link are
tapped in the fabric, hashed, addressed with the FIH identity rule, compared
with a ROM image of the expected identity, and reported over UART. The host
does not read the panel back. The bytes the panel receives are the input.

The payload is opaque. It is 25,600 bytes of row-major RGB565, and the source
records the MIME type `image/rgb565` beside it. The hardware never decodes a
pixel, parses an image format, or visits a file system. It feeds the byte
stream into a SHA-256 core, then derives:

- `content_hash = SHA-256(payload)`
- `content_id = SHA-256(content_hash || entity(0) as u16 little endian || origin || creator)`
- twenty base-11172 digits of `content_id`, most significant first

The fixture is built in the fabric by `fixture_loader` so the bytes are stable
between runs: eight vertical colour bars, a white border, and one optional
one-bit flip at pixel (80, 40). The host reference in `tools/vectors.py` builds
the same bytes and derives the same three values. The fixed metadata is entity
0, origin `image` or `media`, and creator `ecp5`.

## Cases

| Case | Image | Origin | Expected ROM | Flags | Meaning |
|---|---|---|---|---|---|
| `good` | normal | `image` | `expected_good.hex` | `0x1f` | hash, id, and coordinates match; `all_match=1` |
| `origin_b` | normal | `media` | `expected_origin_b.hex` | `0x5f` | same `content_hash`; different `content_id` and identifier |
| `flip` | one pixel bit flipped | `image` | `expected_good.hex` | `0x21` | changed `content_hash` and `content_id`; ROM comparison sets `all_match=0` |

The report is 107 bytes: `0xA5`, `0x01`, one flags byte, the 32-byte content
hash, the 32-byte content id, and twenty 16-bit big-endian digit values. Flags
carry `valid`, `hash_match`, `id_match`, `coord_match`, `all_match`, the build's
`FLIP_ENABLE` and `ORIGIN_SEL`, and one zero bit.

## What it establishes

The same image bytes produce one content hash on the host and on the die, and a
one-bit pixel change produces another hash on both sides while the expected-ROM
comparison refuses it. Changing only the origin leaves the content hash fixed
and moves the identity. Both computations are in fabric logic: there is no
processor, soft core, firmware, or operating system in the bitstream. The
expected identity is burned into the bitstream as a ROM image, so the gate
compares its own recomputation against the host's reference vector.

The displayed bytes are also the hashed bytes. The tap is at the final pixel
load in `st7735_fb`, before the two bytes are serialised to the panel, so the
proof covers the exact words the display link carries for the frame.

## What it does not establish

The target identity is an expected value placed in the bitstream. This proves
that two independent implementations agree and that a changed frame is refused;
it does not prove that the fixture came from a trusted camera or from a
particular physical scene.

The camera path is separate. `camera_view_top` carries the earlier pmod-test
OV2640 bring-up into this topic: it configures the sensor over SCCB, captures
DVP frames into the same dual-clock framebuffer, and displays them through the
same ST7735S driver. A periodic ten-byte UART frame reports the sensor
configuration, capture timing, and LCD frame completion for bring-up. It does
not feed the fact engine and the proof gate does not exercise it. Sensor noise and automatic exposure move the bytes between
frames, so a live-camera proof would need a declared snapshot point and a fixed
byte stream before the same comparison could apply. The fixture path is the
proof path because its bytes are exact and repeatable.

The C2PA connection is substrate, not implementation. This tree does not
implement a C2PA manifest, signature, or validation. It shows that an image
payload's content identity can be computed and checked at die level without an
operating system, a media database, or a network stack, which is a property a
provenance layer can rely on.

The IPFS comparison is limited to content addressing. The same bytes produce the
same address, different bytes produce a different address, and different origin
metadata separates identity. There is no DHT, peer discovery, network transfer,
or distributed storage here.

The design hashes one 25,600-byte frame and reports a fixed record. It makes no
frame-rate or streaming-throughput claim. The UART report repeats about every
0.32 seconds after the comparison completes.

## External observer

The gate has two parties: the host reference and the die. A third-party scenario
adds an external device on the panel link. It captures the serial bytes sent to
the display (SCK, MOSI, CS, and DC), reconstructs the 25,600-byte frame, derives
the content hash, identity, and digits with its own code, and compares them with
the die's UART report and the host vector. A device that only receives the host's
payload copy verifies the derivation without proving that the panel received
those bytes. A camera aimed at the panel changes the pixels through optics,
subpixels, and exposure. The observer needs synchronous digital capture at the
panel's 3.125 MHz serial clock or an equivalent digital tap. Until that capture
is wired and matches, the external-observer claim stays open.

## Layout

```
rtl/sha256_stream.v     iterative SHA-256 over a known-length byte stream
rtl/base11172.v         digest to twenty base-11172 digits
rtl/fact_engine.v       content hash, FIH content id, and digit conversion
rtl/fixture_loader.v    deterministic 160x80 RGB565 fixture
rtl/framebuf.v          16384x16 dual-clock block RAM
rtl/st7735_fb.v         ST7735S driver with the final pixel-word tap
rtl/uart_report.v       107-byte binary report
rtl/uart_tx.v           8N1 transmitter
rtl/media_fact_top.v    fixture, tap, compare, ROM, UART, LED
rtl/media_fact.lpf      proof top pin constraints
rtl/camera_view_top.v   OV2640 live view to the same panel, for bring-up
rtl/camera_view.lpf     camera and panel pin constraints
rtl/sccb_master.v       SCCB bit engine
rtl/ov2640_cfg.v        OV2640 register sequence
rtl/ov2640_cfg.hex      register sequence image
rtl/pll24.v             ECP5 PLL for the camera clock
rtl/cam_capture.v       DVP capture into the framebuffer
rtl/uart_frame.v        periodic ten-byte diagnostic frame
rtl/st7735_init.hex     panel initialisation sequence
sim/                    Verilator benches for the blocks and the top
tools/vectors.py        host reference and vector writer
tools/test_all.py       simulation gate against the host reference
tools/hw_check.py       board flash, UART capture, and comparison
tools/check_pins.py     port and LPF agreement
tools/check_container.py  container isolation rules
container/compose.yaml  read-only topic, no network, named build volume
tests/                  Ktema identity vectors used by the reference
```

`labs/metasmile/mediafact` owns its build. The camera and display bring-up
files were adapted from the earlier `pmod-test` OV2640 and ST7735S bring-up:
the SCCB, configuration, PLL, capture, framebuffer, and panel driver. The proof
engine, fixture, tap, comparison, report, and host tools are specific to this
topic.

## Reproduction

```
make vectors          # host reference: expected ROMs and vectors.json
make lint             # pin check, container check, Verilator lint
make test             # block benches and the whole fixture proof in Verilator
make synth            # Yosys synth_ecp5 for the good image
make bitstreams       # good, origin_b, and flip images
make camera-bitstream # live camera and panel image
make hw-check         # flash all three images and check the UART reports
make container-test   # run lint and test in the toolbox cad stage
```

`make test` checks SHA-256 against Python for 13 lengths including the full
frame, the base-11172 conversion against the reference, the fixture write
stream for normal and flipped images, the fact engine for all three cases, and
the complete top for `good` and `flip`. The top bench decodes the UART pins and
checks the 107-byte report against the expected vector and flags.

`make hw-check` resolves the iCESugar-Pro through `tools/gates/bench.py`, flashes
each image through the iCESLink unit, captures the UART bytes, and compares the
report's hash, id, digits, and flags with `build/vectors.json`. The port is
never named in a file.

## Runs

Produced by one run of the emulator gate on this tree:

view:      emulator
target:    Verilator tb_media_fact (media_fact_top)
toolchain: Verilator 5.048, Python 3.15.2
commit:    uncommitted mediafact working tree
command:   make -C labs/metasmile/mediafact test
expected:  the host reference and every RTL block agree; the top bench sees the good and flipped LCD byte streams and reports the expected flags and identity over UART
observed:  fixture 12800 words match; SHA-256 13 vectors match; base-11172 matches; fact engine matches good, origin_b, and flip; top matches flags 0x1f and 0x21 and the reported identity
verdict:   pass

Produced by one run of the hardware gate on this tree:

view:      silicon
target:    iCESugar-Pro, LFE5U-25F-6BG256C, ST7735S panel
toolchain: Yosys 0.71+230, nextpnr-ecp5 0.11.1-152, ecppack, Verilator 5.048, icesprog 1.1b
commit:    uncommitted mediafact working tree
command:   make -C labs/metasmile/mediafact hw-check
expected:  good reports 0x1f; origin_b reports 0x5f with the same content hash and a different content id; flip reports 0x21 with changed content hash and id and all_match=0
observed:  good flags 0x1f; origin_b flags 0x5f, content_hash 5736eda1... fixed, content_id moved from c20dcbd5... to 7563e04e...; flip flags 0x21, content_hash 3c71e6ec... and all_match=0; nextpnr routes at 77.10 MHz against 25 MHz
verdict:   pass

## Resources and timing

Yosys `synth_ecp5` for `media_fact_good` reports 8942 LUT4, 8511
`TRELLIS_FF`, 16 `DP16KD`, 646 `CCU2C`, 1 `MULT18X18D`, 624 `PFUMX`, and 7
`L6MUX21`. nextpnr-ecp5 reports `TRELLIS_COMB` 10470/24288 (43 percent),
`TRELLIS_FF` 8511/24288 (35 percent), `DP16KD` 16/56 (28 percent), and
`MULT18X18D` 1/28 (3 percent), with a post-route Fmax of 77.10 MHz against the
25 MHz target.

The live camera image uses 416 `TRELLIS_FF`, 1135 `TRELLIS_COMB`, 17 `DP16KD`,
and 1 `MULT18X18D`, with post-route Fmax 96.95 MHz on `clk` and 141.78 MHz on
`pclk`.

The two SHA-256 cores, the base-11172 divider, and the framebuffer dominate the
proof image. The expected-ROM comparison and UART report are small beside them.
