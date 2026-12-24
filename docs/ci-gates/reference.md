# CI Gates Reference

Two lanes gate this repository: the **local** lane (git hooks and go-task on a
developer machine) and the **cloud** lane (GitHub Actions on GitHub). Both lanes
run the same implementation, `scripts/workspace/workspace-check.ps1`, in one of
three modes. The lane decides *when* a mode runs and *what its verdict costs*;
the mode decides *which checks run*.

## Overview

| | Local lane | Cloud lane |
|---|---|---|
| Entry points | `.githooks/commit-msg`, `.githooks/pre-commit`, `.githooks/pre-push`, `task lint`, `task check` | `.github/workflows/ci.yml` (runs `task check`) |
| Runs on | developer machine | `ubuntu-latest` runner |
| Enforcement | blocks the commit/push via hook exit code | posts a check run on the push/PR; `main` is not branch-protected (verified 2026-11-21), so a red run does not block by itself |
| Availability | opt-in per clone (`task hooks:install`); each hook skips cleanly when `pwsh` is missing | every push to `main` and every pull request |

The boundary in one sentence: **commit-msg ⊂ pre-commit ⊂ pre-push ⊂ `task check` = CI** —
each gate is a strict superset of the one before it, and the cloud lane runs
the exact command (`task check`) that defines the full local gate.

**Do not run `task check` by hand as a pre-flight.** `pre-push` runs the same
suite on the tree you are about to push, so a manual full run duplicates it.
Use `task lint` (~8 s) to check before committing, and reserve a manual
`task check` for debugging a pre-push failure or for the advisory `waza check`
the push deliberately skips.

## Modes of workspace-check.ps1

| Mode | Switch | Invoked by | Checks run |
|---|---|---|---|
| Quick | `-Quick` | `task lint`, `.githooks/pre-commit` | Markdown lint, Consistency, PowerShell lint, Issue tree, Skill version bump |
| Push | `-SkipAdvisoryWaza` | `.githooks/pre-push` (prints a banner first, then runs) | full suite minus advisory `waza check`; **3–6 min**, pytest and Pester dominate |
| Full | (none) | `task check` (and `task` with no args), CI | full suite |

## Boundary matrix

| Check | pre-commit (Quick) | pre-push (Push) | `task check` / CI (Full) |
|---|---|---|---|
| Markdown lint | yes | yes | yes |
| Consistency | yes | yes | yes |
| PowerShell lint | yes | yes | yes |
| Issue tree | yes | yes | yes |
| Skill version bump | yes | yes | yes |
| waza pin parity | — | yes | yes |
| waza check (advisory) | — | — | yes |
| Supply chain | — | yes | yes |
| Eval preflight | — | yes | yes |
| Skill tests (pytest) | — | yes | yes |
| Skill tests (Pester) | — | yes | yes |

Each check's full description lives in the `.DESCRIPTION` header of
`scripts/workspace/workspace-check.ps1` — that header and this matrix must be
updated together when a check is added, moved between modes, or retired.

The **Skill version bump** step dogfoods the standard this factory publishes as
`skills/skill-lint-setup`: the gate scripts are installed at
`scripts/validate_skill_frontmatter.py` and `scripts/check_skill_version_bump.py`,
exactly as a consumer repo receives them, and `task lint:skills` runs the pair
directly. It compares `HEAD` against `merge-base(origin/main, HEAD)` and fails any
skill whose files changed while `metadata.version` did not move; a changed
repo-level skill that omits `metadata.version` is skipped with an explicit
`[SKIP]` line. The `-Quick` lane
inherits it, so a skill edit that forgets the bump can no longer reach a commit.

The **Consistency** lane also compares the manifest key table
(`skills/issue-tracking/references/manifest-schema.md`) against the keys
`issue-tracker-init.ps1` actually emits, via
`scripts/workspace/check-manifest-keys.ps1`; a key in one and not the other is a
FAIL in both directions. `SKILL.md` is deliberately not compared — it delegates
the table by reference.

The **Issue tree** lane runs `issue-tree.ps1 -Check` then
`render-issue-tree.ps1 -Check` for the configured tracker (also available as
`task lint:issues`). Both are offline and fast: the first is structural
self-consistency of the committed snapshot, the second byte-compares
`.issues/tree.html` against it plus the template fingerprint. In `github` mode
a plain `issue-tree.ps1` run is a pointer no-op, so the gate never uses it.

## Priority convention

One scale, two spellings, mapped 1:1: the local issue store carries
`priority: P0`–`P3` in frontmatter, and GitHub Issues carries the matching
`priority:P0`–`P3` label (`P0` = most urgent, unlabeled = `none`). Both ends
validate against the same four values, and `.issues/README.md` documents the
mapping; a triage that changes one must change the other or the tree view and
the store will disagree.

## Severity semantics

- **WARN** = ratchet-pending legacy backlog; never blocks in any gate, in either
  lane. A `waza check` exit 2 is always classified WARN.
- **FAIL** = a structural rule that is green today; blocks wherever the check
  runs. `workspace-check.ps1` exits 1 on any FAIL, and the hooks propagate that
  exit code to block the commit or push.
- A check that does not run in a mode cannot block that mode (the `—` cells
  above), regardless of its result elsewhere.

## Local gates

| Gate | Trigger | Mode | Blocks |
|---|---|---|---|
| `.githooks/commit-msg` | `git commit`, after the message is written | message validation (`check-commit-message.ps1`) | the commit |
| `.githooks/pre-commit` | `git commit` | Quick | the commit |
| `.githooks/pre-push` | `git push` (banner prints first) | Push | the push |
| `task lint` | manual | Quick | nothing (exit code only) |
| `task check` | manual; default task | Full | nothing (exit code only); this is also the CI command |
| `task check:linux` | manual | Pester suites in a Linux container | nothing (exit code only); see Coverage constraints |

`commit-msg` validates the subject against `.github/git-scope-constitution.md`:
the type must be approved and non-deprecated, and the scope must be one that
type lists. Git-generated messages (merge, revert, fixup!) pass through.

Git runs `pre-commit` **before** `commit-msg`, so a wrong `type(scope)` is
rejected last — after the ~8 s Quick suite has already passed. Catch it earlier
by writing the subject first, or check it directly in under a second:

```powershell
pwsh -NoProfile -File scripts/workspace/check-commit-message.ps1 -MessagePath <file>
```

Hooks are wired by `core.hooksPath=.githooks`, set once per clone via
`task hooks:install`. `core.hooksPath` is never repointed.

## Cloud gate

`.github/workflows/ci.yml` triggers on pushes to `main` and on pull requests,
then runs `task check` (Full mode) after installing the toolchain: go-task,
Go + waza (pinned `v0.40.1`), Python 3.12 with `jsonschema`, `PyYAML`,
`pytest` and `pytest-xdist` (the skill tests run `-n auto`), and Pester.
Toolchain pins in effect across both lanes:

| Tool | Pinned by |
|---|---|
| markdownlint-cli2 `0.24.2` | `workspace-check.ps1` (same pin in both lanes) |
| waza `v0.40.1` | CI install step (`cmd/waza@v0.40.1`); the `waza pin parity` check fails a stamped local release that differs (a `dev` build passes - its content comes from the pin) |

## Coverage constraints

Facts that bound what each lane guarantees:

- A clone that never ran `task hooks:install` has no local gates; CI is then
  the only lane, and only for pushes to `main` and PRs.
- The local lane runs on Windows while CI runs ubuntu-latest. Most checks are
  platform-independent, but Pester suites are not (32/145 failed in CI while
  green locally, retro 2026-11-21); `task check:linux` runs them in a Linux
  container for parity. It needs docker plus a network fetch on first run
  (image pull, Pester, apt packages) and fails loudly when docker is absent.
- `pwsh` missing from `PATH` makes each hook skip (exit 0) rather than block.
- `git commit --no-verify` / `git push --no-verify` bypasses the local lane.
- A direct push to a non-`main` branch with no PR, from an unwired clone, runs
  no gate at all.
- CI's verdict is advisory while `main` lacks branch protection: a red run
  records a failed check but does not reject a merge or a push. The
  `ci-failure-issue` workflow is the compensating control — it files (and later
  closes) a `ci`-labelled issue when `main` goes red, because branch protection
  would block the direct-push workflow this repo uses.
- Skill tests run hermetic: `skills/conftest.py` clears `GH_TOKEN`/`GITHUB_TOKEN`,
  points `GH_CONFIG_DIR` at an empty directory, and puts a refusing `gh` on
  `PATH`. A test that reaches for the network therefore fails locally exactly
  as it does in CI, instead of passing on an authenticated developer machine.
  `SKILL_TESTS_ALLOW_GH=1` opts out for a deliberate live run.

## Not gated anywhere

Deliberately unwired, by standing policy:

- `waza run` / `waza gate` (LLM execution) — deferred since 2026-10-16; see
  `instructions/waza-eval.instructions.md`.
- `waza quality` (LLM judge) — requires model execution, never wired.
- `check-supply-chain.py --strict` — warn-first today; `--strict` is the future
  ratchet target.

## Observed durations

One Windows development machine, warm caches. Informational only — not a
contract. The second row is the current measurement (2026-12-06) and supersedes
the first (2026-11-21); the growth is the skill test suites, which dominate.

| Mode | Wall clock |
|---|---|
| Quick | ~11 s |
| Push | **3–6 min** before 2026-12-23 (measured 278 s and 329 s on 2026-12-06; pytest ~255 s + Pester ~60 s dominated). Pytest now runs `-n auto` (pytest-xdist; trial-verified, 634 passed in 47 s), so the pytest share drops to well under a minute and Pester is the remaining floor |
| Full | ~103 s (2026-11-21 baseline; superseded by the Push row above — the same test suites run in both) |

## Related references

- `scripts/workspace/workspace-check.ps1` — the implementation and its check
  catalogue (`.DESCRIPTION` header).
- `.github/workflows/ci.yml` — the cloud lane definition.
- `.github/copilot-instructions.md` (Guardrails & automation) — steering pointer.
- `instructions/waza-eval.instructions.md` — why eval execution gating is deferred.
