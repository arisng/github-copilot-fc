# Workflow Examples

> End-to-end walkthroughs for the shared worktree contract. Paths use `<repo>.worktrees`
> as the default sibling root; a repo manifest may override every default.

## Create a session worktree

```bash
git fetch origin
git merge --ff-only origin/main   # update integration branch

# Detached worktree first (works even with a dirty primary checkout)
git worktree add --detach ../<repo>.worktrees/feature-250715-login-redesign origin/main
cd ../<repo>.worktrees/feature-250715-login-redesign
git switch -c feature/250715-login-redesign

# Verify location and branch
git rev-parse --show-toplevel
git rev-parse --abbrev-ref HEAD
```

With the skill scripts (conventions from the repo manifest, if present):

```powershell
pwsh ~/.agents/skills/git-worktree/scripts/New-GitWorktreeSession.ps1 -IssueType feature -Slug login-redesign
```

## Keep up to date (rebase)

```bash
# Inside the worktree
git fetch origin
git rebase origin/main
```

With the script (stashes dirty tracked/untracked changes and restores them):

```powershell
pwsh ~/.agents/skills/git-worktree/scripts/Rebase-Worktree.ps1 -WorktreePath ../<repo>.worktrees/feature-250715-login-redesign
```

If conflicts occur, see [Resolve Conflicts During Rebase](#resolve-conflicts-during-rebase).

## Integrate a branch back

```bash
# 1. Update the primary checkout's integration branch
cd <primary-repo>
git fetch origin
git switch main
git merge --ff-only origin/main

# 2. Rebase the worktree branch onto latest integration
cd ../<repo>.worktrees/feature-250715-login-redesign
git rebase origin/main

# 3. Merge from the primary checkout
cd <primary-repo>
git merge --no-edit feature/250715-login-redesign

# 4. Push if the repository uses a pushed integration branch
git push origin main

# 5. Clean up
git worktree remove ../<repo>.worktrees/feature-250715-login-redesign
git worktree prune
git branch -d feature/250715-login-redesign
```

With the scripts:

```powershell
pwsh ~/.agents/skills/git-worktree/scripts/Rebase-Worktree.ps1 -WorktreePath ../<repo>.worktrees/feature-250715-login-redesign
pwsh ~/.agents/skills/git-worktree/scripts/Integrate-WorktreeBranch.ps1 -WorktreePath ../<repo>.worktrees/feature-250715-login-redesign
```

## Resolve conflicts during rebase

```bash
# Inside the worktree after `git rebase ...` reports conflicts
git status                      # see conflicted files
# edit each conflicted file, resolve markers
git add <resolved-file>
git rebase --continue
# To abandon:
git rebase --abort
```

Conflict-avoidance tips:

- **Integrate frequently** — short-lived branches rarely conflict.
- **Parallelize only unrelated areas** — integrate sequentially when branches touch the
  same files.
- **Communicate** when sharing hotspots.

## Work with multiple worktrees sequentially

```bash
git worktree add --detach ../<repo>.worktrees/feature-250715-feature-a origin/main
cd ../<repo>.worktrees/feature-250715-feature-a && git switch -c feature/250715-feature-a
# ... work, commit; move back to the primary checkout ...
cd <primary-repo>
git worktree add --detach ../<repo>.worktrees/feature-250715-feature-b origin/main
cd ../<repo>.worktrees/feature-250715-feature-b && git switch -c feature/250715-feature-b
# ... work, commit ...
# Integrate A first, then rebase B on top of the updated integration branch.
```

## Hotfix while mid-feature

```bash
# Create a hotfix worktree from the integration branch while feature work stays untouched
git worktree add --detach ../<repo>.worktrees/hotfix-login-timeout origin/main
cd ../<repo>.worktrees/hotfix-login-timeout
git switch -c hotfix/login-timeout
# ... fix, test, commit ...
cd <primary-repo>
git merge --no-edit hotfix/login-timeout
git push origin main
git worktree remove ../<repo>.worktrees/hotfix-login-timeout
git worktree prune
git branch -d hotfix/login-timeout
# Return to the feature worktree; state is exactly as left.
```

## Clean up and preserve evidence

Before removing a worktree, copy any gitignored QA media out of it and record it where the
repository wants evidence kept. Then:

```powershell
pwsh ~/.agents/skills/git-worktree/scripts/Remove-WorktreeSession.ps1 -Branch feature/250715-login-redesign -DeleteBranch
```
