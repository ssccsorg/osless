# container

Checks a topic's `container/compose.yaml` against the isolation rules.

A topic that runs its experiment in a container states it in one compose project beside its code:

```
labs/<lab>/<topic>/container/compose.yaml
```

The rules the check enforces:

- the project is named `<lab>-<topic>`
- every service runs a stage of the toolbox image, `ghcr.io/ssccsorg/osless/toolbox:<stage>`,
  or `osless/toolbox:<stage>` when set through `OSLESS_IMAGE`, or a digest
- the network is none
- no host path outside the topic directory is mounted
- a published port, if any, binds to `127.0.0.1`

Run it from the topic:

```
python3 tools/check_container.py container/compose.yaml <lab> <topic>
```

A topic copies this tool beside its code and cites the commit it came from.
