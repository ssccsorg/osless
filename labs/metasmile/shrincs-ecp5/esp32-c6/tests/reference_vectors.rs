use shrincs::{
    PUBLIC_KEY_SIZE, SECRET_KEY_SIZE, STATELESS_SIGNATURE_SIZE, TreeStructure,
    keygen, pubkey_from_seckey, sign, verify,
};

fn csv_rows(text: &str) -> Vec<Vec<String>> {
    text.lines()
        .skip(1)
        .filter(|line| !line.trim().is_empty())
        .map(|line| line.split(',').map(str::to_string).collect())
        .collect()
}

fn hex(hex: &str) -> Vec<u8> {
    let mut out = vec![0u8; hex.len() / 2];
    let n = shrincs_c6::decode_hex(hex.as_bytes(), &mut out).expect("valid hex");
    out.truncate(n);
    out
}

fn fixed<const N: usize>(hex_str: &str) -> [u8; N] {
    let bytes = hex(hex_str);
    let mut out = [0u8; N];
    out.copy_from_slice(&bytes);
    out
}

#[test]
fn crc32_known_vector() {
    assert_eq!(shrincs_c6::crc32(b"123456789"), 0xcbf4_3926);
}

#[test]
fn keygen_matches_vendored_vectors() {
    let rows = csv_rows(include_str!("../ref/shrincs-bip/test_vectors/keygen.csv"));
    assert_eq!(rows.len(), 6);
    for row in rows {
        assert_eq!(row.len(), 4);
        let seed: [u8; 48] = fixed(&row[0]);
        let structure_bytes: [u8; 2] = fixed(&row[1]);
        let seckey: [u8; SECRET_KEY_SIZE] = fixed(&row[2]);
        let pubkey: [u8; PUBLIC_KEY_SIZE] = fixed(&row[3]);

        let structure = TreeStructure::from_bytes(structure_bytes)
            .unwrap_or_else(|_| panic!("structure {}", row[1]));
        assert_eq!(structure.to_bytes(), structure_bytes);

        let pair = keygen(&seed, structure).unwrap_or_else(|_| panic!("keygen {}", row[1]));
        assert_eq!(pair.secret, seckey, "secret key mismatch for {}", row[1]);
        assert_eq!(pair.public, pubkey, "public key mismatch for {}", row[1]);
        assert_eq!(pubkey_from_seckey(&pair.secret), pubkey);
    }
}

#[test]
fn signatures_match_vendored_vectors() {
    let rows = csv_rows(include_str!(
        "../ref/shrincs-bip/test_vectors/signatures_valid.csv"
    ));
    assert_eq!(rows.len(), 4);
    for (index, row) in rows.iter().enumerate() {
        assert_eq!(row.len(), 7);
        let seckey: [u8; SECRET_KEY_SIZE] = fixed(&row[0]);
        let pubkey: [u8; PUBLIC_KEY_SIZE] = fixed(&row[1]);
        let message = hex(&row[2]);
        let context = hex(&row[3]);
        let opt_rand = if row[4].is_empty() {
            None
        } else {
            Some(fixed::<16>(&row[4]))
        };
        let state_ctr = if row[5].is_empty() {
            None
        } else {
            Some(row[5].parse::<u64>().expect("state_ctr"))
        };
        let expected = hex(&row[6]);

        assert_eq!(pubkey_from_seckey(&seckey), pubkey);
        let signature = sign(&message, &context, &seckey, state_ctr, opt_rand.as_ref())
            .unwrap_or_else(|error| panic!("sign row {index}: {error:?}"));
        assert_eq!(
            signature.as_bytes(),
            expected.as_slice(),
            "signature mismatch row {index}"
        );

        match state_ctr {
            None => {
                assert!(signature.is_stateless(), "row {index} must be stateless");
                assert_eq!(signature.len(), STATELESS_SIGNATURE_SIZE);
                assert_eq!(signature.as_bytes()[0], 0xff);
            }
            Some(_) => {
                assert!(signature.is_stateful(), "row {index} must be stateful");
                assert!(signature.len() < STATELESS_SIGNATURE_SIZE);
            }
        }

        assert!(verify(&message, signature.as_bytes(), &context, &pubkey));
        assert!(!verify(&message, signature.as_bytes(), b"wrong", &pubkey));
        assert!(!verify(b"wrong", signature.as_bytes(), &context, &pubkey));
        if index == 0 {
            assert_eq!(signature.as_bytes()[0], 254);
            assert_eq!(signature.len(), 548);
        }
        if index == 1 {
            assert_eq!(signature.as_bytes()[0], 252);
        }
        if index == 2 {
            assert_eq!(signature.as_bytes()[0], 250);
        }
    }
}

#[test]
fn tree_structure_rules_match_reference() {
    let uxmss = TreeStructure::from_bytes([0, 6]).unwrap();
    assert_eq!(uxmss.stateful_capacity(), 7);
    assert_eq!(uxmss.to_bytes(), [0, 6]);

    let bxmss = TreeStructure::from_bytes([1, 5]).unwrap();
    assert_eq!(bxmss.stateful_capacity(), 32);

    assert_eq!(TreeStructure::from_bytes([0, 0]).unwrap().stateful_capacity(), 0);
    assert_eq!(TreeStructure::from_bytes([1, 0]).unwrap().stateful_capacity(), 0);
    assert_eq!(TreeStructure::from_bytes([1, 64]).unwrap().stateful_capacity(), 1u128 << 64);
    assert!(TreeStructure::from_bytes([1, 65]).is_err());
    assert!(TreeStructure::from_bytes([2, 0]).is_err());
}

#[test]
fn counter_selection_and_context() {
    let row = csv_rows(include_str!(
        "../ref/shrincs-bip/test_vectors/signatures_valid.csv"
    ))
    .remove(2);
    let seckey: [u8; SECRET_KEY_SIZE] = fixed(&row[0]);
    let pubkey: [u8; PUBLIC_KEY_SIZE] = fixed(&row[1]);
    let message = b"hello";

    let first = sign(message, b"", &seckey, Some(0), None).unwrap();
    assert!(first.is_stateful());
    assert_eq!(first.as_bytes()[0], 250);
    let third = sign(message, b"", &seckey, Some(22), None).unwrap();
    assert_eq!(third.as_bytes(), hex(&row[6]).as_slice());

    let ctx_sig = sign(message, b"ctx", &seckey, Some(0), None).unwrap();
    assert!(ctx_sig.is_stateful());
    assert_ne!(ctx_sig.as_bytes(), first.as_bytes());
    assert!(verify(message, ctx_sig.as_bytes(), b"ctx", &pubkey));
    assert!(!verify(message, ctx_sig.as_bytes(), b"", &pubkey));

    let exhausted = sign(message, b"", &seckey, Some(32), None).unwrap();
    assert!(exhausted.is_stateless());
    assert!(verify(message, exhausted.as_bytes(), b"", &pubkey));
}

#[test]
fn uxmss_counter_positions() {
    let rows = csv_rows(include_str!(
        "../ref/shrincs-bip/test_vectors/signatures_valid.csv"
    ));
    let row = &rows[0];
    let seckey: [u8; SECRET_KEY_SIZE] = fixed(&row[0]);
    let pubkey: [u8; PUBLIC_KEY_SIZE] = fixed(&row[1]);
    let message = b"hello";

    for counter in 0u64..=6 {
        let signature = sign(message, b"", &seckey, Some(counter), None).unwrap();
        assert!(signature.is_stateful(), "counter {counter} must be stateful");
        let expected_indicator = if counter == 6 {
            255 - 6
        } else {
            255 - 1 - counter as u8
        };
        assert_eq!(signature.as_bytes()[0], expected_indicator);
        assert!(verify(message, signature.as_bytes(), b"", &pubkey));
    }

    let fallback = sign(message, b"", &seckey, Some(7), None).unwrap();
    assert!(fallback.is_stateless());
    assert_eq!(fallback.as_bytes(), hex(&rows[3][6]).as_slice());
}

#[test]
fn decode_hex_rejects_bad_input() {
    let mut out = [0u8; 4];
    assert_eq!(
        shrincs_c6::decode_hex(b"0", &mut out),
        Err(shrincs_c6::HexError::OddLength)
    );
    assert_eq!(
        shrincs_c6::decode_hex(b"0g", &mut out),
        Err(shrincs_c6::HexError::InvalidChar)
    );
    assert_eq!(
        shrincs_c6::decode_hex(b"0011223344", &mut out),
        Err(shrincs_c6::HexError::BufferTooSmall)
    );
    assert_eq!(shrincs_c6::decode_hex(b"00ff", &mut out), Ok(2));
    assert_eq!(&out[..2], &[0x00, 0xff]);
}
