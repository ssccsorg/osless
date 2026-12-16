"""Expand a scenario into the units it needs, and the gaps it leaves.

    plan.py example.json
    plan.py example.json --json
    plan.py example.json --lock

A scenario names roles and the part each role runs on, plus the units every board shares. The
planner resolves each unit against the tools tree and reports what is ready and what is missing, so a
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

`--lock` emits the same rows with the content behind each one: the tree oid of `tools/<unit>` at
HEAD, and the blob and mode of every file in it. A copy somewhere else compares against that tree,
so the citation survives a rebase of this repository and does not depend on where the copy lives.
A unit with no tree is a lock that cannot be checked, so the command fails rather than emit it.
"""

import json
import os
import subprocess
import sys

TOOLS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ROOT = os.path.dirname(TOOLS)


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
        path = os.path.join(TOOLS, unit)
        found.append(
            {
                'scope': scope,
                'part': part,
                'unit': unit,
                'ready': os.path.exists(path),
                'path': os.path.relpath(path, TOOLS) if os.path.exists(path) else '',
            }
        )
    return found


def git(*args: str) -> str:
    """Run git at the repository root and return its stdout, or '' when it cannot answer."""
    try:
        done = subprocess.run(['git', '-C', ROOT, *args], capture_output=True, text=True)
    except OSError:
        return ''
    return done.stdout.strip() if done.returncode == 0 else ''


def entries(tree: str) -> list[dict]:
    out = []
    for line in git('ls-tree', '-r', tree).splitlines():
        meta, _, path = line.partition('\t')
        mode, kind, blob = meta.split()
        if kind == 'blob':
            out.append({'path': path, 'blob': blob, 'mode': mode})
    return out


def lock(manifest: dict) -> tuple[str, list[dict], list[str]]:
    """The plan with content behind every ready row, and the units git could not resolve."""
    found = plan(manifest)
    commit = git('rev-parse', 'HEAD')
    unresolved = []
    for row in found:
        row['tree'] = ''
        row['files'] = []
        row['gate'] = None
        if not row['ready']:
            continue
        tree = git('rev-parse', f'{commit}:tools/{row["unit"]}') if commit else ''
        if not tree:
            unresolved.append(row['unit'])
            continue
        row['tree'] = tree
        row['files'] = entries(tree)
    return commit, found, unresolved


def main() -> int:
    args = sys.argv[1:]
    if not args:
        print(__doc__.strip(), file=sys.stderr)
        return 2

    want_json = '--json' in args
    want_lock = '--lock' in args
    if '--emit' in args:
        at = args.index('--emit')
        if at + 1 >= len(args) or args[at + 1] != 'lock':
            print('compose: --emit takes lock', file=sys.stderr)
            return 2
        want_lock = True
        args = args[:at] + args[at + 2:]

    manifest_path = next((arg for arg in args if not arg.startswith('-')), '')
    try:
        with open(manifest_path, encoding='utf-8') as handle:
            manifest = json.load(handle)
    except (OSError, ValueError) as error:
        print(f'compose: the manifest at {manifest_path}: {error}', file=sys.stderr)
        return 2

    if want_lock:
        commit, found, unresolved = lock(manifest)
        for unit in unresolved:
            print(f'compose: no tree for {unit}; the tools tree is not a git checkout here', file=sys.stderr)
        print(json.dumps({'commit': commit, 'units': found}, indent=2))
        return 0 if not unresolved and all(row['ready'] for row in found) else 1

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
