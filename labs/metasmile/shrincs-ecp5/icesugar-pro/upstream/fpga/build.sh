#!/usr/bin/env bash
# Build the signer for a board.
#
#   fpga/build.sh <board> [clock MHz] [seed]      defaults: 100 1
#
# <board> is a directory under fpga/ holding `interface.py` (the periphery)
# and `board.sh` (device, timing model, the memory behind the store, and
# the top-level wrapper).
#
# Needs EFINITY_HOME (Efinity 2025.2). Everything is written under
# build/<board>_f<MHz>.../; nothing here touches a board.
# SYN_MODE sets what synthesis optimises for: speed (the default) or area.
# CORES sets how many SHA-256 cores are in the pool: 1 (the default) to 8; one request
# stream feeds four, and more gain nothing as the design stands.
# BAUD sets the serial line's rate: 115200 (the default), or one the board's
# USB bridge makes exactly and the clock divides into, such as 2000000.
# PACKAGE names the package where a board's device comes in several (trion_t20:
# F256, the default, or Q144).
# TEST=1 builds an image that takes a seed from the host and can be wiped:
# for a bench, never for a key that matters.
# If EFX_BUILD_LOCK names a file, the build waits for a lock on it.
set -euo pipefail

BOARD=${1:?usage: build.sh <board> [MHz] [seed]}
MHZ=${2:-100}
SEED=${3:-1}
: "${EFINITY_HOME:?set EFINITY_HOME to the Efinity install}"

FPGA=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$FPGA/.." && pwd)
HERE="$FPGA/$BOARD"
[ -f "$HERE/board.sh" ] || { echo "no such board: $BOARD"; exit 1; }
BUILD="$ROOT/build/${BOARD}_f${MHZ}"
[ "$SEED" = 1 ] || BUILD="${BUILD}_s${SEED}"
[ -z "${I2C_HZ:-}" ] || BUILD="${BUILD}_i2c${I2C_HZ}"     # a board with an I2C memory: its bus clock
[ -z "${STORE:-}" ] || BUILD="${BUILD}_${STORE}"          # a board with a choice of memory behind the store
[ -z "${PACKAGE:-}" ] || BUILD="${BUILD}_${PACKAGE}"      # a device with a choice of package
CORES=${CORES:-1}
[ "$CORES" = 1 ] || BUILD="${BUILD}_c${CORES}"
BAUD=${BAUD:-115200}
[ "$BAUD" = 115200 ] || BUILD="${BUILD}_b${BAUD}"
SYN_MODE=${SYN_MODE:-speed}
[ "$SYN_MODE" = speed ] || BUILD="${BUILD}_${SYN_MODE}"
TEST=${TEST:-0}
[ "$TEST" = 0 ] || BUILD="${BUILD}_test"

# What the image says it was built from: the first sixteen digits of the
# commit, and whether the tree had changes not committed.
BUILD_HASH=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null | cut -c1-16)
BUILD_HASH=${BUILD_HASH:-0}
DIRTY=0
[ -z "$(git -C "$ROOT" status --porcelain 2>/dev/null)" ] || DIRTY=1

# The device, for a board's top level: signer_instance <bytes of non-volatile
# memory behind the store>. Gives the wires state, busy and nv_bad their drivers.
signer_instance() {
    cat <<V
    signer_card #(.CLK_HZ($CLK_HZ), .BAUD($BAUD), .CORES($CORES), .TEST($TEST), .BUILD_HASH(64'h$BUILD_HASH),
                  .DIRTY($DIRTY), .SUBSTRATE(8'd0), .FRAM_BYTES($1)) u_signer (
        .clk(clk), .rst(rst), .uart_rxd(uart_rxd), .uart_txd(uart_txd), .state_o(state), .busy_o(busy),
        .nv_req(nv_req), .nv_we(nv_we), .nv_addr(nv_addr), .nv_wdata(nv_wdata), .nv_ack(nv_ack),
        .nv_rdata(nv_rdata), .nv_fail(nv_fail), .nv_bad(nv_bad), .osc_en(osc_en), .osc_bit(osc_bit));
    // The bit the device's seed is made from: ring oscillators, the FPGA's own.
    wire osc_en, osc_bit;
    ro_bank u_osc (.clk(clk), .en(osc_en), .bit_o(osc_bit));
V
}

# Sets PROJECT, DEVICE, TIMING_MODEL, NV_FILES and defines write_top. It
# may set FAMILY (default Titanium), and define write_sdc for a board
# whose clock constraint the periphery tool does not write.
# shellcheck disable=SC1090,SC1091
source "$HERE/board.sh"
FAMILY=${FAMILY:-Titanium}
SDC="$BUILD/outflow/$PROJECT.pt.sdc"
if declare -F write_sdc > /dev/null; then SDC="$BUILD/$PROJECT.sdc"; fi

# The vendor's setup script is not written for strict mode (a pipe in it
# closes early), so it is sourced with strict mode off.
set +euo pipefail
# shellcheck disable=SC1091
source "$EFINITY_HOME/bin/setup.sh" >/dev/null
set -euo pipefail

# Always from nothing: the tools reuse stale work directories and stale
# periphery files without saying so.
rm -rf "$BUILD"
mkdir -p "$BUILD"
cd "$BUILD"

FILES=(
    "$BUILD/$PROJECT.v"
    "$ROOT/rtl/signer_card.v"
    "$ROOT/rtl/card_page.v"
    "$ROOT/rtl/rec_window.v"
    "$ROOT/rtl/signer_app.v"
    "$ROOT/rtl/rec_codec.v"
    "$ROOT/rtl/signer_ctl.v"
    "$ROOT/rtl/key_maker.v"
    "$ROOT/rtl/signer_page.v"
    "$ROOT/rtl/seed_source.v"
    "$FPGA/common/ro_bank.v"
    "$ROOT/rtl/axi/axil_decoder.v"
    "$ROOT"/rtl/regio/regio_*.v
    "$ROOT/rtl/store.v"
    "$ROOT/rtl/key_mem.v"
    "$ROOT/rtl/signer.v"
    "$ROOT/rtl/control.v"
    "$ROOT/rtl/key_port.v"
    "$ROOT/rtl/msg_hash.v"
    "$ROOT/rtl/sf_words.v"
    "$ROOT/rtl/chains.v"
    "$ROOT/rtl/tree.v"
    "$ROOT/rtl/spine.v"
    "$ROOT/rtl/signature.v"
    "$ROOT/rtl/hash_engine.v"
    "$ROOT/rtl/msg_former.v"
    "$ROOT/rtl/req_sender.v"
    "$ROOT/rtl/words_out.v"
    "$ROOT/rtl/sha_pool.v"
    "$ROOT/rtl/sha_core.v"
    "$ROOT"/rtl/axi/axis_*.v
    "$ROOT/rtl/byte_ram.v"
    "$ROOT/rtl/node_ram.v"
    "${NV_FILES[@]}"
)

{
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo "<efx:project name=\"$PROJECT\" description=\"\" sw_version=\"2025.2.288\" xmlns:efx=\"http://www.efinixinc.com/enf_proj\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xsi:schemaLocation=\"http://www.efinixinc.com/enf_proj enf_proj.xsd\">"
    echo '  <efx:device_info>'
    echo "    <efx:family name=\"$FAMILY\"/>"
    echo "    <efx:device name=\"$DEVICE\"/>"
    echo "    <efx:timing_model name=\"$TIMING_MODEL\"/>"
    echo '  </efx:device_info>'
    echo '  <efx:design_info def_veri_version="verilog_2k" def_vhdl_version="vhdl_2008" unified_flow="false">'
    echo "    <efx:top_module name=\"$PROJECT\"/>"
    for f in "${FILES[@]}"; do
        echo "    <efx:design_file name=\"$f\" version=\"default\" library=\"default\"/>"
    done
    echo '    <efx:top_vhdl_arch name=""/>'
    echo '  </efx:design_info>'
    echo '  <efx:constraint_info>'
    echo "    <efx:sdc_file name=\"$SDC\"/>"
    echo '    <efx:inter_file name=""/>'
    echo '  </efx:constraint_info>'
    echo '  <efx:sim_info/>'
    echo '  <efx:misc_info/>'
    echo '  <efx:ip_info/>'
    echo '  <efx:synthesis tool_name="efx_map">'
    echo '    <efx:param name="work_dir" value="work_syn" value_type="e_string"/>'
    echo '    <efx:param name="write_efx_verilog" value="on" value_type="e_bool"/>'
    echo "    <efx:param name=\"mode\" value=\"$SYN_MODE\" value_type=\"e_option\"/>"
    echo "    <efx:param name=\"include\" value=\"$ROOT/rtl\" value_type=\"e_string\"/>"
    echo '    <efx:param name="retiming" value="0" value_type="e_option"/>'
    echo '  </efx:synthesis>'
    echo '  <efx:place_and_route tool_name="efx_pnr">'
    echo '    <efx:param name="work_dir" value="work_pnr" value_type="e_string"/>'
    echo '    <efx:param name="verbose" value="off" value_type="e_bool"/>'
    echo "    <efx:param name=\"seed\" value=\"$SEED\" value_type=\"e_integer\"/>"
    echo '    <efx:param name="print_critical_path" value="10" value_type="e_integer"/>'
    echo '  </efx:place_and_route>'
    echo '  <efx:bitstream_generation tool_name="efx_pgm">'
    echo '    <efx:param name="mode" value="active" value_type="e_option"/>'
    echo '    <efx:param name="width" value="1" value_type="e_option"/>'
    echo '    <efx:param name="generate_bit" value="on" value_type="e_bool"/>'
    echo '    <efx:param name="generate_hex" value="on" value_type="e_bool"/>'
    echo '  </efx:bitstream_generation>'
    echo '</efx:project>'
} > "$PROJECT.xml"

# Periphery. Its design check reports errors without failing, so read the log.
"$EFINITY_HOME/bin/python3" "$HERE/interface.py" "$BUILD" "$MHZ" > interface.log 2>&1 \
    || { tail -20 interface.log; echo "FAIL: interface.py"; exit 1; }
if grep -q "SeverityType.error" interface.log; then
    grep "SeverityType.error" interface.log
    echo "FAIL: periphery design check"
    exit 1
fi
CLK_HZ=$(awk '$1 == "CLK_HZ" {print $2}' interface.log)
[ -n "$CLK_HZ" ] || { echo "FAIL: no clock frequency from interface.py"; exit 1; }
grep "^PLL:" interface.log

write_top > "$PROJECT.v"
if declare -F write_sdc > /dev/null; then write_sdc > "$SDC"; fi

echo "building for $BOARD ($DEVICE, $TIMING_MODEL): clock $CLK_HZ Hz, seed $SEED, in $BUILD"
echo "source $BUILD_HASH$([ "$DIRTY" = 0 ] || echo " with changes not committed")$([ "$TEST" = 0 ] || echo "; a TEST image")"
touch build_started
run() { efx_run "$PROJECT.xml" --prj --flow compile > build.log 2>&1 || true; }
if [ -n "${EFX_BUILD_LOCK:-}" ]; then
    exec 9>>"$EFX_BUILD_LOCK"
    flock 9
    run
    flock -u 9
else
    run
fi

# The runner exits 0 even when a stage fails: the gates decide.
export EXPECT_RINGS=8     # (ro_bank.v's RINGS)
"$FPGA/gates.sh" "$BUILD" "$PROJECT" "$CLK_HZ"
echo "bitstream: $BUILD/outflow/$PROJECT.bit"
