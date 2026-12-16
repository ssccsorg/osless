#!/usr/bin/env bash
# Run the ORFS standard cell flow for one design in the OpenROAD image.
#
#   run.sh --designs DIR --source DIR --name NAME \
#          --config designs/sky130hd/NAME/config.mk --out results
#
# The image, platform, volume, and design configuration are the caller's. This
# file knows no design and no platform.
set -euo pipefail

designs=
source=
name=
config=
out=results
image=${ORFS_IMAGE:-openroad/orfs:latest}
volume=${ORFS_VOLUME:-osless_orfs}
platform=${ORFS_PLATFORM:-linux/amd64}
flow=/OpenROAD-flow-scripts/flow

usage() {
    echo "usage: run.sh --designs DIR --source DIR --name NAME \
--config PATH [--out DIR] [--image IMG] [--volume NAME] [--platform P]" >&2
    exit 2
}

fail() {
    echo "orfs: $1" >&2
    exit 1
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --designs) [ "$#" -ge 2 ] || usage; designs=$2; shift 2 ;;
        --source) [ "$#" -ge 2 ] || usage; source=$2; shift 2 ;;
        --name) [ "$#" -ge 2 ] || usage; name=$2; shift 2 ;;
        --config) [ "$#" -ge 2 ] || usage; config=$2; shift 2 ;;
        --out) [ "$#" -ge 2 ] || usage; out=$2; shift 2 ;;
        --image) [ "$#" -ge 2 ] || usage; image=$2; shift 2 ;;
        --volume) [ "$#" -ge 2 ] || usage; volume=$2; shift 2 ;;
        --platform) [ "$#" -ge 2 ] || usage; platform=$2; shift 2 ;;
        *) echo "orfs: unknown argument $1" >&2; usage ;;
    esac
done

[ -n "$designs" ] || usage
[ -n "$source" ] || usage
[ -n "$name" ] || usage
[ -n "$config" ] || usage

[ -d "$designs" ] || fail "no designs directory at $designs"
[ -d "$source" ] || fail "no source directory at $source"
command -v docker >/dev/null 2>&1 || fail "docker is not on PATH"

designs=$(cd "$designs" && pwd)
source=$(cd "$source" && pwd)
mkdir -p "$out"
out=$(cd "$out" && pwd)

echo "--- ORFS: $name at $config ---"
docker run --rm --platform "$platform" \
    -v "${volume}:${flow}" \
    -v "${designs}:${flow}/designs" \
    -v "${source}:${flow}/designs/src/${name}:ro" \
    "$image" bash -c "cd ${flow} && make DESIGN_CONFIG=${config}" \
    2>&1 | tee "$out/orfs.log" | tail -25

# The flow writes below the volume, not the binds: read the tree out so a
# report survives the container and the volume can be reused.
echo "--- ORFS: read the results out ---"
docker run --rm --platform "$platform" \
    -v "${volume}:${flow}" \
    -v "${out}:/out" \
    "$image" bash -c "cp -r ${flow}/results /out/ 2>/dev/null || true"

[ -d "$out/results" ] || fail "the flow left no results to read out"

echo "orfs: $out/orfs.log"
echo "orfs: $out/results"
