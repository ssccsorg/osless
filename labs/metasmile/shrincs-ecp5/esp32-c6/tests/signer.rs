mod common;

use common::{SimFlash, decode};
use shrincs::{Keypair, TreeStructure};
use shrincs_c6::{
    COUNTER_SLOT_OFFSETS, SignMode, Signer, SignerStatus, StatelessReason, init_store,
};

fn signature_rows() -> Vec<Vec<String>> {
    include_str!("../ref/shrincs-bip/test_vectors/signatures_valid.csv")
        .lines()
        .skip(1)
        .filter(|line| !line.trim().is_empty())
        .map(|line| line.split(',').map(str::to_string).collect())
        .collect()
}

fn fixed<const N: usize>(hex_str: &str) -> [u8; N] {
    let bytes = decode(hex_str);
    let mut out = [0u8; N];
    out.copy_from_slice(&bytes);
    out
}

fn keypair_from_row(row: &[String]) -> Keypair {
    Keypair {
        secret: fixed(&row[0]),
        public: fixed(&row[1]),
    }
}

#[test]
fn stateful_flow_persists_counter_across_reboot() {
    let rows = signature_rows();
    let pair = keypair_from_row(&rows[0]);
    let seed: [u8; 48] = fixed(&rows[0][0][..96]);
    let structure_bytes: [u8; 2] = fixed(&rows[0][0][128..132]);
    let structure = TreeStructure::from_bytes(structure_bytes).unwrap();
    let expected = decode(&rows[0][6]);

    let mut flash = SimFlash::erased();
    init_store(&mut flash, &seed, structure_bytes).unwrap();

    {
        let mut signer = Signer::open(&mut flash, &seed, structure).unwrap();
        assert_eq!(&signer.keypair().secret, &pair.secret);
        assert_eq!(signer.public_key(), &pair.public);
        assert_eq!(
            signer.status(),
            SignerStatus::Ready {
                next: 0,
                capacity: 7
            }
        );

        let signed = signer.sign(b"hello", b"", None).unwrap();
        assert_eq!(signed.mode, SignMode::Stateful { counter: 0 });
        assert_eq!(signed.signature.as_bytes(), expected.as_slice());
        assert!(signer.verify(b"hello", b"", signed.signature.as_bytes()));
        assert!(!signer.verify(b"hello", b"wrong", signed.signature.as_bytes()));
        assert_eq!(
            signer.status(),
            SignerStatus::Ready {
                next: 1,
                capacity: 7
            }
        );
    }

    let mut rebooted = flash.reboot();
    let mut signer = Signer::from_keypair(&mut rebooted, pair.clone()).unwrap();
    assert_eq!(
        signer.status(),
        SignerStatus::Ready {
            next: 1,
            capacity: 7
        }
    );
    let second = signer.sign(b"hello", b"", None).unwrap();
    assert_eq!(second.mode, SignMode::Stateful { counter: 1 });
    assert!(second.signature.is_stateful());
    assert_eq!(second.signature.as_bytes()[0], 253);
    assert!(signer.verify(b"hello", b"", second.signature.as_bytes()));

    let with_context = signer.sign(b"hello", b"ctx", None).unwrap();
    assert_eq!(with_context.mode, SignMode::Stateful { counter: 2 });
    assert!(signer.verify(b"hello", b"ctx", with_context.signature.as_bytes()));
    assert!(!signer.verify(b"hello", b"", with_context.signature.as_bytes()));
}

#[test]
fn exhausted_state_falls_back_to_stateless() {
    let seed = [0x33; 48];
    let structure = TreeStructure::Unbalanced { depth: 1 };
    let pair = shrincs::keygen(&seed, structure).unwrap();
    let mut flash = SimFlash::erased();
    init_store(&mut flash, &seed, structure.to_bytes()).unwrap();

    let mut signer = Signer::from_keypair(&mut flash, pair.clone()).unwrap();
    assert_eq!(
        signer.status(),
        SignerStatus::Ready {
            next: 0,
            capacity: 2
        }
    );
    let first = signer.sign(b"one", b"", None).unwrap();
    assert_eq!(first.mode, SignMode::Stateful { counter: 0 });
    let second = signer.sign(b"two", b"", None).unwrap();
    assert_eq!(second.mode, SignMode::Stateful { counter: 1 });
    assert_eq!(
        signer.status(),
        SignerStatus::Exhausted {
            next: 2,
            capacity: 2
        }
    );

    drop(signer);
    let programs = flash.program_calls;
    let mut signer = Signer::from_keypair(&mut flash, pair.clone()).unwrap();
    let third = signer.sign(b"three", b"", None).unwrap();
    assert_eq!(
        third.mode,
        SignMode::Stateless {
            reason: StatelessReason::Exhausted
        }
    );
    assert!(third.signature.is_stateless());
    assert!(signer.verify(b"three", b"", third.signature.as_bytes()));
    drop(signer);
    assert_eq!(flash.program_calls, programs);
}

#[test]
fn uncertain_state_falls_back_to_stateless() {
    let rows = signature_rows();
    let pair = keypair_from_row(&rows[3]);
    let seed: [u8; 48] = fixed(&rows[3][0][..96]);
    let structure: [u8; 2] = fixed(&rows[3][0][128..132]);

    let mut flash = SimFlash::erased();
    init_store(&mut flash, &seed, structure).unwrap();
    flash.corrupt(COUNTER_SLOT_OFFSETS[0], 0x01);

    let mut signer = Signer::from_keypair(&mut flash, pair.clone()).unwrap();
    assert!(signer.is_uncertain());
    assert_eq!(signer.status(), SignerStatus::Uncertain);
    let signed = signer.sign(b"hello", b"", None).unwrap();
    assert_eq!(
        signed.mode,
        SignMode::Stateless {
            reason: StatelessReason::Uncertain
        }
    );
    assert_eq!(signed.signature.as_bytes(), decode(&rows[3][6]).as_slice());
    assert!(signer.verify(b"hello", b"", signed.signature.as_bytes()));
    assert!(signer.is_uncertain());
}

#[test]
fn reserve_failure_marks_state_uncertain_for_the_boot() {
    let rows = signature_rows();
    let pair = keypair_from_row(&rows[0]);
    let seed: [u8; 48] = fixed(&rows[0][0][..96]);
    let structure: [u8; 2] = fixed(&rows[0][0][128..132]);

    let mut flash = SimFlash::erased();
    init_store(&mut flash, &seed, structure).unwrap();
    let baseline = flash.program_calls;
    flash.flip_program_bit = true;

    let mut signer = Signer::from_keypair(&mut flash, pair).unwrap();
    let signed = signer.sign(b"hello", b"", None).unwrap();
    assert_eq!(
        signed.mode,
        SignMode::Stateless {
            reason: StatelessReason::Uncertain
        }
    );
    assert!(signer.verify(b"hello", b"", signed.signature.as_bytes()));
    assert!(signer.is_uncertain());
    assert_eq!(signer.status(), SignerStatus::Uncertain);
    drop(signer);
    assert_eq!(flash.program_calls, baseline + 1);
}
