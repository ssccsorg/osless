#![no_std]
#![forbid(unsafe_code)]

use shrincs::{Error as ShrincsError, Keypair, Signature, TreeStructure};

pub const SEED_SIZE: usize = shrincs::SEED_SIZE;

pub const SECTOR_SIZE: u32 = 4096;
pub const REGION_SIZE: u32 = 3 * SECTOR_SIZE;
pub const KEY_RECORD_OFFSET: u32 = 0;
pub const COUNTER_SLOT_OFFSETS: [u32; 2] = [SECTOR_SIZE, 2 * SECTOR_SIZE];

pub const KEY_RECORD_SIZE: usize = 64;
pub const COUNTER_RECORD_SIZE: usize = 20;

pub const KEY_MAGIC: [u8; 8] = *b"SHRNKEY1";
pub const COUNTER_MAGIC: [u8; 8] = *b"SHRNCTR1";

/// Default stateful tree: balanced depth 8, 256 stateful signatures.
pub const DEFAULT_STRUCTURE: [u8; 2] = [1, 8];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FlashError {
    Read,
    Erase,
    Program,
}

pub trait NorFlash {
    /// Read at a 4-byte aligned offset and length inside the store region.
    fn read(&mut self, offset: u32, buf: &mut [u8]) -> Result<(), FlashError>;
    /// Erase one sector at a sector-aligned offset inside the store region.
    fn erase_sector(&mut self, offset: u32) -> Result<(), FlashError>;
    /// Program a 4-byte aligned record into erased flash.
    fn program(&mut self, offset: u32, data: &[u8]) -> Result<(), FlashError>;
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StoreError {
    FlashRead,
    FlashErase,
    FlashProgram,
    Verify,
    InvalidStructure,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeyState {
    Valid {
        seed: [u8; SEED_SIZE],
        structure: [u8; 2],
    },
    Erased,
    Corrupt,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CounterLoad {
    Ready { next: u64 },
    Erased,
    Uncertain,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ReserveOutcome {
    Reserved(u64),
    Exhausted,
    Uncertain,
}

pub fn crc32(data: &[u8]) -> u32 {
    let mut crc = 0xffff_ffffu32;
    for &byte in data {
        crc ^= u32::from(byte);
        for _ in 0..8 {
            let mask = (crc & 1).wrapping_neg();
            crc = (crc >> 1) ^ (0xedb8_8320 & mask);
        }
    }
    !crc
}

fn key_record(seed: &[u8; SEED_SIZE], structure: [u8; 2]) -> [u8; KEY_RECORD_SIZE] {
    let mut record = [0u8; KEY_RECORD_SIZE];
    record[..8].copy_from_slice(&KEY_MAGIC);
    record[8..8 + SEED_SIZE].copy_from_slice(seed);
    record[8 + SEED_SIZE..8 + SEED_SIZE + 2].copy_from_slice(&structure);
    let crc = crc32(&record[..60]);
    record[60..64].copy_from_slice(&crc.to_le_bytes());
    record
}

fn counter_record(next: u64) -> [u8; COUNTER_RECORD_SIZE] {
    let mut record = [0u8; COUNTER_RECORD_SIZE];
    record[..8].copy_from_slice(&COUNTER_MAGIC);
    record[8..16].copy_from_slice(&next.to_le_bytes());
    let crc = crc32(&record[..16]);
    record[16..20].copy_from_slice(&crc.to_le_bytes());
    record
}

fn read_u32_le(bytes: &[u8]) -> u32 {
    let mut out = [0u8; 4];
    out.copy_from_slice(bytes);
    u32::from_le_bytes(out)
}

fn read_u64_le(bytes: &[u8]) -> u64 {
    let mut out = [0u8; 8];
    out.copy_from_slice(bytes);
    u64::from_le_bytes(out)
}

pub fn load_key<F: NorFlash>(flash: &mut F) -> Result<KeyState, FlashError> {
    let mut record = [0u8; KEY_RECORD_SIZE];
    flash.read(KEY_RECORD_OFFSET, &mut record)?;
    if record.iter().all(|&byte| byte == 0xff) {
        return Ok(KeyState::Erased);
    }
    if !record.starts_with(&KEY_MAGIC) {
        return Ok(KeyState::Corrupt);
    }
    let expected = read_u32_le(&record[60..64]);
    if crc32(&record[..60]) != expected {
        return Ok(KeyState::Corrupt);
    }
    let mut seed = [0u8; SEED_SIZE];
    seed.copy_from_slice(&record[8..8 + SEED_SIZE]);
    let mut structure = [0u8; 2];
    structure.copy_from_slice(&record[8 + SEED_SIZE..8 + SEED_SIZE + 2]);
    if TreeStructure::from_bytes(structure).is_err() {
        return Ok(KeyState::Corrupt);
    }
    Ok(KeyState::Valid { seed, structure })
}

pub fn write_key<F: NorFlash>(
    flash: &mut F,
    seed: &[u8; SEED_SIZE],
    structure: [u8; 2],
) -> Result<(), StoreError> {
    if TreeStructure::from_bytes(structure).is_err() {
        return Err(StoreError::InvalidStructure);
    }
    let record = key_record(seed, structure);
    flash
        .erase_sector(KEY_RECORD_OFFSET)
        .map_err(|_| StoreError::FlashErase)?;
    flash
        .program(KEY_RECORD_OFFSET, &record)
        .map_err(|_| StoreError::FlashProgram)?;
    let mut readback = [0u8; KEY_RECORD_SIZE];
    flash
        .read(KEY_RECORD_OFFSET, &mut readback)
        .map_err(|_| StoreError::FlashRead)?;
    if readback != record {
        return Err(StoreError::Verify);
    }
    Ok(())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Slot {
    Valid(u64),
    Erased,
    Corrupt,
}

fn read_slot<F: NorFlash>(flash: &mut F, index: usize) -> Result<Slot, FlashError> {
    let mut record = [0u8; COUNTER_RECORD_SIZE];
    flash.read(COUNTER_SLOT_OFFSETS[index], &mut record)?;
    if record.iter().all(|&byte| byte == 0xff) {
        return Ok(Slot::Erased);
    }
    if !record.starts_with(&COUNTER_MAGIC) {
        return Ok(Slot::Corrupt);
    }
    let expected = read_u32_le(&record[16..20]);
    if crc32(&record[..16]) != expected {
        return Ok(Slot::Corrupt);
    }
    Ok(Slot::Valid(read_u64_le(&record[8..16])))
}

pub fn load_counter<F: NorFlash>(flash: &mut F) -> Result<CounterLoad, FlashError> {
    let first = read_slot(flash, 0)?;
    let second = read_slot(flash, 1)?;
    let state = match (first, second) {
        (Slot::Erased, Slot::Erased) => CounterLoad::Erased,
        (Slot::Valid(a), Slot::Valid(b)) => CounterLoad::Ready { next: a.max(b) },
        (Slot::Valid(a), _) => CounterLoad::Ready { next: a },
        (_, Slot::Valid(b)) => CounterLoad::Ready { next: b },
        _ => CounterLoad::Uncertain,
    };
    Ok(state)
}

pub fn reserve_counter<F: NorFlash>(
    flash: &mut F,
    capacity: u128,
) -> Result<ReserveOutcome, StoreError> {
    let first = read_slot(flash, 0).map_err(|_| StoreError::FlashRead)?;
    let second = read_slot(flash, 1).map_err(|_| StoreError::FlashRead)?;

    let (next, target, other) = match (first, second) {
        (Slot::Erased, Slot::Erased) => return Ok(ReserveOutcome::Uncertain),
        (Slot::Valid(a), Slot::Valid(b)) => {
            if a >= b {
                (a, 1usize, 0usize)
            } else {
                (b, 0usize, 1usize)
            }
        }
        (Slot::Valid(a), _) => (a, 1usize, 0usize),
        (_, Slot::Valid(b)) => (b, 0usize, 1usize),
        _ => return Ok(ReserveOutcome::Uncertain),
    };

    if u128::from(next) >= capacity || next == u64::MAX {
        return Ok(ReserveOutcome::Exhausted);
    }

    let new_value = next + 1;
    let record = counter_record(new_value);
    let offset = COUNTER_SLOT_OFFSETS[target];
    flash
        .erase_sector(offset)
        .map_err(|_| StoreError::FlashErase)?;
    flash
        .program(offset, &record)
        .map_err(|_| StoreError::FlashProgram)?;
    let mut readback = [0u8; COUNTER_RECORD_SIZE];
    flash
        .read(offset, &mut readback)
        .map_err(|_| StoreError::FlashRead)?;
    if readback != record {
        return Err(StoreError::Verify);
    }

    // The new record is durable and higher than any previous record. A failed cleanup
    // leaves both slots valid, and load_counter still selects the new value.
    match flash.erase_sector(COUNTER_SLOT_OFFSETS[other]) {
        Ok(()) => {}
        Err(_) => {}
    }
    Ok(ReserveOutcome::Reserved(next))
}

pub fn init_store<F: NorFlash>(
    flash: &mut F,
    seed: &[u8; SEED_SIZE],
    structure: [u8; 2],
) -> Result<(), StoreError> {
    write_key(flash, seed, structure)?;
    for offset in COUNTER_SLOT_OFFSETS {
        flash
            .erase_sector(offset)
            .map_err(|_| StoreError::FlashErase)?;
    }
    let record = counter_record(0);
    let offset = COUNTER_SLOT_OFFSETS[0];
    flash
        .program(offset, &record)
        .map_err(|_| StoreError::FlashProgram)?;
    let mut readback = [0u8; COUNTER_RECORD_SIZE];
    flash
        .read(offset, &mut readback)
        .map_err(|_| StoreError::FlashRead)?;
    if readback != record {
        return Err(StoreError::Verify);
    }
    Ok(())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SignMode {
    Stateful { counter: u64 },
    Stateless { reason: StatelessReason },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StatelessReason {
    Forced,
    Exhausted,
    Uncertain,
}

pub struct Signed {
    pub signature: Signature,
    pub mode: SignMode,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SignerStatus {
    Ready { next: u64, capacity: u128 },
    Exhausted { next: u64, capacity: u128 },
    Uncertain,
}

pub struct Signer<'a, F: NorFlash> {
    flash: &'a mut F,
    keypair: Keypair,
    structure: TreeStructure,
    uncertain: bool,
}

impl<'a, F: NorFlash> Signer<'a, F> {
    pub fn open(
        flash: &'a mut F,
        seed: &[u8; SEED_SIZE],
        structure: TreeStructure,
    ) -> Result<Self, ShrincsError> {
        let keypair = shrincs::keygen(seed, structure)?;
        Self::from_keypair(flash, keypair)
    }

    pub fn from_keypair(flash: &'a mut F, keypair: Keypair) -> Result<Self, ShrincsError> {
        let structure = TreeStructure::from_bytes([keypair.secret[64], keypair.secret[65]])?;
        let uncertain = match load_counter(flash) {
            Ok(CounterLoad::Ready { .. }) => false,
            Ok(_) => true,
            Err(_) => true,
        };
        Ok(Self {
            flash,
            keypair,
            structure,
            uncertain,
        })
    }

    pub fn with_uncertain(
        flash: &'a mut F,
        keypair: Keypair,
        uncertain: bool,
    ) -> Result<Self, ShrincsError> {
        let structure = TreeStructure::from_bytes([keypair.secret[64], keypair.secret[65]])?;
        Ok(Self {
            flash,
            keypair,
            structure,
            uncertain,
        })
    }

    pub fn keypair(&self) -> &Keypair {
        &self.keypair
    }

    pub fn public_key(&self) -> &[u8; shrincs::PUBLIC_KEY_SIZE] {
        &self.keypair.public
    }

    pub fn structure(&self) -> TreeStructure {
        self.structure
    }

    pub fn is_uncertain(&self) -> bool {
        self.uncertain
    }

    pub fn mark_uncertain(&mut self) {
        self.uncertain = true;
    }

    pub fn status(&mut self) -> SignerStatus {
        if self.uncertain {
            return SignerStatus::Uncertain;
        }
        let capacity = self.structure.stateful_capacity();
        match load_counter(&mut *self.flash) {
            Ok(CounterLoad::Ready { next }) => {
                if u128::from(next) >= capacity {
                    SignerStatus::Exhausted { next, capacity }
                } else {
                    SignerStatus::Ready { next, capacity }
                }
            }
            Ok(_) | Err(_) => {
                self.uncertain = true;
                SignerStatus::Uncertain
            }
        }
    }

    pub fn sign(
        &mut self,
        message: &[u8],
        context: &[u8],
        opt_rand: Option<&[u8; 16]>,
    ) -> Result<Signed, ShrincsError> {
        if !self.uncertain {
            let capacity = self.structure.stateful_capacity();
            match reserve_counter(&mut *self.flash, capacity) {
                Ok(ReserveOutcome::Reserved(counter)) => {
                    let signature =
                        shrincs::sign(message, context, &self.keypair.secret, Some(counter), opt_rand)?;
                    return Ok(Signed {
                        signature,
                        mode: SignMode::Stateful { counter },
                    });
                }
                Ok(ReserveOutcome::Exhausted) => {
                    let signature =
                        shrincs::sign(message, context, &self.keypair.secret, None, opt_rand)?;
                    return Ok(Signed {
                        signature,
                        mode: SignMode::Stateless {
                            reason: StatelessReason::Exhausted,
                        },
                    });
                }
                Ok(ReserveOutcome::Uncertain) => {
                    self.uncertain = true;
                }
                Err(_) => {
                    self.uncertain = true;
                }
            }
        }
        let signature = shrincs::sign(message, context, &self.keypair.secret, None, opt_rand)?;
        Ok(Signed {
            signature,
            mode: SignMode::Stateless {
                reason: StatelessReason::Uncertain,
            },
        })
    }

    pub fn sign_stateless(
        &self,
        message: &[u8],
        context: &[u8],
        opt_rand: Option<&[u8; 16]>,
    ) -> Result<Signed, ShrincsError> {
        let signature = shrincs::sign(message, context, &self.keypair.secret, None, opt_rand)?;
        Ok(Signed {
            signature,
            mode: SignMode::Stateless {
                reason: StatelessReason::Forced,
            },
        })
    }

    pub fn verify(&self, message: &[u8], context: &[u8], signature: &[u8]) -> bool {
        shrincs::verify(message, signature, context, &self.keypair.public)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HexError {
    OddLength,
    InvalidChar,
    BufferTooSmall,
}

fn hex_nibble(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        b'A'..=b'F' => Some(byte - b'A' + 10),
        _ => None,
    }
}

pub fn decode_hex(input: &[u8], out: &mut [u8]) -> Result<usize, HexError> {
    if input.len() % 2 != 0 {
        return Err(HexError::OddLength);
    }
    let needed = input.len() / 2;
    if out.len() < needed {
        return Err(HexError::BufferTooSmall);
    }
    for (index, pair) in input.chunks_exact(2).enumerate() {
        let high = hex_nibble(pair[0]).ok_or(HexError::InvalidChar)?;
        let low = hex_nibble(pair[1]).ok_or(HexError::InvalidChar)?;
        out[index] = (high << 4) | low;
    }
    Ok(needed)
}
