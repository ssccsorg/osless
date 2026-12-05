# Contributing

Branch, open a PR, let the check pass, and merge it yourself. There is no review gate.

1. Create a branch. Do not push to `main`.
2. Make the change. Edit `www/index.html` and `www/manifest.txt` together.
3. Open a PR against `main`. The `check` job runs on every PR.
4. Merge with squash, or enable auto-merge, once the check is green. The branch is deleted after merge.

After opening the PR, enable auto-merge:

```
gh pr merge --auto --squash --delete-branch
```

GitHub merges when the check passes. Two tiers.

| Path | Barrier |
|---|---|
| `labs/<you>/` | none. No approval is required, and a failed experiment belongs in the record. |
| `core/`, `.github/` | the owner's review, plus the evidence `core/README.md` requires. |

Workflow and CODEOWNERS changes need the owner's review. Everything else can self-merge.

A lab promotes material to `core/` in a separate pull request, with the
measurement that justifies it.

Write access is required to merge. If you contribute regularly, ask for it. Until then, open the PR and a maintainer will merge it.

Work goes in one folder per person and one per topic under `labs/`. Nothing else is required. Keep the site dependency-free: no scripts, no build step, no external assets. The CSP sets `script-src 'none'`.
