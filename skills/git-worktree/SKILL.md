---
name: git-worktree
description: "Create, guard, inspect, rebase, integrate, and clean up isolated git worktrees from one shared repo-agnostic contract. A repo wires its own conventions through a committed .worktree-conventions.json manifest merged over skill defaults; this skill owns the manifest schema (.worktree-conventions.json), the pre-action identity guard, worktree naming and placement, safety protocol, integration, cleanup, lock recovery, and QA artifact preservation. USE FOR: 'worktree session', 'new worktree', 'create a worktree', 'parallel branches', 'clean up worktree', 'remove worktree', 'integrate worktree', 'rebase worktree', 'worktree status', 'EXPECTED_WORKTREE guard', '.worktree-conventions.json', 'worktree lock'. DO NOT USE FOR: reviewing or merging pull requests (use the consuming repository's own pull-request rules or skill) or drafting commits (use git-atomic-commit)."
metadata:
  version: 1.0.2
  author: arisng
user-invocable: true
---

# Git Worktree (shared contract + repo manifest)

A git worktree is a disposable working copy linked to the same repository; it lets a
session work on a branch without switching or stashing the primary checkout. This skill
publishes the **shared worktree contract** and lets each repository define its own
conventions in one committed manifest file.

## 0. Activate the repo conventions (mandatory first step)

The shared contract lives in `assets/default-conventions.json`. A repository adds one
file at its root, **`.worktree-conventions.json`**, containing only the keys that differ
from the defaults. The two are merged key-by-key (objects recurse, arrays and scalars
replace). **A repo with no manifest runs entirely on the defaults** — no setup is
required to start.

```powershell
# Print the effective manifest (defaults + repo overrides) as JSON
pwsh ~/.agents/skills/git-worktree/scripts/Get-WorktreeConventions.ps1

# Scaffold a manifest from the template (never overwrites without -Force)
pwsh ~/.agents/skills/git-worktree/scripts/New-WorktreeConventionsManifest.ps1
```

Resolution order for the manifest: `-ManifestPath` parameter, then the
`WORKTREE_CONVENTIONS_MANIFEST` environment variable, then
`<repo-root>/.worktree-conventions.json`. Unknown keys are refused. The field reference
is [references/conventions-manifest.md](references/conventions-manifest.md); manage it
with the helper scripts, not by editing defaults.

> **Repo commands below** use `<skill-folder>` = the folder holding this SKILL.md
> (`~/.agents/skills/git-worktree/` when installed) and
> `$worktreeScripts = ~/.agents/skills/git-worktree/scripts`. Every script reads the
> effective manifest, so a repo repo-convention is a data change — never a script fork.

---

## 1. Core model

```text
Primary repo (integration surface; read-only for session edits)
├── .git/
├── .worktree-conventions.json   ← optional repo manifest (overrides shared defaults)
└── .worktreeinclude             ← optional list of gitignored artifacts to mirror
    └── <configured worktree root>   ← default: ../<repo>.worktrees/ (a sibling, outside the repo)
        ├── feature-1234-slug/
        │   └── full working copy, own index, own branch
        └── bug-261226-slug/
            └── full working copy, own index, own branch
```

- **Primary checkout** = integration surface. Do not edit primary-checkout source during a
  session; create a worktree, work there, integrate, and clean up.
- **Worktree** = disposable working copy. Edit, build, test, and commit here.
- **One branch per worktree**; never share a branch across two worktrees.
- **Never nest a worktree inside the repo root.** A nested worktree causes build/restore
  stalls and Windows directory locks; the scripts refuse it when
  `safety.requireOutsideRepo` is true.

---

## 2. Default values in the shared contract

If the repository has no override for a key, the script uses these defaults:

| Concern | Default | Manifest key |
|---|---|---|
| Remote | `origin` | `remote` |
| Integration branch | `main` | `integrationBranch` |
| Worktree location | sibling `../{repo}.worktrees` | `worktreeRoot` |
| Issue type → branch type | Bug→`bug`, Feature→`feature`, Task→`task`, Theme→`theme` | `naming.issueTypes` |
| Shared worktree type | `theme` (shared worktree folder `theme-<id>-<slug>`) | `naming.sharedType` |
| Existing-issue branch | `<type>/<id>-<slug>` | `naming.issueBranchTemplate` |
| Date-derived branch | `<type>/<yyMMdd>-<slug>` | `naming.dateBranchTemplate` |
| Folder name | branch name with `/` → `-` | `naming.folderTemplate` |
| Shared worktree folder | `<type>-<id>-<slug>` | `naming.sharedFolderTemplate` |
| Outside-repo guard | on | `safety.requireOutsideRepo` |
| Verify base published | off (warn if ahead) | `safety.verifyBasePublished` |
| Identity guard env | `EXPECTED_WORKTREE` (unset = unguarded) | `guards.identityEnv` |
| Identity bypass | `ALLOW_UNVERIFIED_WORKTREE=1` | `guards.identityBypassEnv` / `identityBypassValue` |
| Merge mode | `Merge` (plain `git merge --no-edit`) | `integration.mergeMode` |
| Failed merge cleanup | abort | `integration.abortFailedMerge` |
| Remove after integrate | worktree + branch + prune | `integration.removeWorktree`, `deleteBranch`, `pruneAfterRemove` |
| Stale cleanup protections | `main`, `release/*`, `hotfix/*` | `cleanup.protectedBranches` |
| Bootstrap | none | `bootstrap.restoreCommand`, `buildCommand`, `commands` |

A repo overrides only what differs. For example a repo whose integration branch is
`develop`, whose test/build command is `task ax:build:fast`, and whose guard env keeps
its own name:

```json
{
  "integrationBranch": "develop",
  "naming": { "issueTypes": { "Bug": "bug", "Feature": "feature", "Task": "task", "Theme": "theme" } },
  "guards": { "identityEnv": "EXPECTED_WORKTREE", "identityBypassEnv": "ALLOW_UNVERIFIED_WORKTREE", "hooksPathWarning": true, "hooksInstallHint": "task git:hooks:install" },
  "integration": { "mergeMode": "Merge", "fetchBeforeMerge": true, "fastForwardTarget": true },
  "cleanup": { "protectedBranches": ["develop", "main", "release/*", "hotfix/*"] },
  "bootstrap": { "restoreCommand": "dotnet restore src/App.slnx", "buildCommand": "dotnet build src/App.slnx --no-restore --disable-build-servers --tl:off -v minimal" }
}
```

## 3. Naming and creation

Naming is template-driven. Tokens: `{type}`, `{id}`, `{date}`, `{slug}` (plus
`{branch}` / `{branch-dashed}` for folders).

| Use case | Default branch | Default folder |
|---|---|---|
| Existing issue `<n>` of type Feature | `feature/<n>-<slug>` | `feature-<n>-<slug>` |
| No existing issue (date `yyMMdd`) | `<type>/<yyMMdd>-<slug>` | `<type>-<yyMMdd>-<slug>` |
| Shared worktree `-WorktreeIssue <n>` | `<branchType>/<n>-<slug>` | `theme-<n>-<slug>` |
| `-Mode release` / `hotfix` | `release/<slug>` / `hotfix/<slug>` | `release-<slug>` / `hotfix-<slug>` |
| Explicit `-Branch "x/y"` | `x/y` | `x-y` |

### Create a worktree session

```powershell
# Existing issue (its native issue type names the branch): feature/<n>-<slug>
pwsh ~/.agents/skills/git-worktree/scripts/New-GitWorktreeSession.ps1 -Issue <n> -Slug <slug>

# No existing issue: <type>/<yyMMdd>-<slug>; -BaseRef defaults to integrationBranch
pwsh ~/.agents/skills/git-worktree/scripts/New-GitWorktreeSession.ps1 -IssueType bug -Slug <slug> -BaseRef develop

# Dry run: describe without creating; add -SkipRestore / -SkipBuild / -SkipBootstrap for fast creation
pwsh ~/.agents/skills/git-worktree/scripts/New-GitWorktreeSession.ps1 -IssueType task -Slug <slug> -WhatIf
```

- The worktree is created **detached from the fetched base first**, then the branch is
  created inside it, so a dirty primary checkout never leaks into the new session.
- Gitignored artifacts declared in `includeFile` are mirrored into the worktree.
  `.worktreeinclude` is line-based: a plain path copies one file; `dir:<path>` mirrors a
  whole gitignored directory (for example shared local secrets needed by the stack).
- Do not pass a remote-qualified base ref (`origin/develop`); the script resolves
  `<remote>/<BaseRef>` itself and refuses a doubled prefix with a clear message.
- An existing branch or worktree folder is refused; never reuse another session's
  worktree. If `git worktree list` shows a directory without a registered repository
  entry, it is stale — `git worktree prune` and create a fresh worktree.
- The branch creation guard is inside the script: the base must exist after fetch and
  the computed path must stay outside the repo root when configured.
- `-VerifyBaseline` (or `safety.verifyBasePublished`) additionally requires the base
  branch to exist locally and be published upstream and, with
  `safety.requireCleanBaselineWorktree`, refuses a dirty baseline worktree;
  `-RefuseAheadBaseline` / `safety.refuseAheadBaseline` refuses a baseline ahead of its
  upstream instead of warning.

> **Check status first:** `git worktree list` tells you whether this session already has
> a worktree. If it does, use it; a session never abandons its own worktree mid-change.

---

## 4. Guardrails (what the shared scripts enforce)

| Guard | Enforced by | Failure behavior |
|---|---|---|
| Worktree path outside repo root | `New-GitWorktreeSession.ps1`, `safety.requireOutsideRepo` | Refuses before creating anything. |
| Base ref plainly named | `New-GitWorktreeSession.ps1` | Refuses `origin/<base>` with the correct form. |
| One branch per worktree | creation + identity guard | Refuses an existing branch/folder. |
| Primary checkout read-only | identity guard + rules | A commit from a worktree the session did not create is refused (below). |
| Session identity gate | `Assert-WorktreeIdentity.ps1` | Rejects a commit from a different worktree than `$env:EXPECTED_WORKTREE`; unset = unguarded. Bypass `ALLOW_UNVERIFIED_WORKTREE=1` is deliberate and prints a warning. |
| Clean check before integrate/remove | integration scripts + `integration.requireClean` | Refuses dirty primary/worktree unless `-SkipCleanCheck` (integrate). |
| Failed merge leaves no half-merge | `Integrate-WorktreeBranch.ps1`, `integration.abortFailedMerge` | Runs `git merge --abort`, leaving target clean. |
| Stale-branch safety | `Remove-StaleWorktreeBranches.ps1` | Default dry run; never touches attached branches or `cleanup.protectedBranches`; merged branches delete via `-d`, patch-equivalent only after `git cherry` verification. |
| No forced removals by default | `Remove-WorktreeSession.ps1` | Refuses unmerged branch deletion without `-Force`. |

### Wire the identity guard into a repository's commit hook

`scripts/Assert-WorktreeIdentity.ps1` is a drop-in pre-commit step: it exits 0 when the
identity env var is unset (ordinary commits unaffected) and 1 when the current worktree
does not match the expected path. Wire it where the consumer repo runs commit hooks, for
example from `.githooks/pre-commit`:

```sh
# Replace the path with the repo's own guard location or invoke the installed script.
pwsh -NoProfile -NonInteractive -File "<path-to-skill>/scripts/Assert-WorktreeIdentity.ps1" || status=1
```

Set `guards.identityEnv`, `guards.identityBypassEnv` and `guards.identityBypassValue` in
the repo manifest to match existing hook conventions. Session creators set
`$env:EXPECTED_WORKTREE` to the worktree path (or a unique suffix) before committing; the
guard accepts an absolute path, a unique suffix, or the worktree folder name.

---

## 5. Pre-action safety protocol

Before every edit, build, test, or commit when worktrees exist, answer three questions:

1. **Inside the worktree?** `git rev-parse --show-toplevel` resolves under the worktree
   path (for example under `<repo>.worktrees/`), not the primary checkout.
2. **Correct branch?** `git rev-parse --abbrev-ref HEAD` shows the task branch, not the
   integration branch.
3. **Correct commit target?** The same `--show-toplevel` check covers it; if it points
   anywhere else, stop.

If any check fails: **stop**. Do not add, commit, push, or merge. Segment your commands:
shell state (including `cwd`) does not persist between tool calls, so `cd` into the
worktree in every command (or pass the worktree root explicitly). The full recovery
procedures — wrong-worktree recovery, detached HEAD, accidental removal, pushed mistakes —
are in [references/safety-protocol.md](references/safety-protocol.md).

---

## 6. Common operations

| Operation | Command |
|---|---|
| List worktrees | `git worktree list` |
| Status + branch + issue refs | `pwsh ~/.agents/skills/git-worktree/scripts/Get-WorktreeStatus.ps1` (`-OutputFormat table`, `-OutputFormat porcelain`, `-BaseRef <ref>`) |
| Scoped read/search inside a worktree | `pwsh ~/.agents/skills/git-worktree/scripts/Get-WorktreeContent.ps1` with `-Action` set to `Status`, `Files`, `Read`, or `Search` and `-Worktree <path>` |
| Rebase worktree onto latest integration | `pwsh ~/.agents/skills/git-worktree/scripts/Rebase-Worktree.ps1 -WorktreePath <path>` (stash/restore automatic) |
| Rebase dirty current branch onto upstream | `pwsh ~/.agents/skills/git-worktree/scripts/Rebase-DirtyBranchToRemote.ps1` |
| Integrate locally | `pwsh ~/.agents/skills/git-worktree/scripts/Integrate-WorktreeBranch.ps1 -Branch <branch>` (or `-WorktreePath <path>`) |
| Remove a worktree | `pwsh ~/.agents/skills/git-worktree/scripts/Remove-WorktreeSession.ps1 -Branch <branch>` (`-DeleteBranch` also deletes the branch; `-Force` only deliberately) |
| Preview/delete stale branches | `pwsh ~/.agents/skills/git-worktree/scripts/Remove-StaleWorktreeBranches.ps1` (preview) ... `-Apply` (delete) |
| Resolve Windows directory locks | `pwsh ~/.agents/skills/git-worktree/scripts/Resolve-WorktreeLocks.ps1 -Path <dir>` (`-StopProcess`, `-RemovePath`) |
| Rebase after landing | `Rebase-Worktree.ps1` onto the integration branch; then re-run the repo's verification gate |

### Local integration workflow

When landing locally instead of through a pull request, rebase first, then integrate:

```powershell
# 1. Rebase branch onto the latest integration branch (stash/restore automatic)
pwsh ~/.agents/skills/git-worktree/scripts/Rebase-Worktree.ps1 -WorktreePath <worktree-path>

# 2. Merge using integration.mergeMode, remove the worktree, and delete the branch
pwsh ~/.agents/skills/git-worktree/scripts/Integrate-WorktreeBranch.ps1 -WorktreePath <worktree-path>
```

The rebase stays a separate explicit step because it rewrites commit SHAs and may require
conflict resolution. Pick one landing route and stay on it: local integration or a PR
route owned by the repository. Do not push a PR from a branch another session is
integrating locally.

### QA evidence and binary artifacts

Tracked files survive a merge automatically. Gitignored evidence (screenshots, videos,
logs, compiled outputs) does **not**; before removing a worktree, copy it to a persistent
location (`qa.evidencePaths` in the manifest) and upload where the repository records
evidence (`qa.preservationHint`). See [references/qa-evidence.md](references/qa-evidence.md).

### Windows directory locks

A worktree can resist removal because a process still holds a directory handle (an open
editor or tooling helper). Diagnose the lockers with `Resolve-WorktreeLocks.ps1 -Path
<dir>`, then stop only the reported processes (`-StopProcess`) and/or remove the directory
(`-RemovePath`). The script uses Sysinternals Handle and reports the `winget` install
command when absent; it is Windows-only. See
[references/safety-protocol.md](references/safety-protocol.md#windows-directory-locks).

### Rebase conflicts

If rebase conflicts occur, the scripts stop and leave the worktree in the normal rebase
conflict flow: resolve files, `git add <resolved-file>`, `git rebase --continue`; or
`git rebase --abort` to return to the pre-rebase state. An interrupted stash restore is
reported while keeping the stash entry so local work is never lost.

### Compare with native git

Every operation is reproducible with plain git; the scripts exist to enforce the shared
contract, the repo manifest, and safety checks consistently. Prefer the scripts when
performing the repeated lifecycle, and use native git for one-off inspection.

---

## 7. Script reference

| Script | Purpose |
|---|---|
| `Get-WorktreeConventions.ps1` | Print effective conventions (defaults + repo manifest). |
| `New-WorktreeConventionsManifest.ps1` | Write the repo manifest template (`-PrintOnly`, `-Force`), refusing to overwrite. |
| `Assert-WorktreeIdentity.ps1` | Commit-time identity guard for the session's worktree. |
| `New-GitWorktreeSession.ps1` | Create a detached worktree from the fetched base, mirror gitignored artifacts, optionally bootstrap, then create the branch. |
| `Integrate-WorktreeBranch.ps1` | Fetch/update target, merge using the configured mode, abort failed merges, remove worktree and branch. |
| `Remove-WorktreeSession.ps1` | Remove a registered worktree, optionally delete a merged branch. |
| `Get-WorktreeStatus.ps1` | JSON/table/porcelain worktree inventory and comparison to the base ref. |
| `Get-WorktreeContent.ps1` | Status, file listing, bounded reads, and search inside one worktree. |
| `Rebase-Worktree.ps1` | Safe stash → fetch → rebase → restore for one worktree. |
| `Rebase-DirtyBranchToRemote.ps1` | Rebase the current dirty branch onto its remote upstream. |
| `Remove-StaleWorktreeBranches.ps1` | Dry-run or delete merged/patch-equivalent unprotected branches. |
| `Resolve-WorktreeLocks.ps1` | Diagnose/stop Windows lockers and optionally remove a directory. |

Each script prints `--help` usage through PowerShell comment-based help, and accepts
`-RepoRoot` and `-ManifestPath` where applicable. `scripts/WorktreeConventions.ps1` is the
shared library (dot-sourced; not invoked directly).

## 8. Errors and recovery

| Symptom | Cause | Fix |
|---|---|---|
| `already exists` for branch or folder | Another session or stale worktree owns that name | Pick a new slug, or remove the stale registration with the lifecycle script — never edit another session's worktree. |
| `Base ref ... does not exist` | Wrong/incomplete base or fetch failed | Check `remote`, `integrationBranch`, fetch the remote, verify the remote-tracking ref. |
| `Worktree path resolves INSIDE the repo root` | Misconfigured `worktreeRoot` | Place worktrees outside the repo (default sibling `<repo>.worktrees`); nested worktrees are refused by design. |
| Identity guard `REJECTED` | Committing from a worktree other than `$EXPECTED_WORKTREE` | Move to this session's own worktree, or deliberately bypass with the configured env var. |
| Merge failed and was aborted | Conflict or repo hook rejected the merge subject | Fix the cause; target branch is unchanged. |
| `worktree remove` fails on Windows | Directory handle held open | Use `Resolve-WorktreeLocks.ps1`, then retry removal. |
| Stash pop conflicted after rebase | Working changes collided with rebased commits | Resolve in the worktree and `git stash pop`; the script keeps the stash entry. |
| `git worktree list` shows a stale path | Folder moved/removed without `git worktree repair/prune` | Close editors/windows on the folder; `git worktree repair <new path>` after rename, or `git worktree prune` after removal. |
