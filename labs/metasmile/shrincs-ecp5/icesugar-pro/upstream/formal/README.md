# formal/: the counter store's property, proved on the circuit

`rtl/store.v` is checked here with SymbiYosys, unmodified. This file
says what the files are, what is proved and under which assumptions.

    formal/run.sh            # everything; non-zero unless all is as it should be
    formal/run.sh proof      # the proof alone: thirteen runs, three and a half minutes here

| File | What it is |
|---|---|
| `store_fv.sv` | the harness: the memory as the environment, the ghost state, the property, the invariants, the cover statements |
| `store.sby` | the runs |
| `mutants.py` | broken copies of the store, written to `build/formal/mutants/` |
| `run.sh` | runs it all and checks each outcome |

## The property

    wire handout = live && done && ok && g_res;
    if (handout) p_fresh: assert (!handed || counter > gmax);

`handout`: the store reports a reservation done and ok. `g_res` says the
command it is answering was a reservation (taken from the command pins
when the store accepted it). `handed` and `gmax` are ghost registers no
reset touches: whether a counter has been handed out, and the last one
(which the property makes the largest). So: every counter handed out is
strictly greater than every counter handed out before.

It is proved by induction, for runs of any length, with any number of
resets at any clock.

## The environment

The checker chooses every input of the harness anew at every clock. The
harness holds the memory: the key record (91 bytes) and the two slots
(17 bytes each), which is all the store's layout uses.

1. **Power-up.** The first clock is a reset. Before it every register of
   the store holds anything. The memory holds anything, and the ghost
   state holds any record of earlier handing out that satisfies the
   invariant `j2` below. `j2` is proved to hold at every clock, so a run
   that starts this way is also a run that starts after power was lost at
   any clock of an earlier run: a power loss need not leave the store's
   registers as they were, and the proof does not need it to.
2. **Reset** may come at any later clock as well, any number of times
   (the registers the store does not reset then keep their values).
3. **Reads.** A read is answered after any delay, or never. If it is
   answered without `nv_fail`, the byte is the one the memory holds.
4. **Writes.** At every clock at which the store holds a write request,
   the addressed byte may become anything; no other byte changes. This
   covers a write that works, one that stores the wrong thing and says
   nothing, one that reports failure, and one cut short by a reset.
5. **`nv_fail`** whenever the memory likes.
6. **Damage at rest.** While the store is idle, one whole slot may become
   anything, but only if nothing has happened to either slot since the
   last counter was handed out: no earlier damage and no write. (So
   between two counters handed out: one slot damaged at rest, or any
   number of reservations cut short, not both.)
7. **One key.** `cmd_provision` and `cmd_wipe` are never raised. The key
   record is modelled as constant, and the proof shows the store never
   asks for a write to it. `cmd_load` and `cmd_reserve` come at will.
8. Outputs on the power-up clock itself are not counted as handing out,
   and requests on it are not acted on by the memory.

Of these, 3, 4, 7 and 8 restrict the environment; what they leave out,
and what testing found there, is in `docs/limits.md`.

## How it is proved

No property of the CRC is used, only that a slot's validity is the same
function of the same bytes each time. The invariant that carries the
proof:

    wire j2 = !handed || (hi0 && hi1) || (hurt && (hi0 || hi1));

`hi0`: slot 0 holds a readable counter (its mark, the key's id, its
checksum) greater than `gmax`. `hurt`: a slot has been written to or
damaged since the last counter was handed out. Once a counter has been
handed out, both slots hold a readable counter above it, or something
has happened to a slot since and at least one does.

The rest is one invariant for each stretch of the store's sequencer
(`a_...` in the harness). The checksums are held in ghost registers, one
CRC step apart, so that no assertion needs more than one CRC step: with
the whole CRC in one expression no solver finished.

The proof is in thirteen runs, each proving one group of invariants by
induction (depth 1) and taking as given only groups proved by earlier
runs. A run leaves out the groups it does not need, which keeps the
checksum logic out of the runs that do not reason about it: all the
invariants in one run did not finish in ten minutes with any solver
tried.

The invariants speak of the store's own registers. `store.sby` makes
output ports of them as the module is read (yosys `expose`); the source
is not changed.

## The proof can fail

- `formal/run.sh broken-proof`: the proof on each broken store. For the
  five the property catches (the counter not advanced, no read-back, the
  smaller of the two counters taken, one slot written, the slot that is
  ahead written first), some layer must fail. This shows the proof does
  not go through; it is not a trace.
- `formal/run.sh broken-trace`: a bounded search from power-up, with any
  memory and nothing handed out before, for a trace on which a counter
  is handed out that is not greater than an earlier one. It is run on
  the broken stores for which it has been seen to finish (the list
  `TRACED` in `run.sh`). The search is narrowed (the memory answers at
  once, and so on: the `G_` defines), which makes it short; a trace
  found is still a trace of the full environment.
- `formal/run.sh covers`: a reservation refused for `nv_fail`; two
  reservations in a row; a reservation, damage to a slot at rest, then a
  good one. A fourth, a reset with a reservation's write in hand and
  then a good reservation (`cover_cut`, `cover_cut0` in `store.sby`), was
  not reached in the time given to it and is not in `run.sh`: that is a
  search that did not finish, not a result.

Three of the broken stores do not violate the property (one hands out
nothing, one hands out b+1, b+2, ..., one differs only before the first
counter is handed out), and `run.sh` only notes what the proof does on
them.

## What this does not cover

The I2C port (`rtl/nv_i2c.v`) and the FRAM itself; what `rtl/signer_ctl.v`
does with the counter; the signer; installing and wiping a key; a memory
that returns a byte it does not hold; damage to both slots between two
reservations; anyone who can write the memory. The property is that
counters only go up: it does not say that none is skipped, that the
first is the stored one, or that a reservation ever succeeds (the cover
statements show that it can).
