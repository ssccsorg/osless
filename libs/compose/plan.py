"""Expand a scenario into the units it needs, and the gaps it leaves.

    plan.py example.json
    plan.py example.json --json

A scenario names roles and the part each role runs on, plus the units every board shares. The
planner resolves each unit against the shelf and reports what is ready and what is missing, so a
combination is assembled from packages instead of written as one script.

The manifest is data:

    {
      "shared": ["identity/device", "power", "console"],
      "roles": {
        "writer": {"part": "stm32f767", "needs": ["flash/swd"]},
        "reader": {"part": "esp32-c6", "needs": ["flash/espflash"]}
      }
    }

The dimensions a role uses are its part, the transport that part flashes over, and the capability
each step asks for. A unit path names the capability, and the part stays in the manifest, so the
same unit serves every part that shares the capability.
"""

import json
import os
import sys

SHELF = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def rows(manifest: dict) -> list[tuple[str, str, str]]:
    out = []
    for unit in manifest.get('shared', []):
        out.append(('shared', '-', unit))
    for role, spec in sorted(manifest.get('roles', {}).items()):
        for unit in spec.get('needs', []):
            out.append((role, spec.get('part', '-'), unit))
    return out


def plan(manifest: dict) -> list[dict]:
    found = []
    for scope, part, unit in rows(manifest):
        path = os.path.join(SHELF, unit)
        found.append(
            {
                'scope': scope,
                'part': part,
                'unit': unit,
                'ready': os.path.exists(path),
                'path': os.path.relpath(path, SHELF) if os.path.exists(path) else '',
            }
        )
    return found


def main() -> int:
    args = sys.argv[1:]
    if not args:
        print(__doc__.strip(), file=sys.stderr)
        return 2

    want_json = '--json' in args
    manifest_path = next((arg for arg in args if arg != '--json'), '')
    try:
        with open(manifest_path, encoding='utf-8') as handle:
            manifest = json.load(handle)
    except (OSError, ValueError) as error:
        print(f'compose: the manifest at {manifest_path}: {error}', file=sys.stderr)
        return 2

    found = plan(manifest)

    if want_json:
        print(json.dumps({'units': found}, indent=2))
    else:
        print('scope\tpart\tunit\tstatus')
        for row in found:
            status = 'ready' if row['ready'] else 'missing'
            print(f"{row['scope']}\t{row['part']}\t{row['unit']}\t{status}")
        ready = sum(1 for row in found if row['ready'])
        missing = len(found) - ready
        print(f'\nready {ready}, missing {missing}, of {len(found)}')

    return 0 if all(row['ready'] for row in found) else 1


if __name__ == '__main__':
    raise SystemExit(main())
