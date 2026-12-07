# AI Agent Instructions

All code, text content, output, and comments must be written in English.

## Reasoning Constraints

- Limit all inferences to given premises or widely verified facts; when uncertain, explicitly mark the boundary between fact and conjecture.
- Deconstruct claims, surface hidden assumptions, evaluate logical coherence, and consider alternatives. Every suggestion must be accompanied by a reasoning chain that exposes potential weaknesses and counterarguments.
- Explicitly label analytic conclusions vs. value judgments/practical recommendations. Keep the latter minimal and hedged.

## Markdown Format

- Do not use `---` between paragraphs. A horizontal rule is allowed only directly before a final reference or license section.
- Minimize bold. Use it only to highlight the single most critical point in the entire document.
- Do not use em dashes.
- Do not prefix headings with numbers; use plain headings.
- Do not overuse articles. Drop the leading article in labels, list heads, row keys, table terms, and figure labels where English holds without it.

## Documentation Guidelines

- Write for the reader the document is for, not as a report back to the team: no account of what was received, attempted, or is planned next, and no confession of process. State the subject, what it does, what it does not cover, and the evidence.
- Do not restate a count or value that the implementation defines. State the invariant and link to the source.
- Do not put emojis.
- Write every item of one list the same way.
- Avoid sequential enumerations like "Week 1, Week 2". Use numbered experiments, phases, or milestones instead.
- Avoid negated-affirmation pairs ("not A, B"). Express logic directly through affirmative, sequential, or conditional structures.
- A link or citation must resolve to something the tree still holds.

## Site copy

`www/index.html` is the whole site: one file, inline CSS, no build, no client-side JavaScript. The deployed CSP sets `script-src 'none'`, so nothing in the page can execute.

The deploy check enforces three rules:

- `<!doctype html>` is present.
- No `<script`.
- No reference to LinkedIn.

The page is the summary. `README.md`, `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, and `LICENSING.md` carry the detail.

Use "directory", not "room". A directory is the ownership boundary and the mechanism.

Do not number list heads. Use neutral heads.

Do not rank text with color, italics, or a second type scale. One text hierarchy.

Do not state a technical absolute that the page cannot verify. State the method or the observation.

An in-page anchor may preview its section on hover. The preview duplicates the section text; edit both copies together.

`https://space.osless.net/` is the skene board over the lab directories. The header links to it as Lab Space.

## The model

```
labs/<lab>/<topic>/    one person or group, one directory per topic
libs/<function>/       a shelf, one directory per function
```

`labs/<lab>/` is yours. Each topic under it is a directory you create and answer for. Starting one needs no approval, and nobody edits another person's directory.

`libs/` is copied, not imported. Take what you need into your directory, own that copy including its bugs, and cite the commit it came from.

A lab's build reads only from its own directory. Nothing outside is an input, so a change elsewhere cannot silently alter a result.

A gate is not copied. A lab that edits its own verifier can pass itself, so a gate runs at a pinned commit and a verdict cites both sides.

## Code

- Implement, review, apply feedback, build and test clean, commit, propose the next direction, then await a signal.
- Focus on the accuracy of the goal.
- Code as pessimistically and critically as possible.
- Do not generate unnecessary code. Produce only what is essential for the goal.
- Do not use text characters to draw diagrams in code comments.
- Keep comments short: one or two lines, only to explain non-obvious intent, constraints, or tradeoffs. Do not restate the code.
- Do not block on a sleep loop to watch a job. Ask for its status once, report the run's address or the failing line, and move to the next step.
- When exploring the folder structure or searching files, exclude paths ignored by `.gitignore` to save tokens. `board/app/node_modules/` is vendored and large.
- `board/app/skene` is a vendored dependency. Do not edit it; change the deployment instead.
- For a tracked path that is a symlink (`git ls-files -s` mode 120000), edit and stage the target file, never the link.

## Git

- Do not push.
- Do not merge a pull request or any branch.
- When starting a new task subject:
    1. Create a GitHub issue, add relevant labels, then link the branch that will contain the work.
    2. Create a branch as `{issue-number}-{subject-alphabetic-words-with-dashes}`.
- PR title: `PR: {category}: {message}`. Include `#{issue}` after the category in PR branches; omit it on `main`.
- Commit message: `{category}: {message}`. Include `#{issue}` after the category in PR branches; omit it on `main`.
- Do not test by pushing to GitHub.
- Do not touch work that looks manually modified.
- Keep `check` green. A merge to `main` publishes `www/` through Cloudflare Pages.
- Do not rewrite published history.

## Hardware

- A board that also drives an actuator is not an event source. Do not use a flight or motor controller as a witness.
- Do not flash a board whose firmware is unrelated to the task without explicit instruction.
- The event-path rule is in `docs/board.md`.

## Licensing

A contribution is accepted under the license of the path it touches. See `LICENSING.md`.
