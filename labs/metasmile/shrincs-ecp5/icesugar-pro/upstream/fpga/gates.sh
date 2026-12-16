#!/usr/bin/env bash
# Decide whether a finished build may be trusted. The vendor's runner
# exits 0 even when a stage fails, and a failed stage leaves the previous
# run's reports in place, so nothing here relies on exit codes.
#
#   fpga/gates.sh <build dir> <project name> [clock Hz]
#
# The build dir must hold `build_started` (touched just before the run),
# `build.log` and `outflow/`. Exits non-zero, saying why, if any gate fails.
# [clock Hz] is the clock the build asked for; given, the timing report
# must be for that clock. Without it that one comparison is not made, and
# the output says so. EXPECT_RINGS, if set, is how many ring oscillators
# the design was written with (gate 6).
#
# Written without `grep | head`: in strict mode a pipe closed early turns
# a gate with many hits into a gate that passes.
set -euo pipefail

BUILD=${1:?usage: gates.sh <build dir> <project name> [clock Hz]}
PROJECT=${2:?usage: gates.sh <build dir> <project name> [clock Hz]}
WANT_HZ=${3:-}
cd "$BUILD"
fail=0
shopt -s nullglob
LOGS=(build.log outflow/*.log)

hits() {    # hits <pattern> <files...>: matching lines, or nothing
    grep -h -n -E "$@" 2>/dev/null || true
}
first() { printf '%s\n' "$1" | sed -n '1,5p'; }
number() { [[ $1 =~ ^-?[0-9]+(\.[0-9]+)?$ ]]; }     # a plain decimal: not N/A, nan, empty
negative() { awk -v s="$1" 'BEGIN {exit !(s < 0)}'; }

# 1. A build log, a bitstream, a timing report and a resource report from
#    this run. The log is where gates 2 and 4 look: without it they would
#    find nothing and pass.
for f in build.log "outflow/$PROJECT.bit" "outflow/$PROJECT.timing.rpt" "outflow/$PROJECT.map.rpt"; do
    if [ ! -f "$f" ] || [ ! "$f" -nt build_started ]; then
        echo "FAIL: $f is missing or older than this build"; fail=1
    fi
done

# 2. Nets silently re-wired to ground or left without a driver.
h=$(hits "EFX-0201|VDB-1002" "${LOGS[@]}")
if [ -n "$h" ]; then first "$h"; echo "FAIL: a net was re-wired to ground or has no driver"; fail=1; fi

# 3. Memory write enables tied off. A memory primitive has two write
#    enables; in its narrow modes (10 bits and under) only the first is
#    used, and the tool ties the second off and says so: to 0, or to 1
#    when it has made the enables active-low. That is harmless only if
#    the memory is a narrow one and its first enable is driven by a real
#    net, and both are checked in the synthesised netlist. Anything else
#    (the first enable tied, a wide memory with half its width tied, or
#    a memory the netlist does not show to be writable) is a failure.
#    (With no report at all the pattern below names no file; grep must then
#    read nothing, not wait on standard input.)
h=$(grep -h -i "tied off" outflow/*.map.rpt 2>/dev/null </dev/null || true)
if [ -n "$h" ]; then
    narrow=0
    while IFS= read -r line; do
        name=$(printf '%s\n' "$line" | sed -n -E "s/^Memory instance '([^']*)' WE\[1\] tied off to [01]\.\$/\1/p")
        value=$(printf '%s\n' "$line" | sed -n -E "s/^Memory instance '[^']*' WE\[1\] tied off to ([01])\.\$/\1/p")
        if [ -z "$name" ]; then
            echo "FAIL: memory write enable tied off: $line"; fail=1
            continue
        fi
        # The netlist sometimes wraps inside the connection, after the first
        # term. Then the following lines are joined on (leading blanks
        # dropped) up to the closing "})" before the connection is judged.
        # One that never closes yields nothing, which fails below.
        we=$(awk -v inst="EFX_RAM10 \\$name " '
                index($0, inst) {f = 1}
                f && (i = index($0, ".WE({")) {
                    s = substr($0, i + 5)
                    while (!index(s, "})")) {
                        if ((getline more) <= 0) exit
                        sub(/^[ \t]+/, "", more)
                        s = s more
                    }
                    sub(/\}\).*/, "", s); print s; exit
                }
             ' "outflow/$PROJECT.map.v" 2>/dev/null || true)
        # How wide the memory is written: the instance says, before its end.
        width=$(awk -v inst="EFX_RAM10 \\$name " '
                index($0, inst) {f = 1}
                f && match($0, /WRITE_WIDTH=[0-9]+/) {print substr($0, RSTART + 12, RLENGTH - 12); exit}
                f && /;[ \t]*$/ {exit}
             ' "outflow/$PROJECT.map.v" 2>/dev/null || true)
        case "$we" in
            "1'b$value, "\\*) first=net ;;
            *) first= ;;
        esac
        if [ -z "$first" ]; then
            echo "FAIL: memory $name has a write enable tied off to $value and its connection is '$we'"; fail=1
        elif ! [[ $width =~ ^[0-9]+$ ]] || [ "$width" -gt 10 ]; then
            echo "FAIL: memory $name has a write enable tied off and is written ${width:-an unknown number of} bits wide"; fail=1
        else
            narrow=$((narrow + 1))
        fi
    done <<< "$h"
    [ "$narrow" = 0 ] || echo "$narrow narrow memories use one write enable; each is driven by a real net"
fi

# 4. Constraints that did not apply. The warning names a file and line, not
#    a clock. The PLL's feedback output is constrained but drives nothing,
#    so that one line is expected to find no pin; anything else fails.
h=$(hits "No pins matched|No valid pin|not a valid startpoint|Failed to run get_pins" "${LOGS[@]}")
if [ -n "$h" ]; then
    while IFS= read -r line; do
        ref=$(printf '%s\n' "$line" | sed -n -E 's/.*\[SDC ([^]]*)\].*/\1/p')
        if [ -z "$ref" ]; then
            echo "FAIL: constraint warning with no file and line: $line"; fail=1
            continue
        fi
        src=$(sed -n "${ref##*:}p" "${ref%:*}" 2>/dev/null || true)
        case "$src" in
            *clk_fb*) ;;
            *) echo "FAIL: constraint did not apply: $ref: $src"; fail=1 ;;
        esac
    done <<< "$h"
fi

# 5. Timing: the clock that was asked for, met for setup and hold on every
#    clock relationship the report lists. A figure that is not a number
#    (N/A, nan) is a failure, not a pass.
T="outflow/$PROJECT.timing.rpt"
rows() {    # rows <table title>: "launch capture slack" for each row of that table
    awk -v title="$1" '
        index($0, title) {f = 1; next}
        f && /Launch Clock/ {next}
        f && NF >= 4 {n++; print $1, $2, $4; next}
        f && n {exit}' "$T"
}
worst=""
check_slacks() {    # check_slacks <setup|hold> <table title>; leaves the smallest slack in $worst
    local table launch capture slack own=0
    worst=""
    table=$(rows "$2")
    if [ -n "$table" ]; then
        while read -r launch capture slack; do
            if [ "$launch $capture" = "clk clk" ]; then own=1; fi
            if ! number "$slack"; then
                echo "FAIL: $1 slack from $launch to $capture reads '$slack', which is not a number"; fail=1
                continue
            fi
            if negative "$slack"; then
                echo "FAIL: $1 timing not met from $launch to $capture ($slack ns)"; fail=1
            fi
            if [ -z "$worst" ] || awk -v a="$slack" -v b="$worst" 'BEGIN {exit !(a < b)}'; then worst=$slack; fi
        done <<< "$table"
    fi
    if [ "$own" = 0 ]; then echo "FAIL: timing report has no $1 figure for clk"; fail=1; fi
}
if [ -f "$T" ]; then
    period=$(awk '/User target constrained clocks/ {f = 1; next} f && $1 == "clk" {print $2; exit}' "$T")
    mhz=$(awk '/User target constrained clocks/ {f = 1; next} f && $1 == "clk" {print $3; exit}' "$T")
    limit=$(awk '/Maximum possible analyzed clocks frequency/ {f = 1; next} f && $1 == "clk" {print $3 " MHz"; exit}' "$T")
    check_slacks setup "Setup (Max) Clock Relationship"; setup=$worst
    check_slacks hold "Hold (Min) Clock Relationship"; hold=$worst
    echo "clock target $period ns ($mhz MHz), limit for this placement $limit, setup slack $setup ns, hold slack $hold ns"
    if ! number "$period" || negative "$period" || [ "$period" = 0 ]; then
        echo "FAIL: timing report has no target period for clk"; fail=1
    elif [ -z "$WANT_HZ" ]; then
        echo "clock target not compared with the build's request: no clock given to gates.sh"
    elif ! [[ $WANT_HZ =~ ^[1-9][0-9]*$ ]]; then
        echo "FAIL: requested clock '$WANT_HZ' is not a whole number of Hz"; fail=1
    elif awk -v p="$period" -v hz="$WANT_HZ" 'BEGIN {d = p - 1e9 / hz; if (d < 0) d = -d; exit !(d > 0.001)}'; then
        # The report gives the period to 0.001 ns.
        echo "FAIL: timing was analysed for a $period ns clock ($mhz MHz); the build asked for $WANT_HZ Hz"; fail=1
    fi
fi

# 6. Ring oscillators, in a design that has them (EXPECT_RINGS says how many;
#    ring g has 3 + 2g stages: fpga/common/ro_bank.v). Every ring and every
#    stage must be in the synthesised netlist. Synthesis folds a ring that it
#    is free to change into one look-up table, and merges rings that are
#    alike, whose XOR is then nothing: a seed source weaker than it reads, or
#    none at all.
if [ -n "${EXPECT_RINGS:-}" ]; then
    N="outflow/$PROJECT.map.v"
    if ! [[ $EXPECT_RINGS =~ ^[1-9][0-9]*$ ]]; then
        echo "FAIL: EXPECT_RINGS is '$EXPECT_RINGS', not a number of rings"; fail=1
    elif [ ! -f "$N" ]; then
        echo "FAIL: no synthesised netlist to find the ring oscillators in"; fail=1
    else
        wrong=$(awk -v want="$EXPECT_RINGS" '
            match($0, /u_osc\/g_ring\[[0-9]+\]\.u_ring\/(u_gate|g_inv\[[0-9]+\]\.u_inv) +\(/) {
                s = substr($0, RSTART, RLENGTH); sub(/^u_osc\/g_ring\[/, "", s); sub(/\].*/, "", s)
                n[s + 0]++; if (s + 0 >= want) extra = 1
            }
            END {
                for (g = 0; g < want; g++)
                    if (n[g] + 0 != 3 + 2 * g) printf "ring %d has %d of its %d stages; ", g, n[g], 3 + 2 * g
                if (extra) printf "a ring that was not written; "
            }' "$N" </dev/null || echo "the netlist could not be read")
        if [ -n "$wrong" ]; then
            echo "FAIL: the netlist does not have the $EXPECT_RINGS ring oscillators as written: $wrong"; fail=1
        else
            echo "$EXPECT_RINGS ring oscillators, every stage of each: as written"
        fi
    fi
fi

# 7. For the record: cells for the whole design, the hash engine and one of its cores.
R="outflow/$PROJECT-hierarchical_stats.rpt"
if [ -f "$R" ]; then
    awk -v top="+$PROJECT " 'index($0, top) || (/u_engine +\|/ && !c++) \
        || (/g_core\[0\]\.u_core +\|/ && !b++) {print substr($0, 1, 66)}' "$R"
fi

if [ "$fail" != 0 ]; then echo "GATES: FAIL"; exit 1; fi
echo "GATES: pass"
