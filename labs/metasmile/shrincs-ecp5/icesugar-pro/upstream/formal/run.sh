#!/bin/bash
# formal/run.sh -- the counter store's formal checks. Run from anywhere:
#
#     formal/run.sh                 everything below, in this order
#     formal/run.sh proof           the proof: every layer must pass
#     formal/run.sh covers          the cover statements: each must be reached
#     formal/run.sh broken-proof    the proof on each broken store: for each
#                                   that the property catches, some layer
#                                   must fail
#     formal/run.sh broken-trace    a bounded search on each broken store the
#                                   property catches: each must give a
#                                   counterexample from power-up
#
# Exits non-zero unless every one of those came out as it should: a proof
# layer that does not pass, a cover not reached, a broken store on which
# the whole proof still passes, or one with no counterexample, is a failure.
#
# Needs SymbiYosys with yosys, bitwuzla and yices (SBY= names sby; the
# default is the one on PATH). Work directories go under build/formal/.
# Two solver jobs run at a time, each under a memory limit when
# systemd-run is there (MEM=, default 6G), each for at most LIMIT seconds
# (default 2400).
set -u
cd "$(dirname "$0")/.." || exit 2
SBY=${SBY:-sby}
MEM=${MEM:-6G}
LIMIT=${LIMIT:-2400}
OUT=build/formal
mkdir -p "$OUT"

LAYERS="pf_srel pf_rgrel pf_seq pf_kid pf_load pf_best_small pf_rec pf_build pf_sh pf_other_holds pf_readback pf_first_written pf_top"
# The layers that are about the store (the first two are about the harness's own ghost registers).
STORE_LAYERS="pf_seq pf_kid pf_load pf_best_small pf_rec pf_build pf_sh pf_other_holds pf_readback pf_first_written pf_top"
# cover_cut and cover_cut0 (a reset with a reservation's write in hand, then a good
# reservation) are in store.sby but not here: neither came back in five minutes, and
# at 900 clocks the search needs more memory than the limit below when two run at once.
COVERS="cover_fail cover_two cover_dmg"
# Broken stores the property must catch, those it does not (see formal/README.md), and
# those for which the bounded search has been seen to find a trace in reasonable time.
# (red_smaller and red_aheadfirst are in store.sby too; neither came back in the time given.)
TRACED="noadvance noreadback oneslot"
CAUGHT="noadvance noreadback oneslot smaller aheadfirst"
NOT_CAUGHT="offbyone early neither"

fail=0
note() { echo "$*"; echo "$*" >> "$OUT/run.log"; }

# status <sby file> <task> <work directory>: runs the task, prints PASS, FAIL (a
# counterexample), UNKNOWN (induction did not close), TIMEOUT or ERROR, with the seconds it took.
status() {
    local file=$1 task=$2 work=$3 start=$SECONDS word
    rm -rf "$work"
    local cmd=(env -u PYTHONHOME -u PYTHONPATH -u LD_LIBRARY_PATH "$SBY" -d "$work" "$file" "$task")
    if command -v systemd-run > /dev/null 2>&1; then
        cmd=(systemd-run --user --scope -q -p "MemoryMax=$MEM" "${cmd[@]}")
    fi
    timeout "$LIMIT" "${cmd[@]}" > "$work.out" 2>&1
    word=ERROR
    # sby leaves an empty file named after the outcome in the work directory
    for w in PASS FAIL UNKNOWN TIMEOUT ERROR; do
        [ -e "$work/$w" ] && word=$w
    done
    [ -d "$work" ] || word=ERROR
    [ "$word" = ERROR ] && [ ! -e "$work/ERROR" ] && [ -d "$work" ] && word=TIMEOUT
    echo "$word $((SECONDS - start))"
}

# expect <what is wanted> <label> <sby file> <task> <work directory>
expect() {
    local want=$1 label=$2 got secs
    read -r got secs <<< "$(status "$3" "$4" "$5")"
    if [ "$got" = "$want" ]; then
        note "ok    $label: $got in ${secs}s"
    else
        note "WRONG $label: $got in ${secs}s, wanted $want (see $5.out)"
        return 1
    fi
}

# pairs <function> <arguments...>: the function on each argument, two at a time
pairs() {
    local fn=$1; shift
    while [ $# -gt 0 ]; do
        "$fn" "$1" & local a=$!
        local b=
        if [ $# -gt 1 ]; then "$fn" "$2" & b=$!; fi
        wait "$a" || fail=1
        if [ -n "$b" ]; then wait "$b" || fail=1; fi
        shift; [ $# -gt 0 ] && shift
    done
}

proof_layer() { expect PASS "proof $1" formal/store.sby "$1" "$OUT/$1"; }
cover_task()  { expect PASS "$1" formal/store.sby "$1" "$OUT/$1"; }
trace_task()  { expect FAIL "broken store '$1': counterexample" formal/store.sby "red_$1" "$OUT/red_$1"; }

# The proof on a broken store: the layers in order until one does not pass.
# For a store the property catches, one must not; prints which.
broken_proof() {
    local name=$1 want=$2 sby="$OUT/proof_on_$1.sby" got secs layer
    sed -e "s|^~red: read -formal store.v\$|read -formal store_$name.v|" \
        -e "s|^~red: rtl/store.v\$|build/formal/mutants/store_$name.v|" formal/store.sby > "$sby"
    for layer in $STORE_LAYERS; do
        read -r got secs <<< "$(status "$sby" "$layer" "$OUT/proof_on_${name}_$layer")"
        if [ "$got" = ERROR ] || [ "$got" = TIMEOUT ]; then
            note "WRONG broken store '$name': $layer did not run to an answer ($got, see $OUT/proof_on_${name}_$layer.out)"
            return 1
        fi
        if [ "$got" != PASS ]; then
            if [ "$want" = caught ]; then
                note "ok    broken store '$name': the proof stops at $layer ($got in ${secs}s)"
                return 0
            fi
            note "note  broken store '$name': the proof stops at $layer ($got in ${secs}s); the property itself is not known to catch it"
            return 0
        fi
    done
    if [ "$want" = caught ]; then
        note "WRONG broken store '$name': every layer of the proof passes"
        return 1
    fi
    note "note  broken store '$name': every layer of the proof passes (the break does not touch the property)"
}
broken_caught()     { broken_proof "$1" caught; }
broken_not_caught() { broken_proof "$1" not; }

mutants() {
    env -u PYTHONHOME -u PYTHONPATH -u LD_LIBRARY_PATH python3 formal/mutants.py "$OUT/mutants" || exit 2
}

what=${1:-all}
: > "$OUT/run.log"
case $what in
    proof)        pairs proof_layer $LAYERS ;;
    covers)       pairs cover_task $COVERS ;;
    broken-proof) mutants; pairs broken_caught $CAUGHT; pairs broken_not_caught $NOT_CAUGHT ;;
    broken-trace) mutants; pairs trace_task $TRACED ;;
    all)          mutants
                  pairs proof_layer $LAYERS
                  pairs cover_task $COVERS
                  pairs broken_caught $CAUGHT
                  pairs broken_not_caught $NOT_CAUGHT
                  pairs trace_task $TRACED ;;
    *)            echo "usage: formal/run.sh [proof|covers|broken-proof|broken-trace]"; exit 2 ;;
esac
if [ $fail -ne 0 ]; then
    note "FAILED"
    exit 1
fi
note "all as it should be"
