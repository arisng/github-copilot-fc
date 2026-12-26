# Conventions manifest schema (git-worktree skill)

A repository opts into its own worktree conventions by committing one JSON file at
the repo root: **`.worktree-conventions.json`**. The skill's
`assets/default-conventions.json` is the shared contract; the repo manifest is a
partial override merged over it key-by-key (objects recurse, arrays and scalars
replace). A repository with no manifest runs entirely on the defaults.

- The effective manifest is resolved by `scripts/Get-WorktreeConventions.ps1` and
  by every script in `scripts/`.
- An explicit path overrides the default: pass `-ManifestPath`, or set the
  `WORKTREE_CONVENTIONS_MANIFEST` environment variable.
- Unknown keys are refused, so a typo cannot silently do nothing.
- Manage the file with `scripts/New-WorktreeConventionsManifest.ps1` (template
  in `assets/worktree-conventions.template.json`); the script never overwrites
  an existing manifest without `-Force`.

## Top-level fields

| Key | Default | Meaning |
|---|---|---|
| `schemaVersion` | `1` | Manifest generation. Only `1` is accepted. |
| `remote` | `origin` | Remote used for fetch, remote-tracking refs and the base ref. Empty string means local-only (no fetch). |
| `integrationBranch` | `main` | Default target branch and base for new worktrees. |
| `worktreeRoot` | `../{repo}.worktrees` | Where worktree folders live, relative to the repo root or absolute. `{repo}` expands to the repo directory name. Scripts refuse a computed path inside the repo root when `safety.requireOutsideRepo` is true. |
| `includeFile` | `.worktreeinclude` | Line-based list of gitignored artifacts mirrored into a new worktree: plain paths copy files, `dir:<path>` mirrors directories. Empty disables copying. |

## `naming`

| Key | Default | Meaning |
|---|---|---|
| `dateFormat` | `yyMMdd` | Date token format for date-derived names. |
| `issueTypes` | `{Bug: bug, Feature: feature, Task: task, Theme: theme}` | Native issue type name to branch-type token map. Add the repository's own type vocabulary here. `Get-IssueNativeType` reads these keys. |
| `sharedType` | `theme` | The type token that identifies a shared worktree (`naming.sharedType` must be one of the `issueTypes` values). |
| `defaultType` | `feature` | Mode used when no `-Mode` is supplied for non-issue work. |
| `modeTemplates` | feature/fix/bug/task -> `{type}/{date}-{slug}`, experiment -> `experiment/{slug}`, release -> `release/{slug}`, hotfix -> `hotfix/{slug}` | Branch templates per `-Mode`, using `{type}`, `{date}`, `{slug}`. |
| `issueBranchTemplate` | `{type}/{id}-{slug}` | Branch template for an existing issue (also chain links). Tokens: `{type}`, `{id}`, `{date}`, `{slug}`. |
| `dateBranchTemplate` | `{type}/{date}-{slug}` | Branch template for date-derived work (no issue). |
| `folderTemplate` | `{branch-dashed}` | Folder name below `worktreeRoot`, derived from branch name with `/` replaced by `-`. |
| `sharedFolderTemplate` | `{type}-{id}-{slug}` | Folder for shared worktrees named by `-WorktreeIssue`; the branch still uses `issueBranchTemplate`. |

## `safety`

| Key | Default | Meaning |
|---|---|---|
| `requireOutsideRepo` | `true` | Refuse a computed worktree path inside the repo root. |
| `primaryCheckoutReadOnly` | `true` | Documented lifecycle rule: edits, builds, tests and commits happen in the worktree. |
| `verifyBasePublished` | `false` | Require the baseline branch to exist locally and remotely before cutting a worktree. |
| `requireCleanBaselineWorktree` | `false` | Refuse to cut from a baseline whose registered worktree has uncommitted changes. |
| `refuseAheadBaseline` | `false` | Refuse (instead of warn) when the baseline has commits its upstream does not. |

## `guards`

| Key | Default | Meaning |
|---|---|---|
| `identityEnv` | `EXPECTED_WORKTREE` | Environment variable naming the worktree root this session is allowed to commit from. Unset means unguarded. |
| `identityBypassEnv` | `ALLOW_UNVERIFIED_WORKTREE` | Environment variable that deliberately bypasses the identity guard. |
| `identityBypassValue` | `1` | Value of `identityBypassEnv` that bypasses the guard. |
| `hooksPathWarning` | `false` | Warn at session creation when `core.hooksPath` is unset. No warning is emitted when false. |
| `hooksInstallHint` | `null` | Command printed with that warning, for example a repo hook install task. |
| `creationHint` | script invocation with `-IssueType` and `-Slug` | Command shown by the identity guard when it rejects a commit. |

`guards` is where a repository's existing hook surface is wired to the shared
identity check. A repo that wires `Assert-WorktreeIdentity.ps1` into its
pre-commit hook can keep its existing `EXPECTED_WORKTREE` variables without
renaming anything.

## `integration`

| Key | Default | Meaning |
|---|---|---|
| `mergeMode` | `Merge` | One of `Merge`, `NoFastForward`, `FastForwardOnly`. Used by `Integrate-WorktreeBranch.ps1`. |
| `abortFailedMerge` | `true` | Abort a merge that fails (conflict or hook rejection) so the target is not left half-merged. |
| `requireClean` | `true` | Refuse integration when primary checkout or worktree has uncommitted changes. |
| `fetchBeforeMerge` | `true` | Fetch the remote before integrating. |
| `fastForwardTarget` | `true` | Fast-forward the target branch to the remote-tracking ref before merging. |
| `removeWorktree` | `true` | Remove the worktree after a successful merge. |
| `deleteBranch` | `true` | Delete the merged local branch after removal. |
| `pruneAfterRemove` | `true` | Run `git worktree prune` after removal. |

## `cleanup`

| Key | Default | Meaning |
|---|---|---|
| `protectedBranches` | `["main", "release/*", "hotfix/*"]` | Branch patterns never reported/deleted by `Remove-StaleWorktreeBranches.ps1`. |
| `deletePatchEquivalent` | `true` | Treat branches whose commits are all patch-equivalent to the integration branch as stale (after a squash/rebase landing). |

## `qa`

| Key | Default | Meaning |
|---|---|---|
| `evidencePaths` | `["qa/", "evidence/"]` | Gitignored paths a repo conventionally uses for QA evidence; copy or upload them before removing a worktree. |
| `preservationHint` | Copy suggestion | Wording shown by helpers/docs for evidence preservation. |

## `bootstrap`

| Key | Default | Meaning |
|---|---|---|
| `restoreCommand` | `null` | Command run in the new worktree when `-SkipRestore` is not passed. `null` skips restore. |
| `buildCommand` | `null` | Command run when `-SkipBuild` is not passed. `null` skips build. |
| `commands` | `[]` | Extra commands run in order during creation. All commands run inside the worktree; output is logged to `tmp/worktree-build.log`. |

## Tokens

- `{type}`: branch-type token, lowercased
- `{id}`: issue number, or the formatted date in date-derived modes
- `{date}`: date in `naming.dateFormat`
- `{slug}`: validated slug, with `-{session}` appended when `-SessionId` is given
- `{branch}`: resolved branch name
- `{branch-dashed}`: resolved branch name with `/` and `\` replaced by `-`

Unresolved tokens fall back to `{branch-dashed}` for folders and raise an error
for branches.
