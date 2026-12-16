#![allow(dead_code)]

use shrincs_c6::{FlashError, NorFlash, REGION_SIZE, SECTOR_SIZE};

#[derive(Clone)]
pub struct SimFlash {
    pub data: Vec<u8>,
    pub program_calls: usize,
    pub erase_calls: usize,
    pub fail_program: bool,
    pub truncate_program_to: Option<usize>,
    pub flip_program_bit: bool,
    pub fail_erase: bool,
}

impl SimFlash {
    pub fn erased() -> Self {
        Self {
            data: vec![0xff; REGION_SIZE as usize],
            program_calls: 0,
            erase_calls: 0,
            fail_program: false,
            truncate_program_to: None,
            flip_program_bit: false,
            fail_erase: false,
        }
    }

    pub fn reboot(&self) -> Self {
        Self {
            data: self.data.clone(),
            program_calls: 0,
            erase_calls: 0,
            fail_program: false,
            truncate_program_to: None,
            flip_program_bit: false,
            fail_erase: false,
        }
    }

    pub fn corrupt(&mut self, offset: u32, mask: u8) {
        self.data[offset as usize] ^= mask;
    }

    pub fn sector_is_erased(&self, offset: u32) -> bool {
        let start = offset as usize;
        self.data[start..start + SECTOR_SIZE as usize]
            .iter()
            .all(|&byte| byte == 0xff)
    }

    fn bounds(&self, offset: u32, len: usize) -> Result<(), FlashError> {
        let end = offset as usize + len;
        if end > self.data.len() {
            return Err(FlashError::Read);
        }
        Ok(())
    }
}

impl NorFlash for SimFlash {
    fn read(&mut self, offset: u32, buf: &mut [u8]) -> Result<(), FlashError> {
        if offset % 4 != 0 || buf.len() % 4 != 0 {
            return Err(FlashError::Read);
        }
        self.bounds(offset, buf.len())?;
        let start = offset as usize;
        buf.copy_from_slice(&self.data[start..start + buf.len()]);
        Ok(())
    }

    fn erase_sector(&mut self, offset: u32) -> Result<(), FlashError> {
        if offset % SECTOR_SIZE != 0 {
            return Err(FlashError::Erase);
        }
        self.erase_calls += 1;
        if self.fail_erase {
            return Err(FlashError::Erase);
        }
        self.bounds(offset, SECTOR_SIZE as usize).map_err(|_| FlashError::Erase)?;
        let start = offset as usize;
        self.data[start..start + SECTOR_SIZE as usize].fill(0xff);
        Ok(())
    }

    fn program(&mut self, offset: u32, data: &[u8]) -> Result<(), FlashError> {
        if offset % 4 != 0 || data.len() % 4 != 0 {
            return Err(FlashError::Program);
        }
        self.program_calls += 1;
        if self.fail_program {
            return Err(FlashError::Program);
        }
        self.bounds(offset, data.len()).map_err(|_| FlashError::Program)?;
        let start = offset as usize;
        let mut limit = data.len();
        if let Some(n) = self.truncate_program_to.take() {
            limit = n.min(data.len());
        }
        for (index, &byte) in data[..limit].iter().enumerate() {
            let cell = &mut self.data[start + index];
            *cell &= byte;
        }
        if self.flip_program_bit {
            self.flip_program_bit = false;
            let last = start + data.len() - 1;
            self.data[last] ^= 0x01;
        }
        if limit < data.len() {
            return Err(FlashError::Program);
        }
        Ok(())
    }
}

pub fn decode(hex: &str) -> Vec<u8> {
    let mut out = vec![0u8; hex.len() / 2];
    let n = shrincs_c6::decode_hex(hex.as_bytes(), &mut out).expect("valid hex");
    out.truncate(n);
    out
}

pub fn parse_hex_fixed<const N: usize>(hex: &str) -> [u8; N] {
    let bytes = decode(hex);
    let mut out = [0u8; N];
    out.copy_from_slice(&bytes);
    out
}
