#!/usr/bin/env python3
"""The central bench gate: boards, tools, identity-resolved ports, flash, capture.

    bench.py list
    bench.py status [--brief]
    bench.py check [--need SCOPE ...] [--require BOARD ...]
    bench.py port BOARD [--port PATH]
    bench.py flash BOARD --bitstream FILE [--port PATH]
    bench.py flash BOARD --elf FILE [--erase AT:LEN] [--write AT:BIN] [--port PATH]
    bench.py capture BOARD --seconds N [--until TEXT] [--out FILE] [--port PATH]

The board table is boards.json and the tool ledger is tools.tsv in this directory.
Ports are enumerated by tools/identity/device/resolve.py; no device path, port, or disk
number is stored. Flashing delegates to tools/flash/icesprog or tools/flash/espflash and
capture delegates to tools/console/capture.py.
"""

import argparse
import json
import os
import select
import shutil
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
RESOLVE = ROOT / "identity" / "device" / "resolve.py"
CAPTURE = ROOT / "console" / "capture.py"
FLASH_ICESPROG = ROOT / "flash" / "icesprog" / "flash.sh"
FLASH_ESPFLASH = ROOT / "flash" / "espflash" / "flash.sh"
BOARDS = HERE / "boards.json"
TOOLS = HERE / "tools.tsv"
OSS_CAD_SUITE = Path(os.environ.get("OSS_CAD_SUITE", str(Path.home() / "oss-cad-suite")))


class GateError(Exception):
    """The gate could not answer; the message is for a person."""


def boards():
    try:
        return json.loads(BOARDS.read_text(encoding="utf-8"))["boards"]
    except (OSError, ValueError, KeyError) as error:
        raise GateError(f"the board table at {BOARDS}: {error}") from None


def board_by(key):
    board = next((item for item in boards() if item["key"] == key), None)
    if board is None:
        names = ", ".join(item["key"] for item in boards())
        raise GateError(f"no board named {key}; the board table carries {names}")
    return board


def tools():
    found = []
    try:
        lines = TOOLS.read_text(encoding="utf-8").splitlines()
    except OSError as error:
        raise GateError(f"the tool ledger at {TOOLS}: {error}") from None
    for line in lines:
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        fields = line.split("|")
        if len(fields) != 5:
            raise GateError(f"the tool ledger row is not tool|kind|scope|where|why: {line}")
        name, kind, scope, where, why = fields
        found.append({"name": name, "kind": kind, "scope": scope, "where": where, "why": why})
    return found


def tool_path(name):
    found = shutil.which(name, path=tool_env()["PATH"])
    if found:
        return found
    candidate = OSS_CAD_SUITE / "bin" / name
    if candidate.is_file() and os.access(candidate, os.X_OK):
        return str(candidate)
    return ""


def tool_env():
    path = os.environ.get("PATH", "")
    extra = []
    oss = OSS_CAD_SUITE / "bin"
    if oss.is_dir() and str(oss) not in path.split(os.pathsep):
        extra.append(str(oss))
    if extra:
        path = os.pathsep.join(extra + [path]) if path else os.pathsep.join(extra)
    env = dict(os.environ)
    env["PATH"] = path
    return env


def run(argv, capture=False):
    if not capture:
        print("$ " + " ".join(str(item) for item in argv), file=sys.stderr)
    if capture:
        result = subprocess.run(argv, capture_output=True, text=True, env=tool_env())
        if result.returncode != 0:
            raise GateError(result.stderr.strip() or f"{Path(str(argv[0])).name} exited {result.returncode}")
        return result.stdout
    result = subprocess.run(argv, env=tool_env())
    if result.returncode != 0:
        raise GateError(f"{Path(str(argv[0])).name} exited {result.returncode}")
    return ""


def attached():
    output = run([sys.executable, str(RESOLVE), "list"], capture=True)
    ports = []
    for line in output.splitlines():
        fields = line.split("\t")
        if len(fields) < 3:
            continue
        port, identity, product = fields[0], fields[1], fields[2]
        try:
            vid, pid = (int(part, 16) for part in identity.split(":", 1))
        except ValueError:
            continue
        ports.append({"port": port, "vid": vid, "pid": pid, "identity": identity.lower(), "product": product})
    return ports


def identities(board):
    return {item.lower() for item in board.get("identities", [])}


def matches(board, port):
    return port["identity"].lower() in identities(board)


def board_ports(board, ports=None):
    return [port for port in (ports if ports is not None else attached()) if matches(board, port)]


def port_of(board, override="", ports=None):
    if override:
        return override
    found = board_ports(board, ports)
    if not found:
        raise GateError(f"{board['key']} is not attached ({board['label']})")
    if len(found) > 1:
        names = ", ".join(f"{port['port']} ({port['identity']})" for port in found)
        raise GateError(f"{len(found)} ports match {board['key']}: {names}; name one with --port")
    return found[0]["port"]


def command_list(_args):
    print(f"{'board':<14} {'transport':<11} {'identity':<22} label")
    for board in boards():
        printed = ",".join(board.get("identities", [])) or "-"
        print(f"{board['key']:<14} {board.get('transport', '-'):<11} {printed:<22} {board.get('label', '')}")
    return 0


def command_status(args):
    ports = attached()
    if args.brief:
        parts = []
        for board in boards():
            found = board_ports(board, ports)
            parts.append(f"{board['key']}: {', '.join(port['port'] for port in found)}" if found
                         else f"{board['key']}: absent")
        print("; ".join(parts))
        return 0

    print(f"{'port':<36} {'identity':<12} board")
    for port in ports:
        named = next((board["key"] for board in boards() if matches(board, port)), "")
        print(f"{port['port']:<36} {port['identity']:<12} {named}")
    print()
    for board in boards():
        found = board_ports(board, ports)
        if found:
            state = ", ".join(f"{port['port']} ({port['identity']})" for port in found)
        else:
            state = "absent"
        print(f"{board['key']}: {state}")
    return 0


def present(tool):
    if tool["kind"] == "path":
        return bool(tool_path(tool["name"]))
    if tool["kind"] == "python":
        return subprocess.run([sys.executable, "-c", f"import {tool['name']}"],
                              capture_output=True).returncode == 0
    return False


def command_check(args):
    wanted = {"all"}
    for item in args.need:
        wanted.update(part.strip() for part in item.split(",") if part.strip())

    failures = 0
    print(f"{'tool':<16} {'kind':<7} {'scope':<11} state")
    for tool in tools():
        if tool["scope"] not in wanted:
            continue
        ready = present(tool)
        failures += 0 if ready else 1
        state = "ok" if ready else "MISSING"
        line = f"{tool['name']:<16} {tool['kind']:<7} {tool['scope']:<11} {state}"
        if not ready and tool["where"]:
            line += f"  ({tool['where']})"
        print(line)

    print()
    print(f"{'board':<14} state")
    ports = attached()
    for board in boards():
        found = board_ports(board, ports)
        if not found:
            state = "absent"
        elif len(found) > 1:
            state = f"{len(found)} attached; scripts cannot choose"
            failures += 1
        else:
            state = f"{found[0]['port']} ({found[0]['identity']})"
        if board["key"] in args.require and not found:
            failures += 1
            state = "MISSING"
        print(f"{board['key']:<14} {state}")

    print()
    if failures:
        print(f"{failures} missing or ambiguous; provision the bench or pass --need/--require")
        return 1
    print("the bench is ready")
    return 0


def command_port(args):
    board = board_by(args.board)
    print(port_of(board, args.port or ""))
    return 0


def command_path(_args):
    print(tool_env()["PATH"])
    return 0


def command_flash(args):
    board = board_by(args.board)
    if args.bitstream and args.elf:
        raise GateError("give --bitstream or --elf, not both")
    if not args.bitstream and not args.elf:
        raise GateError("give --bitstream or --elf")

    if args.bitstream:
        if board.get("program") != "icesprog":
            raise GateError(f"{board['key']} does not program a bitstream through icesprog")
        image = Path(args.bitstream)
        if not image.is_file():
            raise GateError(f"no bitstream at {image}")
        argv = ["sh", str(FLASH_ICESPROG), "--bitstream", str(image)]
        reset_pin = args.reset_pin if args.reset_pin is not None else board.get("reset_pin", "")
        if reset_pin and not args.no_reset:
            argv += ["--reset", reset_pin]
            settle = args.settle if args.settle is not None else board.get("settle", 0)
            if settle:
                argv += ["--settle", str(settle)]
        if args.verdict:
            argv += ["--verdict", args.verdict]
        run(argv)
        return 0

    if board.get("program") != "espflash":
        raise GateError(f"{board['key']} does not flash an ELF through espflash")
    image = Path(args.elf)
    if not image.is_file():
        raise GateError(f"no ELF at {image}")
    chip = board.get("chip")
    if not chip:
        raise GateError(f"{board['key']} names no chip for espflash")
    port = port_of(board, args.port or "")
    argv = ["sh", str(FLASH_ESPFLASH), "--port", port, "--chip", chip, "--elf", str(image)]
    if args.erase:
        argv += ["--erase", args.erase]
    if args.write:
        argv += ["--write", args.write]
    run(argv)
    return 0


def command_capture(args):
    board = board_by(args.board)
    port = port_of(board, args.port or "")
    argv = [sys.executable, str(CAPTURE), port, str(args.seconds)]
    if not args.until:
        if args.out:
            with open(args.out, "wb") as handle:
                result = subprocess.run(argv, stdout=handle, env=tool_env())
            return result.returncode
        result = subprocess.run(argv, env=tool_env())
        return result.returncode

    process = subprocess.Popen(argv, stdout=subprocess.PIPE, env=tool_env())
    marker = args.until.encode()
    collected = bytearray()
    out = open(args.out, "wb") if args.out else None
    try:
        while True:
            ready, _, _ = select.select([process.stdout], [], [], 0.2)
            if ready:
                chunk = os.read(process.stdout.fileno(), 4096)
                if not chunk:
                    break
                collected.extend(chunk)
                if out is not None:
                    out.write(chunk)
                    out.flush()
                else:
                    sys.stdout.buffer.write(chunk)
                    sys.stdout.buffer.flush()
                if marker in collected:
                    process.terminate()
                    try:
                        process.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        process.kill()
                    return 0
            elif process.poll() is not None:
                break
        process.wait()
        if marker not in collected:
            print(f"capture: marker {args.until!r} not seen in {args.seconds}s", file=sys.stderr)
            return 1
        return process.returncode
    finally:
        if out is not None:
            out.close()
        if process.poll() is None:
            process.kill()
            process.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("list", help="the boards this gate knows").set_defaults(run=command_list)

    status = sub.add_parser("status", help="every serial port and the board each one is")
    status.add_argument("--brief", action="store_true")
    status.set_defaults(run=command_status)

    check = sub.add_parser("check", help="the gate: tools and boards")
    check.add_argument("--need", action="append", default=[], metavar="SCOPE")
    check.add_argument("--require", action="append", default=[], metavar="BOARD")
    check.set_defaults(run=command_check)

    port = sub.add_parser("port", help="the serial port of one board")
    port.add_argument("board")
    port.add_argument("--port", help="override the identity lookup")
    port.set_defaults(run=command_port)

    sub.add_parser("path", help="the tool search path, with OSS CAD Suite first when present").set_defaults(run=command_path)

    flash = sub.add_parser("flash", help="write a board image through its flasher unit")
    flash.add_argument("board")
    flash.add_argument("--bitstream")
    flash.add_argument("--elf")
    flash.add_argument("--erase", metavar="AT:LEN")
    flash.add_argument("--write", metavar="AT:BIN")
    flash.add_argument("--port", help="override the identity lookup")
    flash.add_argument("--reset-pin", help="override the board's reset pin")
    flash.add_argument("--settle", type=float)
    flash.add_argument("--no-reset", action="store_true")
    flash.add_argument("--verdict", metavar="PIN")
    flash.set_defaults(run=command_flash)

    capture = sub.add_parser("capture", help="capture a board's console")
    capture.add_argument("board")
    capture.add_argument("--seconds", type=float, required=True)
    capture.add_argument("--until", default="")
    capture.add_argument("--out")
    capture.add_argument("--port")
    capture.set_defaults(run=command_capture)

    args = parser.parse_args()
    try:
        return args.run(args)
    except GateError as problem:
        print(f"bench: {problem}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
