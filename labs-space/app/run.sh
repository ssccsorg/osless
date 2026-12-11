#!/bin/sh
# Bring the viewer up: the frame, its packages, the lab space, and the dev server.
set -eu
cd "$(dirname "$0")"

node tools/frame.mjs
if [ ! -d node_modules ]; then
  npm install
fi
make -C .. space
exec npm run dev
