// Fetch the frame at the pinned commit into ./skene.
//
// The frame is fetched rather than vendored: a deployment that edits the frame is a second
// frame, and the board reads from the one implementation. SKENE_REPO names another source,
// which is how a checkout at hand is used in place of the network.
import { execFileSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const APP = join(HERE, '..');
const SKENE = join(APP, 'skene');
const REPO = process.env.SKENE_REPO ?? 'https://github.com/ssccsorg/skene';
const PIN = '3433d71020351c3e1d6dd899bce03013a7befc63';

function git(args, cwd) {
  execFileSync('git', args, { cwd, stdio: 'inherit' });
}

if (!existsSync(join(SKENE, '.git'))) {
  git(['clone', REPO, SKENE], APP);
}
git(['fetch', 'origin', PIN], SKENE);
git(['checkout', '--detach', PIN], SKENE);
console.log(`skene at ${PIN}`);
