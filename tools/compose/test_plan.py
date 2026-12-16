"""Check the planner's three answers: a gap, a tree, and a table.

    python3 test_plan.py

The gap manifest names one unit that is not in the tools tree, so the missing path is exercised by a
file rather than by the tree missing something today.
"""

import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
PLAN = os.path.join(HERE, 'plan.py')


def run(*args):
    return subprocess.run([sys.executable, PLAN, *args], capture_output=True, text=True)


def main() -> int:
    gap = os.path.join(HERE, 'gap.json')

    done = run(gap, '--lock')
    if done.returncode != 1:
        print(f'plan: a manifest with a gap exited {done.returncode}, and a gap exits 1',
              file=sys.stderr)
        return 1
    body = json.loads(done.stdout)
    missing = [row for row in body['units'] if not row['ready']]
    if [row['unit'] for row in missing] != ['flash/not-yet-written']:
        print(f'plan: the gap manifest reports {[row["unit"] for row in missing]}', file=sys.stderr)
        return 1
    if missing[0]['tree'] or missing[0]['files']:
        print('plan: a missing unit carries content', file=sys.stderr)
        return 1

    for row in body['units']:
        if not row['ready']:
            continue
        if len(row['tree']) != 40:
            print(f'plan: {row["unit"]} has no tree', file=sys.stderr)
            return 1
        if not row['files']:
            print(f'plan: {row["unit"]} lists no files', file=sys.stderr)
            return 1
        expected = subprocess.run(
            ['git', '-C', ROOT, 'rev-parse', f'{body["commit"]}:tools/{row["unit"]}'],
            capture_output=True, text=True).stdout.strip()
        if row['tree'] != expected:
            print(f'plan: {row["unit"]} names {row["tree"]} and git names {expected}',
                  file=sys.stderr)
            return 1

    done = run(gap)
    if done.returncode != 1 or 'ready 3, missing 1, of 4' not in done.stdout:
        print(f'plan: the table answer exited {done.returncode}\n{done.stdout}', file=sys.stderr)
        return 1

    done = run(os.path.join(HERE, 'example.json'))
    if done.returncode != 0 or 'missing 0' not in done.stdout:
        print(f'plan: the example manifest exited {done.returncode}\n{done.stdout}', file=sys.stderr)
        return 1

    print('plan: a gap exits 1, a lock names the tree of every ready unit, and the example is whole')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
