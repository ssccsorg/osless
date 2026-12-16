use core::cell::UnsafeCell;
use core::fmt::Write as _;

use esp_hal::Blocking;
use esp_hal::clock::CpuClock;
use esp_hal::rng::{Rng, Trng, TrngSource};
use esp_hal::time::{Duration, Instant};
use esp_hal::uart::{Config as UartConfig, Uart};
use esp_storage::FlashStorage;

use shrincs::{Keypair, TreeStructure};
use shrincs_c6::{
    CounterLoad, DEFAULT_STRUCTURE, FlashError, KeyState, NorFlash, REGION_SIZE, SEED_SIZE,
    SECTOR_SIZE, SignMode, Signer, SignerStatus, StatelessReason, decode_hex, init_store,
    load_counter, load_key,
};

esp_bootloader_esp_idf::esp_app_desc!();

const FLASH_BASE: u32 = 0x0040_0000;
const LINE_MAX: usize = 16_384;
const MAX_MESSAGE: usize = 512;
const MAX_CONTEXT: usize = 255;
const DEFAULT_TREE: TreeStructure = TreeStructure::Balanced { depth: 8 };

struct ConsoleSlot(UnsafeCell<Option<Uart<'static, Blocking>>>);

// Safety: single core; every access goes through a critical section.
unsafe impl Sync for ConsoleSlot {}

static CONSOLE: ConsoleSlot = ConsoleSlot(UnsafeCell::new(None));

fn install_console(uart: Uart<'static, Blocking>) {
    critical_section::with(|_| unsafe {
        *CONSOLE.0.get() = Some(uart);
    });
}

fn emit(mut data: &[u8]) {
    while !data.is_empty() {
        let written = critical_section::with(|_| unsafe {
            match (&mut *CONSOLE.0.get()).as_mut() {
                Some(uart) => match uart.write(data) {
                    Ok(count) => count,
                    Err(_) => 0,
                },
                None => 0,
            }
        });
        if written == 0 {
            break;
        }
        data = &data[written..];
    }
}

fn flush_console() {
    critical_section::with(|_| unsafe {
        if let Some(uart) = (&mut *CONSOLE.0.get()).as_mut() {
            match uart.flush() {
                Ok(()) => {}
                Err(_) => {}
            }
        }
    });
}

fn read_chunk(buf: &mut [u8]) -> usize {
    loop {
        let count = critical_section::with(|_| unsafe {
            match (&mut *CONSOLE.0.get()).as_mut() {
                Some(uart) => {
                    if uart.read_ready() {
                        match uart.read_buffered(buf) {
                            Ok(count) => count,
                            Err(_) => 0,
                        }
                    } else {
                        0
                    }
                }
                None => 0,
            }
        });
        if count > 0 {
            return count;
        }
        core::hint::spin_loop();
    }
}

struct Console;

impl core::fmt::Write for Console {
    fn write_str(&mut self, text: &str) -> core::fmt::Result {
        emit(text.as_bytes());
        Ok(())
    }
}

const HEX_DIGITS: &[u8; 16] = b"0123456789abcdef";

fn write_hex(bytes: &[u8]) {
    let mut line = [0u8; 128];
    for chunk in bytes.chunks(64) {
        let mut filled = 0;
        for &byte in chunk {
            line[filled] = HEX_DIGITS[(byte >> 4) as usize];
            line[filled + 1] = HEX_DIGITS[(byte & 0x0f) as usize];
            filled += 2;
        }
        emit(&line[..filled]);
    }
}

#[panic_handler]
fn panic(info: &core::panic::PanicInfo) -> ! {
    emit(b"\nPANIC: ");
    let mut console = Console;
    let _ = write!(console, "{info}");
    emit(b"\n");
    flush_console();
    esp_hal::system::software_reset()
}

struct EspFlash {
    inner: FlashStorage<'static>,
}

impl EspFlash {
    fn mount() -> Self {
        Self {
            inner: FlashStorage::new(unsafe { esp_storage::Flash::steal() }),
        }
    }
}

impl NorFlash for EspFlash {
    fn read(&mut self, offset: u32, buf: &mut [u8]) -> Result<(), FlashError> {
        self.inner
            .read_nor(FLASH_BASE + offset, buf)
            .map_err(|_| FlashError::Read)
    }

    fn erase_sector(&mut self, offset: u32) -> Result<(), FlashError> {
        let start = FLASH_BASE + offset;
        self.inner
            .erase(start, start + SECTOR_SIZE)
            .map_err(|_| FlashError::Erase)
    }

    fn program(&mut self, offset: u32, data: &[u8]) -> Result<(), FlashError> {
        self.inner
            .write_nor(FLASH_BASE + offset, data)
            .map_err(|_| FlashError::Program)
    }
}

struct Device {
    flash: EspFlash,
    key: Option<Keypair>,
    structure: TreeStructure,
    structure_bytes: [u8; 2],
    seed_source: &'static str,
    uncertain: bool,
}

impl Device {
    fn new(flash: EspFlash) -> Self {
        Self {
            flash,
            key: None,
            structure: DEFAULT_TREE,
            structure_bytes: DEFAULT_STRUCTURE,
            seed_source: "none",
            uncertain: true,
        }
    }

    fn with_signer<R>(
        &mut self,
        run: impl FnOnce(&mut Signer<'_, EspFlash>) -> R,
    ) -> Option<R> {
        let key = match self.key.as_ref() {
            Some(key) => key.clone(),
            None => return None,
        };
        let mut signer =
            match Signer::with_uncertain(&mut self.flash, key, self.uncertain) {
                Ok(signer) => signer,
                Err(_) => {
                    self.uncertain = true;
                    return None;
                }
            };
        let result = run(&mut signer);
        let uncertain = signer.is_uncertain();
        drop(signer);
        self.uncertain = uncertain;
        Some(result)
    }

    fn print_status(&mut self) {
        if self.key.is_none() {
            let mut out = Console;
            let _ = writeln!(
                out,
                "status seed={} structure={} pubkey=- state=no-key",
                self.seed_source,
                hex4(self.structure_bytes)
            );
            return;
        }
        let status = self.with_signer(|signer| signer.status());
        let Some(status) = status else {
            emit(b"status state=error\n");
            return;
        };
        let mut out = Console;
        let _ = write!(
            out,
            "status seed={} structure={} pubkey=",
            self.seed_source,
            hex4(self.structure_bytes)
        );
        if let Some(key) = &self.key {
            write_hex(&key.public);
        }
        match status {
            SignerStatus::Ready { next, capacity } => {
                let _ = writeln!(out, " state=ready next={next} capacity={capacity}");
            }
            SignerStatus::Exhausted { next, capacity } => {
                let _ = writeln!(out, " state=exhausted next={next} capacity={capacity}");
            }
            SignerStatus::Uncertain => {
                let _ = writeln!(out, " state=uncertain");
            }
        }
    }

    fn print_pubkey(&mut self) {
        match &self.key {
            Some(key) => {
                emit(b"pubkey ");
                write_hex(&key.public);
                emit(b"\n");
            }
            None => emit(b"error no-key\n"),
        }
    }

    fn sign_command(&mut self, message: &[u8], context: &[u8], stateless_only: bool) {
        if self.key.is_none() {
            emit(b"error no-key\n");
            return;
        }
        let result = self.with_signer(|signer| {
            let start = Instant::now();
            let signed = if stateless_only {
                signer.sign_stateless(message, context, None)
            } else {
                signer.sign(message, context, None)
            };
            let elapsed_ms = start.elapsed().as_millis();
            signed.map(|signed| (signed, elapsed_ms))
        });
        let Some(result) = result else {
            emit(b"error signer-unavailable\n");
            return;
        };
        match result {
            Ok((signed, elapsed_ms)) => {
                let mut out = Console;
                let len = signed.signature.len();
                match signed.mode {
                    SignMode::Stateful { counter } => {
                        let _ = writeln!(
                            out,
                            "sign ok mode=stateful ctr={counter} len={len} ms={elapsed_ms}"
                        );
                    }
                    SignMode::Stateless { reason } => {
                        let reason = match reason {
                            StatelessReason::Forced => "forced",
                            StatelessReason::Exhausted => "exhausted",
                            StatelessReason::Uncertain => "uncertain",
                        };
                        let _ = writeln!(
                            out,
                            "sign ok mode=stateless reason={reason} len={len} ms={elapsed_ms}"
                        );
                    }
                }
                emit(b"sig ");
                write_hex(signed.signature.as_bytes());
                emit(b"\n");
            }
            Err(error) => {
                let mut out = Console;
                let _ = writeln!(out, "error sign {error}");
            }
        }
    }

    fn verify_command(&mut self, message: &[u8], context: &[u8], signature: &[u8]) {
        let valid = self.with_signer(|signer| signer.verify(message, context, signature));
        match valid {
            Some(true) => emit(b"verify ok\n"),
            Some(false) => emit(b"verify fail\n"),
            None => emit(b"error no-key\n"),
        }
    }

    fn init_test(&mut self, seed: &[u8; SEED_SIZE], structure_bytes: [u8; 2]) {
        let structure = match TreeStructure::from_bytes(structure_bytes) {
            Ok(structure) => structure,
            Err(error) => {
                let mut out = Console;
                let _ = writeln!(out, "error structure {error}");
                return;
            }
        };
        let start = Instant::now();
        let pair = match shrincs::keygen(seed, structure) {
            Ok(pair) => pair,
            Err(error) => {
                let mut out = Console;
                let _ = writeln!(out, "error keygen {error}");
                return;
            }
        };
        let keygen_ms = start.elapsed().as_millis();
        match init_store(&mut self.flash, seed, structure_bytes) {
            Ok(()) => {
                self.key = Some(pair);
                self.structure = structure;
                self.structure_bytes = structure_bytes;
                self.seed_source = "flash-test";
                self.uncertain = false;
                let mut out = Console;
                let _ = write!(
                    out,
                    "init-test ok seed=flash-test structure={} keygen_ms={keygen_ms} pubkey=",
                    hex4(structure_bytes)
                );
                if let Some(key) = &self.key {
                    write_hex(&key.public);
                }
                let capacity = structure.stateful_capacity();
                let _ = writeln!(out, " state=ready next=0 capacity={capacity}");
            }
            Err(error) => {
                self.key = None;
                self.uncertain = true;
                self.seed_source = "init-failed";
                let mut out = Console;
                let _ = writeln!(out, "init-test error store={error:?} keygen_ms={keygen_ms}");
            }
        }
    }
}

struct Hex4([u8; 4]);

impl core::fmt::Display for Hex4 {
    fn fmt(&self, formatter: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        let text = core::str::from_utf8(&self.0).map_err(|_| core::fmt::Error)?;
        formatter.write_str(text)
    }
}

fn hex4(bytes: [u8; 2]) -> Hex4 {
    Hex4([
        HEX_DIGITS[(bytes[0] >> 4) as usize],
        HEX_DIGITS[(bytes[0] & 0x0f) as usize],
        HEX_DIGITS[(bytes[1] >> 4) as usize],
        HEX_DIGITS[(bytes[1] & 0x0f) as usize],
    ])
}

fn generate_seed(trng: Option<&Trng>) -> ([u8; SEED_SIZE], &'static str) {
    let mut seed = [0u8; SEED_SIZE];
    match trng {
        Some(trng) => {
            trng.read(&mut seed);
            (seed, "trng")
        }
        None => {
            let rng = Rng::new();
            rng.read(&mut seed);
            (seed, "rng-fallback")
        }
    }
}

fn boot_device(device: &mut Device, trng: Option<&Trng>) {
    match load_key(&mut device.flash) {
        Ok(KeyState::Valid { seed, structure }) => {
            let parsed = match TreeStructure::from_bytes(structure) {
                Ok(parsed) => parsed,
                Err(_) => {
                    device.seed_source = "corrupt";
                    device.key = None;
                    device.uncertain = true;
                    emit(b"key source=corrupt structure-invalid\n");
                    return;
                }
            };
            device.structure = parsed;
            device.structure_bytes = structure;
            let start = Instant::now();
            match shrincs::keygen(&seed, parsed) {
                Ok(pair) => {
                    let keygen_ms = start.elapsed().as_millis();
                    device.key = Some(pair);
                    device.seed_source = "flash";
                    device.uncertain = match load_counter(&mut device.flash) {
                        Ok(CounterLoad::Ready { .. }) => false,
                        Ok(_) => true,
                        Err(_) => true,
                    };
                    let mut out = Console;
                    let _ = writeln!(
                        out,
                        "key source=flash structure={} keygen_ms={keygen_ms}",
                        hex4(structure)
                    );
                }
                Err(error) => {
                    device.key = None;
                    device.seed_source = "keygen-error";
                    device.uncertain = true;
                    let mut out = Console;
                    let _ = writeln!(out, "key source=flash error={error}");
                }
            }
        }
        Ok(KeyState::Erased) => {
            let (seed, source) = generate_seed(trng);
            let start = Instant::now();
            let pair = match shrincs::keygen(&seed, DEFAULT_TREE) {
                Ok(pair) => pair,
                Err(error) => {
                    device.key = None;
                    device.seed_source = "keygen-error";
                    device.uncertain = true;
                    let mut out = Console;
                    let _ = writeln!(out, "key source={source} error={error}");
                    return;
                }
            };
            let keygen_ms = start.elapsed().as_millis();
            match init_store(&mut device.flash, &seed, DEFAULT_STRUCTURE) {
                Ok(()) => {
                    device.key = Some(pair);
                    device.structure = DEFAULT_TREE;
                    device.structure_bytes = DEFAULT_STRUCTURE;
                    device.seed_source = source;
                    device.uncertain = false;
                    let mut out = Console;
                    let _ = writeln!(
                        out,
                        "key source={source} structure={} generated=1 keygen_ms={keygen_ms}",
                        hex4(DEFAULT_STRUCTURE)
                    );
                    let _ = writeln!(out, "store init ok next=0");
                }
                Err(error) => {
                    device.key = Some(pair);
                    device.structure = DEFAULT_TREE;
                    device.structure_bytes = DEFAULT_STRUCTURE;
                    device.seed_source = match source {
                        "trng" => "trng-unpersisted",
                        _ => "rng-fallback-unpersisted",
                    };
                    device.uncertain = true;
                    let mut out = Console;
                    let _ = writeln!(
                        out,
                        "key source={} structure={} generated=1 keygen_ms={keygen_ms} store_error={error:?}",
                        device.seed_source,
                        hex4(DEFAULT_STRUCTURE)
                    );
                }
            }
        }
        Ok(KeyState::Corrupt) => {
            device.key = None;
            device.seed_source = "corrupt";
            device.uncertain = true;
            emit(b"key source=corrupt (run init-test to replace)\n");
        }
        Err(error) => {
            device.key = None;
            device.seed_source = "flash-error";
            device.uncertain = true;
            let mut out = Console;
            let _ = writeln!(out, "key source=flash-error detail={error:?}");
        }
    }
}

fn split_tokens<'a>(line: &'a [u8], out: &mut [&'a [u8]]) -> Result<usize, ()> {
    let mut index = 0;
    let mut count = 0;
    while index < line.len() {
        while index < line.len() && line[index].is_ascii_whitespace() {
            index += 1;
        }
        if index >= line.len() {
            break;
        }
        let start = index;
        while index < line.len() && !line[index].is_ascii_whitespace() {
            index += 1;
        }
        if count >= out.len() {
            return Err(());
        }
        out[count] = &line[start..index];
        count += 1;
    }
    Ok(count)
}

fn decode_message_context(
    tokens: &[&[u8]],
    message: &mut [u8; MAX_MESSAGE],
    context: &mut [u8; MAX_CONTEXT],
) -> Result<(usize, usize), &'static str> {
    let message_len = decode_hex(tokens[0], message).map_err(|_| "bad message hex")?;
    let context_len = if tokens.len() > 1 {
        decode_hex(tokens[1], context).map_err(|_| "bad context hex")?
    } else {
        0
    };
    Ok((message_len, context_len))
}

fn process_line(line: &[u8], device: &mut Device) {
    let mut token_slots: [&[u8]; 8] = [&[]; 8];
    let count = match split_tokens(line, &mut token_slots) {
        Ok(count) => count,
        Err(()) => {
            emit(b"error too-many-tokens\n");
            return;
        }
    };
    if count == 0 {
        return;
    }
    let command = token_slots[0];
    if command == b"status" {
        device.print_status();
    } else if command == b"pubkey" {
        device.print_pubkey();
    } else if command == b"help" {
        emit(
            b"commands: status | pubkey | sign <msg_hex> [ctx_hex] | sign-stateless <msg_hex> [ctx_hex] | verify <msg_hex> <sig_hex> [ctx_hex] | init-test <seed_hex> [structure_hex] | reboot\n",
        );
    } else if command == b"sign" || command == b"sign-stateless" {
        let stateless_only = command == b"sign-stateless";
        if count < 2 || count > 3 {
            emit(b"error usage: sign <msg_hex> [ctx_hex]\n");
            return;
        }
        let mut message = [0u8; MAX_MESSAGE];
        let mut context = [0u8; MAX_CONTEXT];
        let (message_len, context_len) = match decode_message_context(
            &token_slots[1..count],
            &mut message,
            &mut context,
        ) {
            Ok(lengths) => lengths,
            Err(error) => {
                let mut out = Console;
                let _ = writeln!(out, "error {error}");
                return;
            }
        };
        device.sign_command(
            &message[..message_len],
            &context[..context_len],
            stateless_only,
        );
    } else if command == b"verify" {
        if count < 3 || count > 4 {
            emit(b"error usage: verify <msg_hex> <sig_hex> [ctx_hex]\n");
            return;
        }
        let mut message = [0u8; MAX_MESSAGE];
        let mut context = [0u8; MAX_CONTEXT];
        let message_len = match decode_hex(token_slots[1], &mut message) {
            Ok(length) => length,
            Err(_) => {
                emit(b"error bad message hex\n");
                return;
            }
        };
        let mut signature_buf = [0u8; shrincs::STATELESS_SIGNATURE_SIZE];
        let signature_len = match decode_hex(token_slots[2], &mut signature_buf) {
            Ok(length) => length,
            Err(_) => {
                emit(b"error bad signature hex\n");
                return;
            }
        };
        let context_len = if count == 4 {
            match decode_hex(token_slots[3], &mut context) {
                Ok(length) => length,
                Err(_) => {
                    emit(b"error bad context hex\n");
                    return;
                }
            }
        } else {
            0
        };
        device.verify_command(
            &message[..message_len],
            &context[..context_len],
            &signature_buf[..signature_len],
        );
    } else if command == b"init-test" {
        if count < 2 || count > 3 {
            emit(b"error usage: init-test <seed_hex> [structure_hex]\n");
            return;
        }
        let mut seed = [0u8; SEED_SIZE];
        let seed_len = match decode_hex(token_slots[1], &mut seed) {
            Ok(length) => length,
            Err(_) => {
                emit(b"error bad seed hex\n");
                return;
            }
        };
        if seed_len != SEED_SIZE {
            emit(b"error seed must be 48 bytes\n");
            return;
        }
        let structure = if count == 3 {
            let mut structure = [0u8; 2];
            match decode_hex(token_slots[2], &mut structure) {
                Ok(2) => structure,
                _ => {
                    emit(b"error structure must be 2 bytes hex\n");
                    return;
                }
            }
        } else {
            DEFAULT_STRUCTURE
        };
        device.init_test(&seed, structure);
    } else if command == b"reboot" {
        emit(b"rebooting\n");
        flush_console();
        esp_hal::system::software_reset()
    } else {
        emit(b"error unknown-command\n");
    }
}

pub fn run() -> ! {
    let config = esp_hal::Config::default().with_cpu_clock(CpuClock::max());
    let peripherals = esp_hal::init(config);
    let _trng_source = TrngSource::new(peripherals.RNG, peripherals.ADC1);
    let trng = Trng::try_new().ok();

    let uart = match Uart::new(peripherals.UART0, UartConfig::default()) {
        Ok(uart) => uart.with_tx(peripherals.GPIO16).with_rx(peripherals.GPIO17),
        Err(_) => loop {
            core::hint::spin_loop();
        },
    };
    install_console(uart);

    let opened = Instant::now();
    while opened.elapsed() < Duration::from_millis(2000) {
        core::hint::spin_loop();
    }

    let mut out = Console;
    let _ = writeln!(out, "\nshrincs-c6 boot");
    let mac = esp_hal::efuse::base_mac_address();
    let _ = writeln!(out, "part esp32c6 mac {mac}");
    let _ = writeln!(
        out,
        "flash region base=0x{FLASH_BASE:08x} size={REGION_SIZE} sectors={}",
        REGION_SIZE / SECTOR_SIZE
    );

    let mut device = Device::new(EspFlash::mount());
    boot_device(&mut device, trng.as_ref());
    device.print_status();
    emit(b"ready\n");

    let mut line = [0u8; LINE_MAX];
    let mut filled = 0usize;
    let mut overflow = false;
    let mut chunk = [0u8; 64];
    loop {
        let count = read_chunk(&mut chunk);
        for &byte in &chunk[..count] {
            if byte == b'\n' {
                if overflow {
                    emit(b"error line-too-long\n");
                } else {
                    process_line(&line[..filled], &mut device);
                }
                filled = 0;
                overflow = false;
            } else if byte != b'\r' {
                if filled < line.len() {
                    line[filled] = byte;
                    filled += 1;
                } else {
                    overflow = true;
                }
            }
        }
    }
}
