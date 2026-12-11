# openroad/orfs

Runs the ORFS standard cell flow for one design in the OpenROAD image.

Needs docker. The image, the platform, the volume, the design configuration, and the source directory are the caller's, so this file names no design and no platform.

```
run.sh --designs designs --source ../rtl --name demo \
       --config designs/sky130hd/demo/config.mk --out results
```

`--designs` is the tree that holds `<platform>/<name>/config.mk` and is mounted at the flow's `designs/`. `--source` is the RTL directory and is mounted read only at the flow's `designs/src/<name>/`. `--config` is the path the flow's `make` reads, relative to the flow root.

Writes `orfs.log` and copies the flow's `results/` tree under `--out`. The volume keeps the build between runs; the copied tree is what survives a container.

It does not parse a report, render a GDS, or decide whether the design passes. Pairs with a host report reader for the figures a page cites.
