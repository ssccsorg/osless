mod common;

use common::SimFlash;
use shrincs_c6::{
    COUNTER_SLOT_OFFSETS, CounterLoad, DEFAULT_STRUCTURE, KeyState, ReserveOutcome, StoreError,
    init_store, load_counter, load_key, reserve_counter, write_key,
};

fn seed() -> [u8; 48] {
    [0x42; 48]
}

#[test]
fn fresh_flash_is_erased_and_uninitialized() {
    let mut flash = SimFlash::erased();
    assert_eq!(load_key(&mut flash).unwrap(), KeyState::Erased);
    assert_eq!(load_counter(&mut flash).unwrap(), CounterLoad::Erased);
    assert_eq!(
        reserve_counter(&mut flash, 256).unwrap(),
        ReserveOutcome::Uncertain
    );
}

#[test]
fn init_roundtrip_and_corruption_detection() {
    let mut flash = SimFlash::erased();
    init_store(&mut flash, &seed(), DEFAULT_STRUCTURE).unwrap();

    assert_eq!(
        load_key(&mut flash).unwrap(),
        KeyState::Valid {
            seed: seed(),
            structure: DEFAULT_STRUCTURE
        }
    );
    assert_eq!(
        load_counter(&mut flash).unwrap(),
        CounterLoad::Ready { next: 0 }
    );
    assert!(!flash.sector_is_erased(COUNTER_SLOT_OFFSETS[0]));
    assert!(flash.sector_is_erased(COUNTER_SLOT_OFFSETS[1]));

    let mut bad_seed_crc = flash.reboot();
    bad_seed_crc.corrupt(60, 0x01);
    assert_eq!(load_key(&mut bad_seed_crc).unwrap(), KeyState::Corrupt);

    let mut bad_seed_magic = flash.reboot();
    bad_seed_magic.corrupt(0, 0x01);
    assert_eq!(load_key(&mut bad_seed_magic).unwrap(), KeyState::Corrupt);

    let mut bad_counter_crc = flash.reboot();
    bad_counter_crc.corrupt(COUNTER_SLOT_OFFSETS[0] + 16, 0x80);
    assert_eq!(
        load_counter(&mut bad_counter_crc).unwrap(),
        CounterLoad::Uncertain
    );
}

#[test]
fn write_key_rejects_invalid_structure_without_erasing() {
    let mut flash = SimFlash::erased();
    assert_eq!(
        write_key(&mut flash, &seed(), [2, 0]),
        Err(StoreError::InvalidStructure)
    );
    assert_eq!(flash.erase_calls, 0);
    assert_eq!(flash.program_calls, 0);
}

#[test]
fn reserve_sequence_alternates_slot_and_erases_old() {
    let mut flash = SimFlash::erased();
    init_store(&mut flash, &seed(), DEFAULT_STRUCTURE).unwrap();

    for expected in 0u64..8 {
        assert_eq!(
            reserve_counter(&mut flash, 100).unwrap(),
            ReserveOutcome::Reserved(expected)
        );
        assert_eq!(
            load_counter(&mut flash).unwrap(),
            CounterLoad::Ready { next: expected + 1 }
        );
        let active = ((expected + 1) % 2) as usize;
        assert!(
            !flash.sector_is_erased(COUNTER_SLOT_OFFSETS[active]),
            "active slot must hold a record"
        );
        assert!(
            flash.sector_is_erased(COUNTER_SLOT_OFFSETS[1 - active]),
            "old slot must be erased after a reservation"
        );
    }
}

#[test]
fn capacity_exhaustion_is_sticky_and_does_not_write() {
    let mut flash = SimFlash::erased();
    init_store(&mut flash, &seed(), DEFAULT_STRUCTURE).unwrap();

    assert_eq!(reserve_counter(&mut flash, 2).unwrap(), ReserveOutcome::Reserved(0));
    assert_eq!(reserve_counter(&mut flash, 2).unwrap(), ReserveOutcome::Reserved(1));
    let programs = flash.program_calls;
    let erases = flash.erase_calls;
    assert_eq!(reserve_counter(&mut flash, 2).unwrap(), ReserveOutcome::Exhausted);
    assert_eq!(reserve_counter(&mut flash, 2).unwrap(), ReserveOutcome::Exhausted);
    assert_eq!(flash.program_calls, programs);
    assert_eq!(flash.erase_calls, erases);
    assert_eq!(load_counter(&mut flash).unwrap(), CounterLoad::Ready { next: 2 });
    assert_eq!(reserve_counter(&mut flash, 0).unwrap(), ReserveOutcome::Exhausted);
}

#[test]
fn failed_program_keeps_previous_counter_and_can_be_retried() {
    let mut flash = SimFlash::erased();
    init_store(&mut flash, &seed(), DEFAULT_STRUCTURE).unwrap();
    assert_eq!(reserve_counter(&mut flash, 100).unwrap(), ReserveOutcome::Reserved(0));

    let mut crashing = flash.reboot();
    crashing.truncate_program_to = Some(8);
    assert_eq!(
        reserve_counter(&mut crashing, 100),
        Err(StoreError::FlashProgram)
    );
    assert_eq!(
        load_counter(&mut crashing).unwrap(),
        CounterLoad::Ready { next: 1 }
    );

    let mut rebooted = crashing.reboot();
    assert_eq!(
        reserve_counter(&mut rebooted, 100).unwrap(),
        ReserveOutcome::Reserved(1)
    );
    assert_eq!(
        load_counter(&mut rebooted).unwrap(),
        CounterLoad::Ready { next: 2 }
    );

    let mut erasing = flash.reboot();
    erasing.fail_erase = true;
    assert_eq!(
        reserve_counter(&mut erasing, 100),
        Err(StoreError::FlashErase)
    );
    erasing.fail_erase = false;
    assert_eq!(load_counter(&mut erasing).unwrap(), CounterLoad::Ready { next: 1 });
    assert_eq!(
        reserve_counter(&mut erasing, 100).unwrap(),
        ReserveOutcome::Reserved(1)
    );
}

#[test]
fn readback_mismatch_is_reported_and_old_counter_survives() {
    let mut flash = SimFlash::erased();
    init_store(&mut flash, &seed(), DEFAULT_STRUCTURE).unwrap();

    let mut bad = flash.reboot();
    bad.flip_program_bit = true;
    assert_eq!(reserve_counter(&mut bad, 100), Err(StoreError::Verify));
    assert_eq!(load_counter(&mut bad).unwrap(), CounterLoad::Ready { next: 0 });

    let mut rebooted = bad.reboot();
    assert_eq!(
        reserve_counter(&mut rebooted, 100).unwrap(),
        ReserveOutcome::Reserved(0)
    );
}

#[test]
fn reserved_counter_is_not_reused_after_reboot() {
    let mut flash = SimFlash::erased();
    init_store(&mut flash, &seed(), DEFAULT_STRUCTURE).unwrap();
    assert_eq!(reserve_counter(&mut flash, 100).unwrap(), ReserveOutcome::Reserved(0));

    let mut rebooted = flash.reboot();
    assert_eq!(
        reserve_counter(&mut rebooted, 100).unwrap(),
        ReserveOutcome::Reserved(1)
    );
    let next_boot = rebooted.reboot();
    assert_eq!(
        load_counter(&mut next_boot.clone()).unwrap(),
        CounterLoad::Ready { next: 2 }
    );
}

#[test]
fn both_valid_slots_select_the_higher_value() {
    let mut after_first = SimFlash::erased();
    init_store(&mut after_first, &seed(), DEFAULT_STRUCTURE).unwrap();
    assert_eq!(reserve_counter(&mut after_first, 100).unwrap(), ReserveOutcome::Reserved(0));
    let slot_one_record = after_first.data
        [COUNTER_SLOT_OFFSETS[1] as usize..COUNTER_SLOT_OFFSETS[1] as usize + 20]
        .to_vec();

    let mut after_second = after_first.reboot();
    assert_eq!(reserve_counter(&mut after_second, 100).unwrap(), ReserveOutcome::Reserved(1));
    let slot_zero_record = after_second.data
        [COUNTER_SLOT_OFFSETS[0] as usize..COUNTER_SLOT_OFFSETS[0] as usize + 20]
        .to_vec();

    let mut mixed = SimFlash::erased();
    mixed.data[COUNTER_SLOT_OFFSETS[0] as usize..COUNTER_SLOT_OFFSETS[0] as usize + 20]
        .copy_from_slice(&slot_zero_record);
    mixed.data[COUNTER_SLOT_OFFSETS[1] as usize..COUNTER_SLOT_OFFSETS[1] as usize + 20]
        .copy_from_slice(&slot_one_record);
    assert_eq!(
        load_counter(&mut mixed).unwrap(),
        CounterLoad::Ready { next: 2 }
    );

    let mut rebooted = mixed.reboot();
    assert_eq!(reserve_counter(&mut rebooted, 100).unwrap(), ReserveOutcome::Reserved(2));
    assert_eq!(load_counter(&mut rebooted).unwrap(), CounterLoad::Ready { next: 3 });
}

#[test]
fn corrupt_both_slots_is_uncertain() {
    let mut flash = SimFlash::erased();
    init_store(&mut flash, &seed(), DEFAULT_STRUCTURE).unwrap();
    flash.corrupt(COUNTER_SLOT_OFFSETS[0], 0x01);
    assert_eq!(load_counter(&mut flash).unwrap(), CounterLoad::Uncertain);
    assert_eq!(reserve_counter(&mut flash, 100).unwrap(), ReserveOutcome::Uncertain);
}
