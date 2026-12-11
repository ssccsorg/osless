//! The checkpoint language a board shows on its LEDs.
//!
//! A board maps its own pins to three bits and plays these patterns, so the same moment of a run
//! reads the same way on every board. The patterns are table data with no timer and no randomness,
//! so two runs of the same image light a board identically.

#![no_std]

/// Something that shows a three-bit mask, one bit per LED.
pub trait Leds {
    fn set(&mut self, mask: u8);
}

/// A millisecond wait, which each tier takes from its own clock.
pub trait Wait {
    fn wait_ms(&mut self, ms: u16);
}

/// The device has started and named itself.
pub const BOOT: &[(u8, u16)] = &[(0b111, 500), (0b000, 250)];

/// The medium is open. A sweep, three times, so it is told apart from the single boot pulse.
pub const MEDIUM: &[(u8, u16)] = &[
    (0b001, 110),
    (0b010, 110),
    (0b100, 110),
    (0b000, 160),
    (0b001, 110),
    (0b010, 110),
    (0b100, 110),
    (0b000, 160),
    (0b001, 110),
    (0b010, 110),
    (0b100, 110),
    (0b000, 250),
];

/// One record. Played once per record, so the count on the board is the count in the console.
pub const RECORD: &[(u8, u16)] = &[(0b111, 110), (0b000, 170)];

/// The fold is done. Three fast blinks, unlike anything else.
pub const DIGEST: &[(u8, u16)] = &[
    (0b111, 80),
    (0b000, 100),
    (0b111, 80),
    (0b000, 100),
    (0b111, 80),
    (0b000, 250),
];

/// The run passed: a sweep, then a held light, twice.
pub const PASS: &[(u8, u16)] = &[
    (0b001, 140),
    (0b010, 140),
    (0b100, 140),
    (0b111, 700),
    (0b000, 200),
    (0b001, 140),
    (0b010, 140),
    (0b100, 140),
    (0b111, 900),
    (0b000, 300),
];

/// The run failed: a stutter that appears nowhere else in the language.
pub const FAIL: &[(u8, u16)] = &[
    (0b111, 60),
    (0b000, 60),
    (0b111, 60),
    (0b000, 60),
    (0b111, 60),
    (0b000, 60),
    (0b111, 60),
    (0b000, 60),
    (0b111, 60),
    (0b000, 60),
    (0b111, 60),
    (0b000, 60),
    (0b111, 60),
    (0b000, 60),
    (0b111, 60),
    (0b000, 60),
    (0b111, 60),
    (0b000, 60),
    (0b111, 60),
    (0b000, 60),
    (0b000, 400),
];

/// Play a pattern and leave the LEDs dark, so the next one starts from a known state.
pub fn play(leds: &mut impl Leds, wait: &mut impl Wait, pattern: &[(u8, u16)]) {
    leds.set(0);
    for (mask, ms) in pattern {
        leds.set(*mask);
        wait.wait_ms(*ms);
    }
    leds.set(0);
}

/// An eight-bit colour, one light's worth.
pub type Rgb = (u8, u8, u8);

/// Something that shows one colour at a time.
pub trait RgbLeds {
    fn set(&mut self, rgb: Rgb);
}

// A white frame at full scale is hard to tell from any other bright state. Every value here is low
// enough that the colours stay apart.

/// The device has started and named itself. Magenta, so an addressable light is told apart from a
/// fixed indicator on the board.
pub const BOOT_COLOUR: Rgb = (48, 0, 40);
/// The medium is open.
pub const MEDIUM_COLOUR: Rgb = (0, 48, 48);
/// One record.
pub const RECORD_COLOUR: Rgb = (0, 48, 8);
/// The fold is done.
pub const DIGEST_COLOUR: Rgb = (48, 32, 0);
/// The run passed.
pub const PASS_COLOUR: Rgb = (0, 56, 0);
/// The run failed.
pub const FAIL_COLOUR: Rgb = (56, 0, 0);
/// This boot writes the volume.
pub const WRITE_COLOUR: Rgb = (0, 48, 0);
/// This boot reads the volume.
pub const READ_COLOUR: Rgb = (48, 0, 0);

/// Play a three-bit pattern on one light, giving the checkpoint its own colour.
///
/// A step that lights one bit keeps that channel, so a sweep stays a sweep. A step that lights all
/// three shows the checkpoint's colour, so two checkpoints are told apart by hue as well as by
/// rhythm, and a part with one light can still state six of them.
pub fn play_colour(
    leds: &mut impl RgbLeds,
    wait: &mut impl Wait,
    pattern: &[(u8, u16)],
    colour: Rgb,
) {
    leds.set((0, 0, 0));
    for (mask, ms) in pattern {
        let step = match mask {
            0 => (0, 0, 0),
            0b001 => (0, colour.1, 0),
            0b010 => (0, 0, colour.2),
            0b100 => (colour.0, 0, 0),
            _ => colour,
        };
        leds.set(step);
        wait.wait_ms(*ms);
    }
    leds.set((0, 0, 0));
}
