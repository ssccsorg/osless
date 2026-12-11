#!/bin/sh
# Bring the lab space up on this machine.
#
# It checks the tools, fetches the frame at its pinned commit, installs the app's packages, renders the
# lab space from labs/, and serves it. Requires git, node 20 or newer, npm, python3, and make.
set -eu
cd "$(dirname "$0")"

say() { printf '%s\n' "$*"; }
need() {
  if ! command -v "$1" >/dev/null 2>&1; then
    say "missing $1; install it first"
    exit 1
  fi
}

need git
need node
need npm
need python3
need make

say "the frame"
node app/tools/frame.mjs

if [ ! -d app/node_modules ]; then
  say "the app's packages"
  ( cd app && npm install )
fi

say "the lab space"
make space

mode="${1:-dev}"
case "$mode" in
  dev)
    say "serving at http://localhost:5296/ (ctrl-c to stop)"
    cd app && exec npm run dev
    ;;
  build)
    ( cd app && npm run build )
    say "built into labs-space/app/dist"
    ;;
  preview)
    ( cd app && npm run build )
    say "serving the build at http://localhost:5297/ (ctrl-c to stop)"
    cd app && exec npm run preview
    ;;
  *)
    say "usage: $0 [dev|build|preview]"
    exit 2
    ;;
esac
