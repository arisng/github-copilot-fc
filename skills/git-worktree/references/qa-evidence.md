# QA Evidence and Binary Artifact Preservation

> Preserve gitignored binary artifacts from worktree sessions before cleanup.

## Overview

Worktree sessions often produce gitignored artifacts (screenshots, videos, compiled
outputs, test reports, logs) that git does not track. They are removed with the worktree
unless copied elsewhere first.

## Preservation strategy

### Tracked files

Files committed in the worktree survive through the merge; no extra step is needed.

### Gitignored binary artifacts

Before merging/removing a worktree, copy gitignored evidence to a persistent location.
Conventional directories are declared in the conventions manifest (`qa.evidencePaths`;
defaults `qa/` and `evidence/`). Use native tools or your repository's own upload command
to keep the evidence durable; the manifest's `qa.preservationHint` can name the repo's
convention.

```bash
# Example: copy gitignored evidence from a worktree into the primary repo's evidence area
cp -r ../<repo>.worktrees/<worktree-folder>/evidence/* ./evidence/
```

When your repository records QA evidence on an issue or PR, upload or attach it before
removal; a link to a file inside the worktree is not durable.

### CI/CD integration

Binary files are typically gitignored. Use your project's artifact management or CI
system to store them permanently.

> Git worktrees cannot preserve untracked binary artifacts automatically; it requires an
> explicit copy or upload before removal.
