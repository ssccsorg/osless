"""Building and running Verilator simulations for the tests.

Needs Verilator 5 (`VERILATOR` names the binary; default `verilator`). A
missing Verilator is an error, not a skip. The build directory of a
simulation is deleted before every build, so a stale model cannot answer.
"""
import os
import shutil
import subprocess

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VERILATOR = os.environ.get("VERILATOR", "verilator")
RTL_DIR = os.path.join(ROOT, "rtl")


def run(cmd, **kw):
    done = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, **kw)
    assert done.returncode == 0, f"{' '.join(cmd[:4])} ... failed:\n{done.stdout[-4000:]}"
    return done.stdout


def rtl(*names, rtl_dir=None):
    return [os.path.join(rtl_dir or RTL_DIR, n) for n in names]


def includes(files):
    """Where the files' `include`d headers are looked for: beside the files."""
    return sorted({"-I" + os.path.dirname(f) for f in files})


def lint(top, files, params=()):
    run([VERILATOR, "--lint-only", "-Wall", "--top-module", top] + includes(files) + [f"-G{p}" for p in params] + files)


def build(tag, tb, files, params=()):
    """Compile testbench `tb` (a file under sim/) with `files`; returns the executable."""
    out = os.path.join(ROOT, "build", f"sim_{tag}")
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    top = os.path.splitext(tb)[0]
    run([VERILATOR, "--binary", "--timing", "-Wno-fatal", "-O2", "--top-module", top,
         "--Mdir", os.path.join(out, "obj"), "-o", top, os.path.join(ROOT, "sim", tb)]
        + includes(files) + [f"-G{p}" for p in params] + files)
    return os.path.join(out, "obj", top), out
