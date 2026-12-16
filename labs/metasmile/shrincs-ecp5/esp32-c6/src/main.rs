#![cfg_attr(target_os = "none", no_std)]
#![cfg_attr(target_os = "none", no_main)]

#[cfg(target_os = "none")]
mod firmware;

#[cfg(target_os = "none")]
#[esp_hal::main]
fn main() -> ! {
    firmware::run()
}

#[cfg(not(target_os = "none"))]
fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if let Err(message) = run_host(&args) {
        eprintln!("{message}");
        std::process::exit(2);
    }
}

#[cfg(not(target_os = "none"))]
fn decode(hex: &str) -> Result<Vec<u8>, String> {
    if hex.len() % 2 != 0 {
        return Err("hex has odd length".to_string());
    }
    let mut out = vec![0u8; hex.len() / 2];
    let written = shrincs_c6::decode_hex(hex.as_bytes(), &mut out)
        .map_err(|error| format!("hex: {error:?}"))?;
    out.truncate(written);
    Ok(out)
}

#[cfg(not(target_os = "none"))]
fn encode(bytes: &[u8]) -> String {
    const DIGITS: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &byte in bytes {
        out.push(DIGITS[(byte >> 4) as usize] as char);
        out.push(DIGITS[(byte & 0x0f) as usize] as char);
    }
    out
}

#[cfg(not(target_os = "none"))]
fn run_host(args: &[String]) -> Result<(), String> {
    let Some(command) = args.first().map(String::as_str) else {
        return Err("usage: shrincs-c6 <keygen|pubkey|verify> ...".to_string());
    };
    match command {
        "keygen" => {
            if args.len() != 3 {
                return Err("usage: shrincs-c6 keygen <seed_hex> <structure_hex>".to_string());
            }
            let seed = decode(&args[1])?;
            let structure = decode(&args[2])?;
            let seed: [u8; 48] = seed
                .try_into()
                .map_err(|_| "seed must be 48 bytes".to_string())?;
            let structure: [u8; 2] = structure
                .try_into()
                .map_err(|_| "structure must be 2 bytes".to_string())?;
            let tree = shrincs::TreeStructure::from_bytes(structure)
                .map_err(|error| format!("structure: {error:?}"))?;
            let pair = shrincs::keygen(&seed, tree).map_err(|error| format!("keygen: {error:?}"))?;
            println!("seckey {}", encode(&pair.secret));
            println!("pubkey {}", encode(&pair.public));
            Ok(())
        }
        "pubkey" => {
            if args.len() != 2 {
                return Err("usage: shrincs-c6 pubkey <seckey_hex>".to_string());
            }
            let secret = decode(&args[1])?;
            let secret: [u8; shrincs::SECRET_KEY_SIZE] = secret
                .try_into()
                .map_err(|_| "secret key must be 82 bytes".to_string())?;
            let public = shrincs::pubkey_from_seckey(&secret);
            println!("pubkey {}", encode(&public));
            Ok(())
        }
        "verify" => {
            if args.len() < 4 || args.len() > 5 {
                return Err(
                    "usage: shrincs-c6 verify <pubkey_hex> <message_hex> <signature_hex> [ctx_hex]"
                        .to_string(),
                );
            }
            let public = decode(&args[1])?;
            let message = decode(&args[2])?;
            let signature = decode(&args[3])?;
            let context = if args.len() == 5 {
                decode(&args[4])?
            } else {
                Vec::new()
            };
            if shrincs::verify(&message, &signature, &context, &public) {
                println!("verify ok");
                Ok(())
            } else {
                println!("verify fail");
                Err("signature rejected".to_string())
            }
        }
        other => Err(format!("unknown command: {other}")),
    }
}
