"""
Checks the counter store's rules (`model/store.py`) under loss of power.

A memory that loses power in the middle of a sequence of byte writes has
taken some of them, may hold anything in the byte that was being
written, and has not taken the rest. For every such point in installing
a key and in reserving each counter, and for several values of the byte
in flight, the store must come back in a state from which:

  * no counter that was ever handed out is handed out again;
  * the counter never goes down;
  * a counter is handed out only for a key that is whole.
"""
import random
import unittest

from model import store


class CutMemory:
    """A byte memory that stops taking writes after `budget` of them. The
    write after the last one taken leaves `debris` in its byte (None: the
    byte keeps its old value), and every later write is lost."""

    def __init__(self, data, budget=None, debris=None):
        self.data, self.budget, self.debris = bytearray(data), budget, debris
        self.writes = 0

    def __getitem__(self, key):
        return self.data[key]

    def __setitem__(self, at, value):
        self.writes += 1
        if self.budget is None or self.writes <= self.budget:
            self.data[at] = value
        elif self.writes == self.budget + 1 and self.debris is not None:
            self.data[at] = self.debris


def make_key(rng, depth):
    return rng.randbytes(64) + bytes([0, depth]) + rng.randbytes(16)


DEBRIS = (None, 0x00, 0xFF, 0x43, 0xA5)


class Store(unittest.TestCase):
    def test_layout(self):
        self.assertEqual((store.KEY_RECORD_SIZE, store.SLOT_SIZE), (91, 17))
        self.assertLessEqual(store.KEY_AT + store.KEY_RECORD_SIZE, store.SLOTS_AT[0])
        self.assertLessEqual(store.SLOTS_AT[0] + store.SLOT_SIZE, store.SLOTS_AT[1])

    def test_a_key_s_whole_life(self):
        rng = random.Random(1)
        key = make_key(rng, 5)
        nv = bytearray(rng.randbytes(256))                     # a memory with rubbish in it
        self.assertEqual(store.read_state(nv).status, store.NO_KEY)
        self.assertIsNone(store.reserve(nv))
        self.assertTrue(store.provision(nv, key))
        self.assertEqual([store.reserve(nv) for _ in range(8)], [0, 1, 2, 3, 4, 5, None, None])
        self.assertEqual(store.read_state(nv).status, store.USED_UP)
        self.assertFalse(store.provision(nv, make_key(rng, 5)))        # not over a key that is there
        self.assertEqual(store.read_state(nv).seckey, key)
        store.wipe(nv)
        self.assertEqual(store.read_state(nv).status, store.NO_KEY)
        self.assertTrue(store.provision(nv, make_key(rng, 2)))
        self.assertEqual([store.reserve(nv) for _ in range(4)], [0, 1, 2, None])

    def test_keys_with_nothing_to_sign_with(self):
        rng = random.Random(2)
        for shape, depth in ((0, 0), (1, 4)):                  # no stateful tree; a shape not done
            nv = bytearray(256)
            self.assertTrue(store.provision(nv, rng.randbytes(64) + bytes([shape, depth]) + rng.randbytes(16)))
            self.assertEqual(store.read_state(nv).status, store.USED_UP)
            self.assertIsNone(store.reserve(nv))

    def test_a_slot_of_another_key_is_not_this_key_s_counter(self):
        rng = random.Random(3)
        a, b = make_key(rng, 9), make_key(rng, 9)
        nv = bytearray(256)
        store.provision(nv, a)
        for _ in range(4):
            store.reserve(nv)
        slots = bytes(nv[0x80:0xC0])
        store.wipe(nv)
        store.provision(nv, b)
        nv[0x80:0xC0] = slots                                  # the first key's counter slots put back
        self.assertEqual(store.read_state(nv).status, store.NO_COUNTER)
        self.assertIsNone(store.reserve(nv))

    def test_damage_to_one_slot(self):
        rng = random.Random(4)
        nv = bytearray(256)
        store.provision(nv, make_key(rng, 9))
        self.assertEqual([store.reserve(nv) for _ in range(3)], [0, 1, 2])
        current = store.read_state(nv)
        self.assertEqual(current.counter, 3)
        for bit in range(8 * store.SLOT_SIZE):
            for which in (0, 1):
                hurt = bytearray(nv)
                hurt[store.SLOTS_AT[which] + bit // 8] ^= 1 << (bit % 8)
                state = store.read_state(hurt)
                # Either slot spoiled, at any time: the other holds the same counter.
                self.assertEqual((state.status, state.counter), (store.READY, 3))
                self.assertEqual(state.behind, which)          # and the spoiled one is rewritten first
                self.assertEqual(store.reserve(hurt), 3)
                self.assertEqual(bytes(hurt), bytes(self.after_one_more(nv)))
        both = bytearray(nv)
        both[store.SLOTS_AT[0] + 7] ^= 1
        both[store.SLOTS_AT[1] + 7] ^= 1
        self.assertEqual(store.read_state(both).status, store.NO_COUNTER)

    @staticmethod
    def after_one_more(nv):
        nv = bytearray(nv)
        store.reserve(nv)
        return nv

    def test_power_cut(self):
        rng = random.Random(5)
        depth = 6
        key = make_key(rng, depth)
        checked = 0
        # The cut can come while installing the key, or in any of the reservations after.
        for cut_in in range(depth + 3):                        # 0: installing; n: the n-th reservation
            base = bytearray(256)
            handed_out = []
            if cut_in > 0:
                store.provision(base, key)
                for _ in range(cut_in - 1):
                    handed_out.append(store.reserve(base))
            before = store.read_state(base)
            length = len(store.writes_for_provision(key)) if cut_in == 0 else 2 * store.SLOT_SIZE
            for budget in range(length + 1):
                for debris, hurt in [(d, None) for d in DEBRIS] + [(0xFF, 0), (0xFF, 1)]:
                    start = bytearray(base)
                    if hurt is not None and cut_in > 0:        # one slot damaged at rest, then the cut
                        start[store.SLOTS_AT[hurt] + 9] ^= 0x10
                    nv = CutMemory(start, budget, debris)
                    got = store.provision(nv, key) if cut_in == 0 else store.reserve(nv)
                    out = list(handed_out)
                    if cut_in > 0 and nv.writes <= budget and got is not None:
                        out.append(got)                        # it finished before the cut: the signature went out
                    after = bytearray(nv.data)                 # power comes back
                    state = store.read_state(after)
                    if cut_in == 0:
                        # A cut while a key is installed leaves no key or the whole of it: never a key
                        # with no counter. And where it left none, the key can be installed again.
                        self.assertIn(state.status, (store.NO_KEY, store.READY), (budget, debris))
                        if state.status == store.NO_KEY:
                            again = bytearray(after)
                            self.assertTrue(store.provision(again, key), (budget, debris))
                            self.assertEqual(store.read_state(again).counter, 0)
                    if state.status in (store.READY, store.USED_UP):
                        self.assertEqual(state.seckey, key)
                        self.assertGreaterEqual(state.counter, max(out, default=-1) + 1, (cut_in, budget, debris))
                        if before.status == store.READY:
                            self.assertGreaterEqual(state.counter, before.counter)
                    # Carry on to the end of the key's life from here.
                    while True:
                        c = store.reserve(after)
                        if c is None:
                            break
                        self.assertNotIn(c, out, (cut_in, budget, debris))
                        self.assertLessEqual(c, depth)
                        out.append(c)
                    self.assertEqual(out, sorted(out))
                    checked += 1
        self.assertGreater(checked, 1000)

    def test_a_cut_write_never_loses_more_than_one_signature(self):
        rng = random.Random(6)
        key = make_key(rng, 20)
        base = bytearray(256)
        store.provision(base, key)
        for _ in range(5):
            store.reserve(base)
        for budget in range(2 * store.SLOT_SIZE + 1):
            for debris in DEBRIS:
                nv = CutMemory(base, budget, debris)
                store.reserve(nv)
                self.assertIn(store.read_state(bytearray(nv.data)).counter, (5, 6), (budget, debris))


class RedProof(unittest.TestCase):
    """The checks must be able to fail."""

    def test_slots_written_in_turn_bring_a_used_counter_back(self):
        # The scheme this store does not use: one slot written per
        # signature, alternately. After three signatures the older slot
        # holds 2, a counter that has signed; spoil the newer and it is
        # the current counter again.
        rng = random.Random(8)
        key = make_key(rng, 6)
        nv = bytearray(256)
        nv[0:store.KEY_RECORD_SIZE] = store.key_record(key)
        for counter in (1, 2, 3):                              # signatures 0, 1, 2 given out
            at = store.SLOTS_AT[counter % 2]
            nv[at:at + store.SLOT_SIZE] = store.slot_record(key, counter)
        self.assertEqual(store.read_state(nv).counter, 3)
        nv[store.SLOTS_AT[1] + 9] ^= 0x10
        self.assertEqual(store.read_state(nv).counter, 2)      # signature 2 would be made twice
        # This store, the same damage:
        mine = bytearray(256)
        store.provision(mine, key)
        self.assertEqual([store.reserve(mine) for _ in range(3)], [0, 1, 2])
        mine[store.SLOTS_AT[1] + 9] ^= 0x10
        self.assertEqual(store.reserve(mine), 3)

    def test_writing_over_the_current_slot_is_noticed(self):
        rng = random.Random(7)
        key = make_key(rng, 6)
        base = bytearray(256)
        store.provision(base, key)
        handed_out = [store.reserve(base) for _ in range(3)]
        base[store.SLOTS_AT[1] + 9] ^= 0x10                    # one slot already unreadable
        state = store.read_state(base)
        record = store.slot_record(key, state.counter + 1)
        target = store.SLOTS_AT[1 - state.behind]              # the wrong one first: the only good copy
        lost = 0
        for budget in range(store.SLOT_SIZE):
            nv = CutMemory(base, budget, 0xFF)
            for i, b in enumerate(record):
                nv[target + i] = b
            after = store.read_state(bytearray(nv.data))
            if after.status != store.READY or after.counter <= max(handed_out):
                lost += 1
        self.assertGreater(lost, 0)


if __name__ == "__main__":
    unittest.main()
