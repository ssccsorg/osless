# The community board

The community's labs on one surface, read from the volumes they produce. The board draws a lab's record with `skene` and adds no second model of the work: what a screen shows is read from the record the lab made.

This document is the standard. It states what a lab provides, how a record becomes a project, what a gate verdict cites, and which decisions were made and rejected. It leaves out the generator and the CI, which land after this standard is accepted. It defines no storage format: the volume is the public storage contract's, and the board reads it.

Evidence for every property below is in a public repository named beside it. A revision pin is a build input, so it is not restated here.

## The layers

| Layer | Owns | Component |
|---|---|---|
| device edge | the lab's own hardware | the record core, built `no_std` |
| volume | the portable record | coordinate-named files, a blob key, a format key |
| blackboard | identity and verification | `nexus` |
| service | writing and sealing | a write layer over `nexus`, on `Spin`/WASI at the edge |
| pane | the picture | `skene`, under the osless brand |
| source | the community's code | this repository |

A layer uses the one below it. The pane draws the blackboard and never the reverse; the blackboard verifies the volume and never trusts the lab.

## The volume is the portable artifact

A volume is a directory of literal files. The records are named by coordinate, one file a fact, an intent or a hint, with a `blob` key for large payloads and a `format` key for the version. Identity is the coordinate, not a hash. The medium is the source of truth and the index is rebuilt from it. A reader checks a record by recomputation, not by trusting the writer. The record core compiles for a host, for WASM, and for a microcontroller with no operating system.

Because the volume is a file tree, hosting it on object storage is the whole transport. Moving the volume transplants the board. There is no database to migrate and no service to stand up between the record and the picture.

The storage contract is `chthon`, and `nexus` carries the reference node that reads a volume by key and checks a record by recomputing its address. A consumer engine writes the same shape, so a volume written on one host is read on another.

## How a lab becomes a project

A topic lives at `labs/<lab>/<topic>/` and is its author's. The board reads the record the topic already writes and projects it onto the three kinds.

| The lab writes | The board reads |
|---|---|
| `expected` | a hint: the admissible outcome |
| `observed` | a fact: what was measured |
| `target`, `toolchain`, `commit`, `command` | provenance |
| the gate result | a chain: the intent, the claim, the produced fact |

The three kinds are the roles a record plays in one chain. They are not the states of a topic. A topic is a place on the board; the entries under it are facts, intents and hints, and a topic's progress is read from the chain: an intent with no claim is declared and not taken, one with a claim and no produced fact is in flight, one with a produced fact is closed.

A gate verdict cites three things: the gate commit, the lab commit, and the volume address. Two labs compare when they run the same gate, because the verdict bounds them to one instrument and one record.

Nothing disappears from the board.

- A lab with a committed volume is projected as a chain.
- A lab with only a record block is projected as a minimal chain, `expected` as the hint and `observed` as the fact.
- A lab with neither stays on the board as a place with no record, and the build prints its path.

## The build

| Role | What | Where |
|---|---|---|
| board picture | the `skene` bundle and the readings it imports | static hosting |
| data, verification, ingest | the record API, checked by recomputation | a `Spin`/WASI component |
| volumes | the literal file tree | object storage, by address |
| the device | the lab's own board | the record core, `no_std` |

The board bundle names the source commit and the volume manifest it was built from. A build of another commit is not served, so the site cannot show a board of a tree nobody reviewed.

Keeping the picture static is deliberate. The site serves files and runs no client code that reaches a volume; a volume is read where a person asks to see it, and the address is in the link.

## Why this arrangement

| Property | Mechanism |
|---|---|
| a hard subject becomes visual | one shared projection, many readings over it |
| the community does not fragment | one board, one topic a place, one gate for comparison |
| no vendor holds the record | the format and the pane are public; a deployment changes the brand and imports the pictures |
| one discipline reaches every project | the blackboard is public, so its hardening reaches all consumers through the contract |
| capability stays focused | a new lab is an adapter; a new picture is a package; neither changes the frame |
| work compounds | the marginal cost of a new lab or a new deployment is low |

The blackboard is public and pre-1.0. Maturity reaches a consumer when the consumer updates its pin, so propagation is a property of the update, not of the server. The one contract rule that keeps this safe is the blackboard's own: a change to a core contract first demonstrates the gap it closes.

## Decisions

The three kinds are chain roles, not topic states. Rejected: an unresolved topic as an intent and an in-progress topic as a fact, which maps a lifecycle onto a role and reads the chain wrongly.

The blackboard is `nexus`. Rejected: `tagma` as the blackboard, which is the address codec and not a board; and a new engine as the blackboard, which would duplicate the fabric. The write and seal layer sits over `nexus` and owns neither the model nor the picture.

The source is one repository and the volume data is external. Rejected: a separate repository for the generator, which gives up the comparison that one repository buys.

The pane is `skene` and stays static; data, verification and ingest are a separate edge component. Rejected: one server that draws and stores, which puts the record behind a service and the picture behind the same process.

The importer is copied and cited; the gate verifier is pinned and cited. This is the repository's own rule: a utility is copied and owned, a gate is run at a pinned commit and cited on both sides.

## What is verified, inferred, and open

Verified against the public trees:

- The record model, coordinate identity, recomputation, and the `no_std` target are `nexus`'s.
- A `skene` board can be drawn from a `nexus` volume, with the importer as the only path between the volume and the screen.
- A FIH blackboard runs on `Spin`/WASI with a key-value medium, and carries the fact, intent and hint endpoints.

Inferred, so marked rather than relied on:

- The licence of the coordinate library and the self-hosting position of `Spin` are read from their repositories and need confirmation.

Open:

- The scope of the write and seal layer: an early board stands on the reference node and a manual commit, so this can follow.
- The volume store: object storage under the contract, or the key-value medium the edge already uses.
- The cost of listing a prefix through a key-value medium that scans all keys; this is the first scaling limit.
- The licence of the projection rule: a record or an interface definition.
- A product name for the board beyond the osless brand.

## The one risk

Two engines can share a format and drift. The guard is one format contract and a conformance test: write a volume with one engine, read it with the other, and compare the coordinate and the blob. The family already checks claims this way, across channels and against golden anchors. This test is the condition that makes the volume portable in practice and not only by description.

## Licence

Documentation and records here are CC BY 4.0. The generator, when it lands, is Apache-2.0. An interface definition is CERN-OHL-P v2. See `LICENSING.md`.
