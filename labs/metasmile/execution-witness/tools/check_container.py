#!/usr/bin/env python3
# source: tools/container/check.py
"""Check a topic's container against the isolation rules.

Usage: check.py <compose.yaml> <lab> <topic>

The rules: the project is named <lab>-<topic>, every service runs a stage of
the toolbox image, the network is none, and no host path outside the topic is
mounted. A port, if a topic publishes one, binds to loopback.
"""
import os
import re
import sys

STAGES = ("core", "cad", "riscv", "rust", "toolbox")
IMAGE = re.compile(
    r"^(?:ghcr\.io/ssccsorg/osless/|osless/)?toolbox(?::(?:%s)|@sha256:[0-9a-f]{64})$" % "|".join(STAGES)
)
DEFAULT = re.compile(r"^\$\{OSLESS_IMAGE:-(.+)\}$")


def fail(msg):
    print("FAIL: " + msg)
    sys.exit(1)


def image_of(value):
    """The image a variable substitution falls back to."""
    match = DEFAULT.match(value)
    return match.group(1) if match else value


def main():
    if len(sys.argv) != 4:
        print(__doc__)
        return 2
    path, lab, topic = sys.argv[1], sys.argv[2], sys.argv[3]
    base = os.path.dirname(os.path.abspath(path))
    topic_dir = os.path.dirname(base)
    want = lab + "-" + topic
    lines = open(path, encoding="utf-8").read().splitlines()

    name = None
    for line in lines:
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        if not line[0].isspace() and s.startswith("name:"):
            name = s.split(":", 1)[1].strip()

    if name != want:
        fail("project name must be %s, found %s" % (want, name))

    networks = [line.strip().split(":", 1)[1].strip() for line in lines
                if line.strip().startswith("network_mode:")]
    if not networks or any(value != "none" for value in networks):
        fail("network_mode must be none")

    section = None
    for line in lines:
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        indent = len(line) - len(line.lstrip())
        if s in ("volumes:", "ports:"):
            section = s[:-1]
            continue
        if s.startswith("privileged:") and "true" in s:
            fail("privileged is not allowed")
        if "docker.sock" in s:
            fail("the docker socket is not allowed")
        if s.startswith("image:"):
            image = image_of(s.split(":", 1)[1].strip().strip("'\""))
            if not IMAGE.match(image):
                fail("image must be a toolbox stage, found %s" % image)
        if section and s.startswith("- "):
            entry = s[2:].strip().strip("'\"")
            if section == "volumes":
                source = entry.split(":", 1)[0]
                if source.startswith((".", "/", "~")):
                    resolved = os.path.realpath(
                        os.path.join(base, os.path.expanduser(source)))
                    if not (resolved == topic_dir
                            or resolved.startswith(topic_dir + os.sep)):
                        fail("volume escapes the topic: " + entry)
            elif not entry.startswith("127.0.0.1:"):
                fail("published ports must bind 127.0.0.1: " + entry)
            continue
        if indent <= 2:
            section = None

    print("container %s: name, network, images, mounts, ports ok" % want)
    return 0


if __name__ == "__main__":
    sys.exit(main())
