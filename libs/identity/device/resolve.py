"""Resolve a board's serial port and mass storage by USB identity.

A port name and a disk number both change when something else was plugged in first, so neither is
held anywhere. The device is stable, so a caller names a board and this maps it to whatever the host
assigned for this run.

    resolve.py list
    resolve.py port --table boards.json --board c6
    resolve.py port --vid 0x303a --pid 0x1001
    resolve.py disk --product "XIAO-SENSE"
    resolve.py mounts --product "XIAO-SENSE"

The table is the caller's, not this file's:

    {"c6": ["303a:1001", "10c4:ea60"], "s3": ["1a86:7522"]}

No third-party package is needed. macOS is read through `ioreg`, Linux through `/sys`.
"""

import glob
import json
import os
import re
import subprocess
import sys

NODE = re.compile(r'^(?P<prefix>[\s|]*)\+-o (?P<rest>.*?)\s+<class (?P<cls>[^,>]+)')
PROP = re.compile(r'^(?P<prefix>[\s|+]*)"(?P<key>[^"]+)" = (?P<value>.*)$')
USB_DEVICE = ('IOUSBHostDevice', 'IOUSBDevice')


def _value(text: str):
    text = text.strip()
    if len(text) >= 2 and text[0] == '"' and text[-1] == '"':
        return text[1:-1]
    try:
        return int(text)
    except ValueError:
        return text


def _nodes(text: str) -> list[dict]:
    """The `ioreg` tree as nodes, each with its depth, class, properties, and parent."""
    nodes: list[dict] = []
    stack: list[dict] = []
    current = None
    for line in text.splitlines():
        node = NODE.match(line)
        if node:
            depth = len(node.group('prefix')) // 2
            while stack and stack[-1]['depth'] >= depth:
                stack.pop()
            current = {
                'depth': depth,
                'class': node.group('cls'),
                'props': {},
                'parent': stack[-1] if stack else None,
            }
            stack.append(current)
            nodes.append(current)
            continue
        prop = PROP.match(line)
        if prop and current is not None:
            current['props'][prop.group('key')] = _value(prop.group('value'))
    return nodes


def _usb_owner(node: dict) -> dict:
    """The nearest enclosing USB device, which carries the identity."""
    here = node['parent']
    while here is not None:
        if here['class'] in USB_DEVICE:
            return here
        here = here['parent']
    return {}


def _ioreg() -> str:
    return subprocess.run(
        ['ioreg', '-r', '-c', 'IOUSBHostDevice', '-w', '0', '-l'],
        capture_output=True,
        text=True,
    ).stdout


def _ports_macos() -> list[dict]:
    found = []
    for node in _nodes(_ioreg()):
        if node['class'] != 'IOSerialBSDClient':
            continue
        port = node['props'].get('IOCalloutDevice', '')
        # macOS lists a callout and a dialin name for one device; the callout is the one to open.
        if not port or not str(port).startswith('/dev/cu.'):
            continue
        owner = _usb_owner(node)
        props = owner.get('props', {})
        found.append(
            {
                'port': port,
                'vid': int(props.get('idVendor', node['props'].get('idVendor', 0))),
                'pid': int(props.get('idProduct', node['props'].get('idProduct', 0))),
                'product': str(props.get('USB Product Name', '')),
                'serial': str(props.get('USB Serial Number', '')),
            }
        )
    found.sort(key=lambda device: device['port'])
    return found


def _ports_linux() -> list[dict]:
    found = []
    for path in sorted(glob.glob('/sys/class/tty/*')):
        name = os.path.basename(path)
        device = os.path.join(path, 'device')
        if not os.path.exists(device):
            continue

        def read(key: str) -> str:
            for candidate in (os.path.join(device, key), os.path.join(device, '..', key)):
                try:
                    with open(candidate, encoding='utf-8') as handle:
                        return handle.read().strip()
                except OSError:
                    continue
            return ''

        vid = read('idVendor')
        pid = read('idProduct')
        if not vid or not pid:
            continue
        found.append(
            {
                'port': f'/dev/{name}',
                'vid': int(vid, 16),
                'pid': int(pid, 16),
                'product': read('product'),
                'serial': read('serial'),
            }
        )
    found.sort(key=lambda device: device['port'])
    return found


def ports() -> list[dict]:
    """Every serial port the host assigned, with the USB identity behind it."""
    return _ports_macos() if sys.platform == 'darwin' else _ports_linux()


def port(table: dict, board: str) -> str:
    """The port a board answers on, or an empty string when the choice would be a guess."""
    wanted = {tuple(int(part, 16) for part in entry.split(':')) for entry in table.get(board, [])}
    matches = [device for device in ports() if (device['vid'], device['pid']) in wanted]
    if len(matches) > 1:
        names = ', '.join(device['port'] for device in matches)
        print(f'resolve: {board} answers on {names}; name one', file=sys.stderr)
        return ''
    return matches[0]['port'] if matches else ''


def disk(product: str) -> str:
    """The disk a USB device's mass storage is on, or an empty string."""
    if sys.platform == 'darwin':
        return _disk_usb_tree(product)
    return _disk_linux(product)


def _disk_usb_tree(product: str) -> str:
    """Read the drive out of the USB tree, which prints depth first with one `|` per level."""
    wanted = product.lower()
    nodes = _nodes(_ioreg())
    for node in nodes:
        if node['class'] in USB_DEVICE:
            name = str(node['props'].get('USB Product Name', ''))
            node['wanted'] = wanted in name.lower()
    for node in nodes:
        name = node['props'].get('BSD Name')
        if not name:
            continue
        here = node['parent']
        while here is not None:
            if here['class'] in USB_DEVICE:
                if here.get('wanted'):
                    return str(name)
                break
            here = here['parent']
    return ''


def _disk_linux(product: str) -> str:
    result = subprocess.run(
        ['lsblk', '-dpno', 'NAME,MODEL,SERIAL'], capture_output=True, text=True
    )
    for line in result.stdout.splitlines():
        fields = line.split()
        if fields and product.lower() in line.lower():
            return fields[0]
    return ''


def mounts(product: str) -> list[str]:
    """The mount points holding a volume from that device."""
    listing = subprocess.run(['mount'], capture_output=True, text=True).stdout
    found = []
    for line in listing.splitlines():
        if product.lower() not in line.lower():
            continue
        parts = line.split(' on ')
        if len(parts) == 2:
            found.append(parts[1].split(' (')[0])
    return found


def _table(path: str) -> dict:
    try:
        with open(path, encoding='utf-8') as handle:
            return json.load(handle)
    except (OSError, ValueError) as error:
        print(f'resolve: the table at {path}: {error}', file=sys.stderr)
        raise SystemExit(2)


def _number(text: str) -> int:
    return int(text, 16) if text.lower().startswith('0x') else int(text)


def main() -> int:
    args = sys.argv[1:]
    if not args:
        print(__doc__.strip(), file=sys.stderr)
        return 2

    command = args[0]
    if command == 'list':
        for device in ports():
            print(f"{device['port']}\t{device['vid']:04x}:{device['pid']:04x}\t{device['product']}")
        return 0

    if command == 'port':
        table, board, vid, pid = {}, '', None, None
        index = 1
        while index < len(args):
            flag = args[index]
            if flag == '--table' and index + 1 < len(args):
                table = _table(args[index + 1])
                index += 2
            elif flag == '--board' and index + 1 < len(args):
                board = args[index + 1]
                index += 2
            elif flag == '--vid' and index + 1 < len(args):
                vid = _number(args[index + 1])
                index += 2
            elif flag == '--pid' and index + 1 < len(args):
                pid = _number(args[index + 1])
                index += 2
            else:
                print(f'resolve: unknown argument {flag}', file=sys.stderr)
                return 2
        if board and table:
            found = port(table, board)
        elif vid is not None and pid is not None:
            found = port({'board': [f'{vid:04x}:{pid:04x}']}, 'board')
        else:
            print('resolve: port needs --board with --table, or --vid with --pid', file=sys.stderr)
            return 2
        if not found:
            return 1
        print(found)
        return 0

    if command in ('disk', 'mounts') and len(args) == 3 and args[1] == '--product':
        if command == 'disk':
            found = disk(args[2])
            if not found:
                return 1
            print(found)
            return 0
        for target in mounts(args[2]):
            print(target)
        return 0

    print(f'resolve: unknown command {command}', file=sys.stderr)
    return 2


if __name__ == '__main__':
    raise SystemExit(main())
