# Safety Protocol

> Pre-action verification, recovery procedures, and decision rules for git worktree operations.
> Load this file when investigating misdirected work, errors, or when safety checks fail.

## Table of Contents

- [Pre-Action Verification](#pre-action-verification)
- [Wrong-Worktree Recovery](#wrong-worktree-recovery)
- [Handling Detached HEAD State](#handling-detached-head-state)
- [Accidental Worktree Removal](#accidental-worktree-removal)
- [Recovery from Pushed Mistakes](#recovery-from-pushed-mistakes)
- [Windows Directory Locks](#windows-directory-locks)

## Pre-Action Verification

Before every edit, build, test, or commit when worktrees exist:

1. **Are you inside the worktree?** `git rev-parse --show-toplevel` must resolve under
   the worktree path (for example `<repo>.worktrees/<folder>`), not under the primary
   checkout.
2. **Is the branch correct?** `git rev-parse --abbrev-ref HEAD` must show the task branch,
   not the integration branch.
3. **Is the commit target correct?** The same `--show-toplevel` check covers it.

> If ANY check fails: **Stop.** Do not add, commit, push, or merge. The primary checkout
> is **read-only** for session edits.

Shell state does not persist between tool calls; `cd` into the worktree in every command
rather than relying on an earlier command.

A repo can enforce the session/worktree binding automatically with
`scripts/Assert-WorktreeIdentity.ps1`: it reads `guards.identityEnv` from the effective
conventions manifest (default `EXPECTED_WORKTREE`) and refuses a commit whose worktree
root does not match. Unset means unguarded, so ordinary commits are unaffected.

## Wrong-Worktree Recovery

If edits or commits landed in the wrong location:

### Uncommitted changes in the wrong worktree

1. Stop. Do not push or merge.
2. Stash the misdirected changes in the wrong location:
   `git stash push -m "misplaced-changes-<date>"`.
3. `cd` to the correct worktree and `git stash pop`.
4. Resolve conflicts if any.
5. Confirm `git status --short` is clean and the branch is right.
6. Drop the stash in the wrong location only after the changes are confirmed applied.

### Committed changes in the wrong worktree (not pushed)

1. Note the commit hash (`git log --oneline -1`).
2. In the correct worktree, `git cherry-pick <commit-hash>`.
3. Verify it applied cleanly.
4. Back in the wrong worktree, reset the commit deliberately
   (`git reset HEAD~1 --soft` keeps changes staged; `--hard` discards them).

### Committed and pushed to the wrong branch

1. Stop. Do not force-push without explicit confirmation.
2. Notify the team.
3. Do not delete remote branches without explicit approval.

## Handling Detached HEAD State

If you are in detached HEAD (`git rev-parse --abbrev-ref HEAD` shows `HEAD`):

```bash
git switch -c <task-branch>
```

Detached HEAD can happen if the branch-creation step after `git worktree add --detach`
was skipped.

## Accidental Worktree Removal

Committed work survives: the branch and its commits still exist in the primary
repository. Recreate a working copy with `git worktree add <path> <branch>`. Uncommitted
work is gone unless it was stashed (`git stash list`).

Prevention: `git worktree lock <path>` protects a worktree from accidental removal;
`git worktree unlock <path>` removes the lock.

## Recovery from Pushed Mistakes

If a commit was pushed from the wrong worktree or branch:

1. **Do not force-push.** Forced pushes rewrite shared history.
2. `git revert <commit>` creates a new commit that undoes the mistake and is safe for
   shared branches.
3. Notify the team.

If a force-push is genuinely necessary (for example secret removal): confirm with the
team, coordinate a recovery window, and prefer `git push --force-with-lease`.

## Windows Directory Locks

A worktree folder may resist removal because another process holds a directory handle
(open editor window or tooling helper). The skill ships a Windows-only diagnostic and
cleanup helper:

```powershell
# Diagnose lockers only (dry run)
pwsh ~/.agents/skills/git-worktree/scripts/Resolve-WorktreeLocks.ps1 -Path <dir>

# Stop only reported lockers, then remove the directory
pwsh ~/.agents/skills/git-worktree/scripts/Resolve-WorktreeLocks.ps1 -Path <dir> -StopProcess -RemovePath
```

The helper uses Sysinternals Handle and reports the `winget` install command when it is
absent. On non-Windows hosts it refuses with a platform message.

### Renaming a worktree folder

A process with directory handles open (for example an editor opened on the worktree) makes
`git worktree move` and folder rename fail as "used by another process". Close that window
first. After a plain folder rename, run `git worktree repair <new path>` to point the
registration at the new location.
