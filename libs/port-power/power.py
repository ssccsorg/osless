"""Cut and restore a hub port's power, located by the device on it.

    python3 power.py ports
    python3 power.py cycle 10c4:ea60 [seconds]

A hub port number is as unstable as a disk number: it depends on what was plugged in before. The
port is read from `uhubctl`'s own listing, matched on the identity of the device sitting there, so a
board that moved to another port is still found.
"""

import re
import subprocess
import sys

HUB = re.compile(r'^Current status for hub (\S+) \[(.*)\]$')
PORT = re.compile(r'^\s+Port (\d+): (.*)$')


def listing() -> list[dict]:
    """Every hub and port `uhubctl` reports, with the device on each."""
    result = subprocess.run(['uhubctl'], capture_output=True, text=True)
    hubs = []
    hub = None
    for line in result.stdout.splitlines():
        found = HUB.match(line)
        if found:
            hub = {'hub': found.group(1), 'about': found.group(2), 'ports': []}
            hubs.append(hub)
            continue
        found = PORT.match(line)
        if found and hub is not None:
            hub['ports'].append({'port': found.group(1), 'state': found.group(2)})
    return hubs


def locate(identity: str) -> tuple[str, str]:
    """The hub and port carrying `identity`, or empty strings."""
    wanted = identity.lower()
    for hub in listing():
        for port in hub['ports']:
            if wanted in port['state'].lower():
                return hub['hub'], port['port']
    return '', ''


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__.strip(), file=sys.stderr)
        return 2

    command = sys.argv[1]
    if command == 'ports':
        for hub in listing():
            switchable = 'ppps' in hub['about'] or 'spp' in hub['about']
            for port in hub['ports']:
                device = port['state']
                print(f"{hub['hub']}\t{port['port']}\t{int(switchable)}\t{device}")
        return 0

    if command == 'cycle' and len(sys.argv) >= 3:
        seconds = sys.argv[3] if len(sys.argv) > 3 else '2'
        identity = sys.argv[2]
        hub, port = locate(identity)
        if not hub:
            print(f"power: no hub port reports {identity}", file=sys.stderr)
            return 1
        print(f'power: cycling {identity} on hub {hub} port {port}', flush=True)
        result = subprocess.run(
            ['sudo', '-n', 'uhubctl', '-l', hub, '-p', port, '-a', 'cycle', '-d', seconds],
            capture_output=True,
            text=True,
        )
        if result.returncode != 0:
            print((result.stdout + result.stderr).strip(), file=sys.stderr)
            print('power: switching needs `sudo -n uhubctl`; grant it with sudo -v', file=sys.stderr)
            return result.returncode
        return 0

    print(f'power: unknown command {command}', file=sys.stderr)
    return 2


if __name__ == '__main__':
    raise SystemExit(main())
