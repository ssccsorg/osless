# AI Agent Instructions

All code, text content, output, and comments must be written in English.

## Reasoning

- Limit inferences to given premises or widely verified facts; mark the boundary between fact and conjecture.
- Surface hidden assumptions, test logical coherence, and give the reasoning chain with its weaknesses and counterarguments.
- Separate analytic conclusions from value judgments and practical recommendations; keep the latter minimal and hedged.

## Writing

- Write for the reader the document is for: state the subject, what it does, what it does not cover, and the evidence. No account of process or plans.
- Do not use `---` between paragraphs, em dashes, numbered headings, or emojis. Minimize bold.
- Do not overuse articles. Drop the leading article in labels and list heads where English holds without it.
- Write every item of one list the same way.
- Avoid sequential enumerations like "Week 1, Week 2" and negated-affirmation pairs like "not A, B".
- A link or citation must resolve to something the tree still holds.

## Repository

Osless is a free-participation repository. A directory is yours once you create it.

```
labs/<lab>/<topic>/    one person or group, one directory per topic
tools/<function>/      shared tools, gates, and the toolbox image
libs/<library>/        shared source libraries
```

- `labs/<lab>/` is yours. Open a topic whenever you want; starting one needs no approval. Nobody edits another person's directory.
- The first topic you set becomes ours; once you set a boundary, you go to the end of it.
- Changes inside your directory auto-merge through `check`, the only required reviewer. Peer review is on your request.
- `tools/` and `libs/` are copied, not imported. Copy what you need into your directory, own that copy including its bugs, and cite the commit.
- A shared topic, tool unit, or library changes through its own pull request.
- `www/`, this file, and the root documents are shared: change them through their own pull request.
- A lab's build reads only from its own directory. A gate is not copied; it runs at a pinned commit and a verdict cites both sides.
- Make a result reproducible before it is impressive: one board or emulator, one observable behavior, one command, one output, and the exact point where it stopped.

## Site

`www/index.html` is the whole site: one file, inline CSS, no build, no client-side JavaScript. The deployed CSP sets `script-src 'none'`.

The deploy check requires `<!doctype html>`, forbids `<script`, and forbids any reference to LinkedIn.

The page is the summary; `README.md`, `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, and `LICENSING.md` carry the detail.

- Use "directory", not "room".
- Do not number list heads.
- Do not rank text with color, italics, or a second type scale.
- Do not state a technical absolute the page cannot verify. State the method or the observation.
- `https://space.osless.net/` is the skene projection over the lab directories. The header links to it as Lab Space.
- Use "lab space" for the projection. "Board" names physical hardware.

## Work

- Implement, review, apply feedback, build and test clean, commit, propose the next direction, then await a signal.
- Focus on the accuracy of the goal. Code pessimistically and critically.
- Do not generate unnecessary code. Produce only what is essential.
- Keep comments short, for non-obvious intent only.
- Do not use text characters to draw diagrams.
- Do not block on a sleep loop to watch a job. Ask for its status once and move on.
- When searching, exclude paths ignored by `.gitignore`. `labs-space/app/node_modules/` is vendored and large.
- `labs-space/app/skene` is a vendored dependency. Do not edit it; change the deployment instead.
- For a tracked symlink (`git ls-files -s` mode 120000), edit and stage the target file.

## Git

- Work on a branch.
- Commit as you work; when all work is done, push once, open a pull request, and enable squash auto-merge. `check` is the only required reviewer.
- PR title: `PR: {category}: {message}`.
- Do not merge a pull request manually.
- Commit message: `{category}: {message}`.
- Do not rewrite published history. Do not touch work that looks manually modified.

## Hardware

- A board that also drives an actuator is not an event source. Do not use a flight or motor controller as a witness.
- Do not flash a board whose firmware is unrelated to the task without explicit instruction.
- The event-path rule is in `docs/board.md`.

## Licensing

A contribution is accepted under the license of the path it touches. See `LICENSING.md`.
