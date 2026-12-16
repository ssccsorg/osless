"""
Checks the build gates (`fpga/gates.sh`) against made-up build
directories: a clean one must pass, and each way a build can be bad must
fail. No FPGA tools are needed.
"""
import os
import subprocess
import tempfile
import time
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GATES = os.path.join(ROOT, "fpga", "gates.sh")
P = "proj"

TIMING = """---------- 1. Clock Frequency Summary (begin) ----------

User target constrained clocks
 Clock Name  Period (ns)  Frequency (MHz)   Waveform      Targets
    clk         4.800         208.333     {0.000 2.400}    {clk}

Maximum possible analyzed clocks frequency
 Clock Name  Period (ns)  Frequency (MHz)     Edge
    clk         3.911        255.689         (R-R)

---------- 2. Clock Relationship Summary (begin) ----------

Setup (Max) Clock Relationship
  Launch Clock    Capture Clock   Constraint (ns)     Slack (ns)          Edge
      clk              clk             4.800            SETUP            (R-R)

Hold (Min) Clock Relationship
  Launch Clock    Capture Clock   Constraint (ns)     Slack (ns)          Edge
      clk              clk             0.000            HOLD            (R-R)
"""


# Memories as the synthesised netlist shows them: a wide one with both
# write enables driven, a narrow one with only the first driven, one
# with neither; a narrow one whose enables are active-low, the unused one
# tied to 1; a wide one with half its width tied; and a narrow one whose
# instance does not say how wide it is.
NETLIST = r"""
    EFX_RAM10 \u/wide/mem__D$1  (.WCLK(clk), .WE({\u/wide/we , \u/wide/we }), .RCLK(clk));
    EFX_RAM10 \u/narrow/mem__D$2  (.WCLK(clk),
        .WE({1'b0, \u/narrow/we }), .RCLK(clk)) /* verific READ_WIDTH=8, WRITE_WIDTH=8 */ ;
    EFX_RAM10 \u/dead/mem__D$3  (.WCLK(clk), .WE({2'b00}), .RCLK(clk));
    EFX_RAM10 \u/inverted/mem__D$7  (.WCLK(clk), .WE({1'b1, \u/inverted/nwe }), .RCLK(clk)) /* verific READ_WIDTH=1, WRITE_WIDTH=1, WE_POLARITY=2'b00 */ ;
    EFX_RAM10 \u/widetied/mem__D$8  (.WCLK(clk), .WE({1'b1, \u/widetied/we }), .RCLK(clk)) /* verific READ_WIDTH=16, WRITE_WIDTH=16 */ ;
    EFX_RAM10 \u/nowidth/mem__D$10  (.WCLK(clk), .WE({1'b0, \u/nowidth/we }), .RCLK(clk));
"""
# The vendor's netlist sometimes wraps inside the connection, after the
# first term (the line ends "1'b0, " with its blank). Two more narrow
# memories written that way: one whose first enable is a real net, and one
# with both enables tied.
NETLIST += ("    EFX_RAM10 \\u/wrapped/mem__D$4  (.WCLK(clk), .RCLK(clk), .WCLKE(1'b1), \n"
            "            .RE(1'b1), .RST(1'b0), .WADDREN(1'b1), .RADDREN(1'b1), .WE({1'b0, \n"
            "            \\u/wrapped/we [0]}), .WDATA({\\u/wrapped/d [3:0]}), .WADDR({\\u/wrapped/a }), \n"
            "            .RADDR({\\u/wrapped/ra }), .RDATA({\\u/wrapped/q [3:0]})) /* verific WRITE_WIDTH=4 */ ;\n"
            "    EFX_RAM10 \\u/wrapdead/mem__D$5  (.WCLK(clk), .RCLK(clk), .WCLKE(1'b1), \n"
            "            .RE(1'b1), .RST(1'b0), .WADDREN(1'b1), .RADDREN(1'b1), .WE({1'b0, \n"
            "            1'b0}), .WDATA({\\u/wrapdead/d [3:0]}), .WADDR({\\u/wrapdead/a }), \n"
            "            .RADDR({\\u/wrapdead/ra }), .RDATA({\\u/wrapdead/q [3:0]})) /* verific WRITE_WIDTH=4 */ ;\n"
            "    EFX_RAM10 \\u/unclosed/mem__D$6  (.WCLK(clk), .RCLK(clk), .WE({1'b0, \n")


WAIT_S = 20                          # far longer than the gate takes
HZ = "208333333"                     # what the build asked for; 4.800 ns in the report
SETUP_ROW = "      clk              clk             4.800            SETUP            (R-R)\n"
HOLD_ROW = "      clk              clk             0.000            HOLD            (R-R)\n"
assert SETUP_ROW in TIMING and HOLD_ROW in TIMING


def edit(path, old, new):
    with open(path) as fh:
        text = fh.read()
    assert text.count(old) == 1, (path, old)
    with open(path, "w") as fh:
        fh.write(text.replace(old, new))


def append(path, text):
    with open(path, "a") as fh:
        fh.write(text)


def age(path):
    """Make a file older than the build's start mark (which is an hour old)."""
    old = time.time() - 7200
    os.utime(path, (old, old))


def make(d, setup="0.889", hold="0.072"):
    """A clean build directory. Returns its outflow/."""
    out = os.path.join(d, "outflow")
    os.makedirs(out)
    files = {
        "build_started": "",
        "build.log": "all stages ran\n",
        f"outflow/{P}.pt.sdc": "create_clock -period 4.800 -name clk [get_ports {clk}]\n"
                               "create_clock -period 10.000 -name clk_fb [get_ports {clk_fb}]\n",
        # The unused feedback clock finding no pin is expected, every build.
        f"outflow/{P}.log": f"WARNING  : [SDC {out}/{P}.pt.sdc:2] No valid pin(s) found for clock\n" * 3,
        f"outflow/{P}.timing.rpt": TIMING.replace("SETUP", setup).replace("HOLD", hold),
        f"outflow/{P}.map.rpt": "EFX_LUT4        : 2620\n",
        f"outflow/{P}.map.v": NETLIST,
        f"outflow/{P}.bit": "bits",
    }
    for name, text in files.items():
        with open(os.path.join(d, name), "w") as fh:
            fh.write(text)
    old = time.time() - 3600
    os.utime(os.path.join(d, "build_started"), (old, old))
    return out


def run_gate(d, hz=HZ, gates=None):
    """Run the gate script (`GATES` unless another is named) on a build directory."""
    args = [gates or GATES, d, P] + ([hz] if hz is not None else [])
    done = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                          stdin=subprocess.DEVNULL, timeout=60)
    return done.returncode, done.stdout


def bad_builds():
    """Every way a build can be bad that the gates must catch:
    {why: (how to break a clean build directory, arguments for `make`,
    the clock handed to the gate)}."""
    log, rpt, tim = f"{P}.log", f"{P}.map.rpt", f"{P}.timing.rpt"
    a = append
    bad = {}

    def case(why, break_it=lambda d, o: None, hz=HZ, **kw):
        assert why not in bad, why
        bad[why] = (break_it, kw, hz)

    case("many nets re-wired to ground", lambda d, o: a(
        f"{o}/{log}", "".join(f"WARNING: [EFX-0201] Re-wiring to GND net n{i}\n" for i in range(40))))
    case("one net with no driver", lambda d, o: a(f"{d}/build.log", "VDB-1002 no driver for x\n"))
    case("many write enables tied off", lambda d, o: a(
        f"{o}/{rpt}", "".join(f"WE[{i}] tied off to 0\n" for i in range(12))))
    case("first write enable tied off", lambda d, o: a(
        f"{o}/{rpt}", "Memory instance 'u/narrow/mem__D$2' WE[0] tied off to 0.\n"))
    case("second enable tied off on a memory with no live enable", lambda d, o: a(
        f"{o}/{rpt}", "Memory instance 'u/dead/mem__D$3' WE[1] tied off to 0.\n"))
    case("second enable tied off on a memory the netlist does not have", lambda d, o: a(
        f"{o}/{rpt}", "Memory instance 'u/missing/mem__D$9' WE[1] tied off to 0.\n"))
    case("second enable tied off, connection wrapped, and the first is tied too", lambda d, o: a(
        f"{o}/{rpt}", "Memory instance 'u/wrapdead/mem__D$5' WE[1] tied off to 0.\n"))
    case("second enable tied off and the connection never closes", lambda d, o: a(
        f"{o}/{rpt}", "Memory instance 'u/unclosed/mem__D$6' WE[1] tied off to 0.\n"))
    case("second enable tied off on a wide memory", lambda d, o: a(
        f"{o}/{rpt}", "Memory instance 'u/widetied/mem__D$8' WE[1] tied off to 1.\n"))
    case("second enable tied off on a memory whose width the netlist does not give", lambda d, o: a(
        f"{o}/{rpt}", "Memory instance 'u/nowidth/mem__D$10' WE[1] tied off to 0.\n"))
    case("second enable reported tied to 1 where the netlist ties it to 0", lambda d, o: a(
        f"{o}/{rpt}", "Memory instance 'u/narrow/mem__D$2' WE[1] tied off to 1.\n"))
    case("the design clock's constraint finds no pin", lambda d, o: a(
        f"{o}/{log}", f"WARNING  : [SDC {o}/{P}.pt.sdc:1] No valid pin(s) found for clock\n"))
    case("the design clock's constraint matches no pins", lambda d, o: a(
        f"{o}/{log}", f"WARNING  : [SDC {o}/{P}.pt.sdc:1] No pins matched 'clk'\n"))
    case("the design clock's constraint is not a valid startpoint", lambda d, o: a(
        f"{o}/{log}", f"WARNING  : [SDC {o}/{P}.pt.sdc:1] 'clk' is not a valid startpoint\n"))
    case("constraint warning with no file and line", lambda d, o: a(
        f"{o}/{log}", "WARNING: No valid pin(s) found for something\n"))
    case("constraint dropped by get_pins", lambda d, o: a(
        f"{o}/{log}", f"ERROR: [SDC {o}/{P}.pt.sdc:1] Failed to run get_pins\n"))
    case("setup not met", setup="-0.120")
    case("hold not met", hold="-0.010")
    case("outputs older than the build", lambda d, o: os.utime(
        f"{d}/build_started", (time.time() + 60, time.time() + 60)))
    case("no bitstream", lambda d, o: os.remove(f"{o}/{P}.bit"))
    case("empty timing report", lambda d, o: open(f"{o}/{tim}", "w").close())
    case("no timing report", lambda d, o: os.remove(f"{o}/{tim}"))

    # A run that died early leaves no log, or the last run's.
    case("no build log", lambda d, o: os.remove(f"{d}/build.log"))
    case("build log older than the build", lambda d, o: age(f"{d}/build.log"))
    # A failed stage leaves the previous run's report in place.
    case("timing report older than the build", lambda d, o: age(f"{o}/{tim}"))
    case("resource report older than the build", lambda d, o: age(f"{o}/{rpt}"))
    case("no resource report", lambda d, o: os.remove(f"{o}/{rpt}"))

    # A slack that is not a number is not a slack that is met.
    for what in ("N/A", "nan", "-", ""):
        case(f"setup slack reads '{what}'", setup=what)
        case(f"hold slack reads '{what}'", hold=what)
    case("no hold figures at all", lambda d, o: edit(
        f"{o}/{tim}", "Hold (Min) Clock Relationship\n", "Hold figures were not produced\n"))
    case("no setup figure for the design clock", lambda d, o: edit(
        f"{o}/{tim}", SETUP_ROW.replace("SETUP", "0.889"),
        SETUP_ROW.replace("SETUP", "0.889").replace("clk  ", "other", 1)))

    # Every relationship in the report counts, not the first row only.
    second = SETUP_ROW.replace("4.800", "2.400").replace("(R-R)", "(R-F)")
    case("a second setup row for the same clock is not met", lambda d, o: edit(
        f"{o}/{tim}", SETUP_ROW.replace("SETUP", "0.889"),
        SETUP_ROW.replace("SETUP", "0.889") + second.replace("SETUP", "-0.700")))
    case("a second setup row reads N/A", lambda d, o: edit(
        f"{o}/{tim}", SETUP_ROW.replace("SETUP", "0.889"),
        SETUP_ROW.replace("SETUP", "0.889") + second.replace("SETUP", "N/A")))
    case("a second hold row is not met", lambda d, o: edit(
        f"{o}/{tim}", HOLD_ROW.replace("HOLD", "0.072"),
        HOLD_ROW.replace("HOLD", "0.072") + HOLD_ROW.replace("HOLD", "-0.003").replace("(R-R)", "(F-F)")))
    case("a row between two other clocks is not met", lambda d, o: edit(
        f"{o}/{tim}", SETUP_ROW.replace("SETUP", "0.889"),
        SETUP_ROW.replace("SETUP", "0.889")
        + "      clk            clk_other          4.800            -0.250            (R-R)\n"))

    # The clock the report was made for is the clock the build asked for.
    case("timing analysed for half the clock asked for", lambda d, o: edit(
        f"{o}/{tim}", "4.800         208.333", "9.600         104.167"))
    case("the build asked for a faster clock than the report's", hz="250000000")
    case("the build asked for a slightly faster clock", hz="209000000")
    case("the requested clock is not a number of Hz", hz="208.333MHz")
    case("timing report has no target for the design clock", lambda d, o: edit(
        f"{o}/{tim}", "    clk         4.800         208.333", "    other       4.800         208.333"))
    return bad


def escapes(names, gates=None):
    """Those of the bad builds `names` that `gates` lets through."""
    bad = bad_builds()
    out = []
    for why in names:
        break_it, kw, hz = bad[why]
        with tempfile.TemporaryDirectory() as d:
            out_dir = make(d, **kw)
            break_it(d, out_dir)
            code, text = run_gate(d, hz, gates)
            if code == 0 or "FAIL" not in text or "GATES: pass" in text:
                out.append(why)
    return out


# Each gate, removed: (what, text in gates.sh, replacement, the bad builds
# that must then get through). Proves the cases above test the gates and
# not something else that happens to fail.
REMOVED = [
    ("build log not required",
     'for f in build.log "outflow/', 'for f in "outflow/',
     ["no build log", "build log older than the build"]),
    ("freshness checked for the bitstream only",
     '[ ! "$f" -nt build_started ]',
     '{ [ "$f" = "outflow/$PROJECT.bit" ] && [ ! "$f" -nt build_started ]; }',
     ["build log older than the build", "timing report older than the build",
      "resource report older than the build"]),
    ("resource report not required",
     ' "outflow/$PROJECT.map.rpt"; do', '; do',
     ["no resource report", "resource report older than the build"]),
    ("any second term accepted beside a tied-off enable",
     '"1\'b$value, "\\\\*) first=net', '"1\'b$value, "*) first=net',
     ["second enable tied off, connection wrapped, and the first is tied too"]),
    ("the memory's width not looked at",
     'elif ! [[ $width =~ ^[0-9]+$ ]] || [ "$width" -gt 10 ]; then', 'elif false; then',
     ["second enable tied off on a wide memory",
      "second enable tied off on a memory whose width the netlist does not give"]),
    ("the tied value not compared with the netlist's",
     '"1\'b$value, "\\\\*) first=net', '"1\'b"[01]", "\\\\*) first=net',
     ["second enable reported tied to 1 where the netlist ties it to 0"]),
    ("re-wired nets not searched for",
     '"EFX-0201|VDB-1002"', '"VDB-1002"', ["many nets re-wired to ground"]),
    ("two of the constraint warnings not searched for",
     '"No pins matched|No valid pin|not a valid startpoint|Failed to run get_pins"',
     '"No valid pin|Failed to run get_pins"',
     ["the design clock's constraint matches no pins",
      "the design clock's constraint is not a valid startpoint"]),
    ("a slack that is not a number accepted",
     'if ! number "$slack"; then', 'if false; then',
     ["setup slack reads 'N/A'", "setup slack reads 'nan'", "hold slack reads 'N/A'",
      "hold slack reads 'nan'", "a second setup row reads N/A"]),
    ("negative slack accepted",
     'if negative "$slack"; then', 'if false; then',
     ["setup not met", "hold not met", "a second setup row for the same clock is not met"]),
    ("only the first row of each table read",
     "f && NF >= 4 {n++; print $1, $2, $4; next}", "f && NF >= 4 {print $1, $2, $4; exit}",
     ["a second setup row for the same clock is not met", "a second setup row reads N/A",
      "a second hold row is not met", "a row between two other clocks is not met"]),
    ("a missing hold figure accepted",
     'if [ "$own" = 0 ]; then', 'if [ "$own" = 0 ] && [ "$1" = setup ]; then',
     ["no hold figures at all"]),
    ("clock target not compared with the request",
     "exit !(d > 0.001)}'; then", "exit 1}'; then",
     ["timing analysed for half the clock asked for",
      "the build asked for a faster clock than the report's",
      "the build asked for a slightly faster clock"]),
]


class Gates(unittest.TestCase):
    def gate(self, d, hz=HZ):
        return run_gate(d, hz)

    def test_clean_build_passes(self):
        with tempfile.TemporaryDirectory() as d:
            make(d)
            code, text = self.gate(d)
            self.assertEqual(code, 0, text)
            self.assertIn("GATES: pass", text)
            self.assertIn("clock target 4.800 ns (208.333 MHz), limit for this placement 255.689 MHz, "
                          "setup slack 0.889 ns, hold slack 0.072 ns", text)
            self.assertNotIn("not compared", text)

    def test_without_a_requested_clock_the_comparison_is_reported_as_not_made(self):
        with tempfile.TemporaryDirectory() as d:
            make(d)
            code, text = self.gate(d, hz=None)
            self.assertEqual(code, 0, text)
            self.assertIn("clock target not compared", text)

    def test_more_rows_all_met_pass_and_the_smallest_slack_is_reported(self):
        with tempfile.TemporaryDirectory() as d:
            out = make(d)
            row = SETUP_ROW.replace("SETUP", "0.889")
            edit(f"{out}/{P}.timing.rpt", row, row + row.replace("0.889", "0.301").replace("(R-R)", "(R-F)"))
            code, text = self.gate(d)
            self.assertEqual(code, 0, text)
            self.assertIn("setup slack 0.301 ns", text)

    def test_ring_oscillators_must_all_be_in_the_netlist(self):
        def ring(g, stages):
            lines = [f"    EFX_LUT4 \\u_osc/g_ring[{g}].u_ring/u_gate  (.I0(en), .I1(n{g}), .O(w{g}_0)) /* LUTMASK=16'h7777 */ ;\n"]
            for i in range(1, stages):
                # (the tool wraps a long instance over two lines)
                lines.append(f"    EFX_LUT4 \\u_osc/g_ring[{g}].u_ring/g_inv[{i}].u_inv  (.I0(w{g}_{i - 1}), \n"
                             f"            .O(w{g}_{i})) /* LUTMASK=16'h5555 */ ;\n")
            return "".join(lines)

        def gate(netlist, rings):
            with tempfile.TemporaryDirectory() as d:
                out = make(d)
                append(f"{out}/{P}.map.v", netlist)
                done = subprocess.run([GATES, d, P, HZ], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                                      stdin=subprocess.DEVNULL, timeout=60,
                                      env=dict(os.environ, **({"EXPECT_RINGS": rings} if rings else {})))
                return done.returncode, done.stdout

        whole = ring(0, 3) + ring(1, 5) + ring(2, 7)
        code, text = gate(whole, "3")
        self.assertEqual(code, 0, text)
        self.assertIn("3 ring oscillators, every stage of each", text)
        self.assertEqual(gate(whole, None)[0], 0)                      # a design without them is not asked
        bad = {"a ring is gone": ring(0, 3) + ring(1, 5),
               "two rings merged, the stages of one left": ring(0, 3) + ring(1, 5) + ring(2, 7).replace("u_gate", "u_gone", 3)[len(ring(0, 3) + ring(1, 5)):],
               "a ring folded to fewer stages": ring(0, 3) + ring(1, 5) + ring(2, 5),
               "a ring too long by as much as another is short": ring(0, 3) + ring(1, 7) + ring(2, 5),
               "a ring more than were written": whole + ring(3, 9),
               "none at all": ""}
        for why, netlist in bad.items():
            code, text = gate(netlist, "3")
            self.assertTrue(code != 0 and "FAIL: the netlist does not have" in text and "GATES: pass" not in text, (why, text))
        code, text = gate(whole, "three")
        self.assertTrue(code != 0 and "not a number of rings" in text, text)

    def test_narrow_memory_with_one_enable_passes(self):
        with tempfile.TemporaryDirectory() as d:
            out = make(d)
            append(f"{out}/{P}.map.rpt",
                   "Memory instance 'u/narrow/mem__D$2' WE[1] tied off to 0.\n")
            code, text = self.gate(d)
            self.assertEqual(code, 0, text)
            self.assertIn("1 narrow memories", text)

    def test_narrow_memory_with_active_low_enables_passes(self):
        # The unused enable tied to 1: the tool has made the enables active-low.
        with tempfile.TemporaryDirectory() as d:
            out = make(d)
            append(f"{out}/{P}.map.rpt",
                   "Memory instance 'u/inverted/mem__D$7' WE[1] tied off to 1.\n")
            code, text = self.gate(d)
            self.assertEqual(code, 0, text)
            self.assertIn("1 narrow memories", text)

    def test_narrow_memory_with_a_wrapped_connection_passes(self):
        with tempfile.TemporaryDirectory() as d:
            out = make(d)
            append(f"{out}/{P}.map.rpt",
                   "Memory instance 'u/narrow/mem__D$2' WE[1] tied off to 0.\n"
                   "Memory instance 'u/wrapped/mem__D$4' WE[1] tied off to 0.\n")
            code, text = self.gate(d)
            self.assertEqual(code, 0, text)
            self.assertIn("2 narrow memories", text)

    def test_bad_builds_fail(self):
        bad = bad_builds()
        self.assertGreater(len(bad), 40)
        self.assertEqual(escapes(bad), [])

    def test_never_waits_for_input(self):
        # With no resource report the search for tied-off enables has no
        # file to read; it must not sit reading the terminal instead.
        with tempfile.TemporaryDirectory() as d:
            out = make(d)
            os.remove(f"{out}/{P}.map.rpt")
            gate = subprocess.Popen([GATES, d, P, HZ], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True)
            try:
                try:
                    code = gate.wait(timeout=WAIT_S)     # stdin stays open all the while
                except subprocess.TimeoutExpired:
                    self.fail("the gate is waiting for input")
                text = gate.stdout.read()
                self.assertEqual(code, 1, text)
                self.assertIn("GATES: FAIL", text)
            finally:
                gate.kill()
                gate.stdin.close()
                gate.stdout.close()
                gate.wait()

    def test_each_gate_is_what_stops_its_bad_builds(self):
        with open(GATES) as fh:
            source = fh.read()
        for what, old, new, names in REMOVED:
            self.assertEqual(source.count(old), 1, f"{what}: text not found exactly once in gates.sh")
            with tempfile.TemporaryDirectory() as d:
                broken = os.path.join(d, "gates.sh")
                with open(broken, "w") as fh:
                    fh.write(source.replace(old, new))
                os.chmod(broken, 0o755)
                # Still a working script: a clean build passes it ...
                clean = os.path.join(d, "clean")
                os.mkdir(clean)
                make(clean)
                code, text = run_gate(clean, HZ, broken)
                self.assertEqual((code, "GATES: pass" in text), (0, True), f"{what}\n{text}")
                # ... and so do the bad builds this gate was there to stop.
                self.assertEqual(escapes(names, broken), names, what)
            self.assertEqual(escapes(names), [], what)


if __name__ == "__main__":
    unittest.main()
